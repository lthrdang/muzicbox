import Accelerate
import Foundation

/// The detector's current belief about the key of the song.
public struct KeyEstimate: Equatable, Sendable {
    /// Tonic pitch class, 0 = C … 11 = B.
    public var key: Int
    public var minor: Bool
    /// 0…1: how clearly the chosen note set beats every other note set.
    public var confidence: Float
    /// 12 values, normalised (max = 1), index 0 = C.
    public var chroma: [Float]

    public init(key: Int, minor: Bool, confidence: Float, chroma: [Float]) {
        self.key = key
        self.minor = minor
        self.confidence = confidence
        self.chroma = chroma
    }

    /// Tonic of the major key with the same note set (minor → relative major). Identifies the note set.
    public var noteSet: Int { minor ? (key + 3) % 12 : key }
}

/// Estimates the musical key of a song from mono audio. Not real-time and not thread-safe: feed it
/// from one serial queue (or offline in tests).
///
/// Every `hop` samples (FFT 4096, hop 2048: ≈ 2.9 Hz bins and ≈ 171 ms at 12 kHz) it analyses the last
/// `size` samples (Hann window, real FFT) and:
/// 1. skips the frame when it is silent; more than `silenceResetSeconds` of continuous silence
///    forgets the song (a new one is starting);
/// 2. picks tonal peaks between `minHz` and `maxHz`: local maxima over ±2 bins (rejects Hann side
///    lobes), at least `prominenceDb` above the local mean dB level (spectral whitening, rejects noise)
///    and within `dynamicRangeDb` of the loudest peak;
/// 3. down-weights a peak that sits on the 3rd, 5th, 6th or 7th harmonic of a lower peak AND is no
///    louder than such a harmonic would be (1/h, plus `harmonicMarginDb`). A real chord tone that
///    happens to sit there (a third two octaves above the bass) is louder and keeps its weight;
/// 4. folds the log-compressed peak magnitudes onto 12 pitch classes (A4 = 440 Hz), normalises the
///    frame chroma to unit sum and adds it to two leaky accumulators: the main one (`timeConstant`)
///    and a short one (`shortTimeConstant`) used only to notice a key change;
/// 5. picks the key by correlating the main chroma with the 24 rotations of the Temperley profiles;
/// 6. scores every diatonic note set by the share of chroma energy on its 7 notes. Confidence is the
///    lead of the chosen key's note set over the best other note set — it is decided by the notes
///    that tell neighbouring keys apart (F vs F♯, B vs B♭), so it does not depend on how strongly a
///    progression stresses its tonic;
/// 7. when the short accumulator confidently names one other note set for `changeHoldSeconds`, the
///    song has changed key: the main accumulator is reseeded from the short one. Without this the
///    20 s blend of the old and new keys passes through the key between them (C → G → D).
public final class KeyDetector {
    /// Internal tuning knobs (exposed to tests through `@testable`).
    struct Tuning {
        var minHz = 65.0
        var maxHz = 2000.0
        var timeConstant = 20.0
        var shortTimeConstant = 4.0
        /// The short estimate must name the same other note set this long (with `changeMinConfidence`).
        var changeHoldSeconds = 8.0
        var changeMinConfidence: Float = 0.5
        var silenceDb: Float = -55
        var silenceResetSeconds = 2.0
        var minMusicSeconds = 4.0
        /// Leaky-accumulated seconds of frames that carried tonal peaks, needed before an estimate.
        var minTonalSeconds = 2.0
        /// A frame counts as fully tonal when it has at least this many peaks.
        var tonalPeaks = 4
        var prominenceDb: Float = 12
        var dynamicRangeDb: Float = 60
        var floorHalfWidth = 16
        /// Log compression: weight = log(1 + compression · mag / maxMag).
        var compression: Float = 10
        var harmonicWeight: Float = 0.25
        var harmonicMarginDb: Float = 6
        var profiles: KeyProfiles = .temperley
        /// Note-set lead (share of chroma energy) that maps to confidence 1.
        var marginForFullConfidence: Float = 0.06
    }

    enum KeyProfiles {
        case krumhanslKessler, temperley

        var major: [Float] {
            switch self {
            case .krumhanslKessler: return [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
            case .temperley: return [5.0, 2.0, 3.5, 2.0, 4.5, 4.0, 2.0, 4.5, 2.0, 3.5, 1.5, 4.0]
            }
        }

        var minor: [Float] {
            switch self {
            case .krumhanslKessler: return [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
            case .temperley: return [5.0, 2.0, 3.5, 4.5, 2.0, 4.0, 2.0, 4.5, 3.5, 2.0, 1.5, 4.0]
            }
        }
    }

    /// One evaluation of an accumulated chroma.
    struct Evaluation {
        var key: Int
        var minor: Bool
        /// Lead of the chosen key's note set over the best other note set (share of energy).
        var setMargin: Float
        /// Best three keys by profile correlation.
        var candidates: [(key: Int, minor: Bool, r: Float)]
        /// Share of chroma energy on each major-scale note set, index = major tonic.
        var setScores: [Float]
        var noteSet: Int { minor ? (key + 3) % 12 : key }
    }

    /// Developer diagnostics for tests and the debug page.
    struct Diagnostics {
        var main: Evaluation?
        var short: Evaluation?
        /// `secondsOfMusic` at each key-change reseed.
        var reseeds: [Double] = []
    }

    /// FFT size (≈ 2.9 Hz bins at 12 kHz).
    public let size: Int
    /// Analysis hop in samples (≈ 171 ms at 12 kHz).
    public let hop: Int
    public let sampleRate: Double
    let tuning: Tuning

    /// Non-silent audio accumulated since the last reset (explicit or after a long silence).
    public private(set) var secondsOfMusic: Double = 0
    /// Nil until there is enough tonal evidence.
    public private(set) var estimate: KeyEstimate?
    private(set) var diagnostics = Diagnostics()

    private let log2n: vDSP_Length
    private let fft: FFTSetup
    private let window: [Float]
    private let hopSeconds: Double
    private let decay: Float
    private let shortDecay: Float
    private let lo: Int
    private let hi: Int
    /// 24 zero-mean, unit-norm profiles: index = tonic + (minor ? 12 : 0).
    private let profiles: [[Float]]
    private static let majorSteps = [0, 2, 4, 5, 7, 9, 11]

    private var history: [Float]
    private var historyPos = 0
    private var filled = 0
    private var sinceHop = 0
    private var frame: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var db: [Float]
    private var floorDb: [Float]
    private var accumulator = [Float](repeating: 0, count: 12)
    private var shortAccumulator = [Float](repeating: 0, count: 12)
    private var tonalAccumulator: Float = 0
    private var silentSeconds = 0.0
    private var pendingSet: Int?
    private var pendingSeconds = 0.0

    public convenience init(sampleRate: Double) {
        self.init(sampleRate: sampleRate, tuning: Tuning())
    }

    init(sampleRate: Double, tuning: Tuning) {
        let n = 4096, hopSize = 2048
        let hopSec = Double(hopSize) / sampleRate
        let binHz = sampleRate / Double(n)
        self.size = n
        self.hop = hopSize
        self.sampleRate = sampleRate
        self.tuning = tuning
        log2n = vDSP_Length(log2(Double(n)))
        fft = vDSP_create_fftsetup(vDSP_Length(log2(Double(n))), FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        hopSeconds = hopSec
        decay = Float(exp(-hopSec / tuning.timeConstant))
        shortDecay = Float(exp(-hopSec / tuning.shortTimeConstant))
        lo = max(3, Int((tuning.minHz / binHz).rounded(.down)))
        hi = min(n / 2 - 3, Int((tuning.maxHz / binHz).rounded(.up)))
        history = [Float](repeating: 0, count: n)
        frame = [Float](repeating: 0, count: n)
        real = [Float](repeating: 0, count: n / 2)
        imag = [Float](repeating: 0, count: n / 2)
        db = [Float](repeating: -200, count: n / 2 + 1)
        floorDb = [Float](repeating: -200, count: n / 2 + 1)
        var p: [[Float]] = []
        for minor in [false, true] {
            let base = minor ? tuning.profiles.minor : tuning.profiles.major
            for tonic in 0..<12 {
                var r = (0..<12).map { base[($0 - tonic + 12) % 12] }
                KeyDetector.standardise(&r)
                p.append(r)
            }
        }
        profiles = p
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    /// Forgets the song: chroma, evidence and music time. Keeps the sample history.
    public func reset() {
        accumulator = [Float](repeating: 0, count: 12)
        shortAccumulator = [Float](repeating: 0, count: 12)
        tonalAccumulator = 0
        secondsOfMusic = 0
        silentSeconds = 0
        pendingSet = nil
        pendingSeconds = 0
        estimate = nil
        diagnostics = Diagnostics()
    }

    public func push(_ samples: UnsafeBufferPointer<Float>) {
        for x in samples {
            history[historyPos] = x
            historyPos = (historyPos + 1) & (size - 1)
            if filled < size { filled += 1 }
            sinceHop += 1
            if sinceHop >= hop {
                sinceHop = 0
                if filled == size { analyze() }
            }
        }
    }

    public func push(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { push($0) }
    }

    // MARK: - Analysis

    private func analyze() {
        let tail = size - historyPos
        history.withUnsafeBufferPointer { h in
            frame.withUnsafeMutableBufferPointer { f in
                f.baseAddress!.update(from: h.baseAddress! + historyPos, count: tail)
                (f.baseAddress! + tail).update(from: h.baseAddress!, count: historyPos)
            }
        }
        // Silence gate on the raw (unwindowed) frame.
        let rms = vDSP.rootMeanSquare(frame)
        if 20 * log10f(rms + 1e-12) < tuning.silenceDb {
            silentSeconds += hopSeconds
            if silentSeconds > tuning.silenceResetSeconds && secondsOfMusic > 0 { reset() }
            return
        }
        silentSeconds = 0
        secondsOfMusic += hopSeconds

        vDSP.multiply(frame, window, result: &frame)
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                frame.withUnsafeBufferPointer { f in
                    f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(size / 2))
                    }
                }
                vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }

        // dB spectrum over the analysed range plus the floor-estimation margin.
        let w = tuning.floorHalfWidth
        let a = max(1, lo - w), b = min(size / 2 - 1, hi + w)
        for k in a...b {
            let p = real[k] * real[k] + imag[k] * imag[k]
            db[k] = 10 * log10f(p + 1e-20)
        }
        // Local floor: moving mean of dB over ±w bins (running sum).
        var sum: Float = 0
        var count = 0
        var left = a, right = a - 1
        for k in lo...hi {
            while right < min(b, k + w) { right += 1; sum += db[right]; count += 1 }
            while left < max(a, k - w) { sum -= db[left]; left += 1; count -= 1 }
            floorDb[k] = sum / Float(count)
        }

        // Peak picking.
        var peaks: [(freq: Float, db: Float)] = []
        var maxDb: Float = -.greatestFiniteMagnitude
        for k in lo...hi {
            let v = db[k]
            guard v > db[k - 1], v >= db[k + 1], v > db[k - 2], v >= db[k + 2] else { continue }
            guard v - floorDb[k] >= tuning.prominenceDb else { continue }
            let l = db[k - 1], r = db[k + 1]
            let denom = l - 2 * v + r
            let delta = denom != 0 ? 0.5 * (l - r) / denom : 0
            let peakDb = v - 0.25 * (l - r) * delta
            peaks.append((freq: Float((Double(k) + Double(delta)) * sampleRate / Double(size)), db: peakDb))
            maxDb = max(maxDb, peakDb)
        }
        peaks.removeAll { $0.db < maxDb - tuning.dynamicRangeDb }

        var chroma = [Float](repeating: 0, count: 12)
        var total: Float = 0
        for (i, p) in peaks.enumerated() {
            var weight = log1pf(tuning.compression * powf(10, (p.db - maxDb) / 20))
            // A partial on a non-octave harmonic of a lower peak, and no louder than that harmonic
            // would be, is timbre rather than a note.
            harmonicCheck: for j in 0..<i {
                let ratio = p.freq / peaks[j].freq
                for h: Float in [3, 5, 6, 7] where abs(ratio - h) <= 0.015 * h {
                    if p.db <= peaks[j].db - 20 * log10f(h) + tuning.harmonicMarginDb {
                        weight *= tuning.harmonicWeight
                        break harmonicCheck
                    }
                }
            }
            let midi = 69 + 12 * log2f(p.freq / 440)
            let pc = ((Int(midi.rounded()) % 12) + 12) % 12
            chroma[pc] += weight
            total += weight
        }

        for i in 0..<12 {
            accumulator[i] *= decay
            shortAccumulator[i] *= shortDecay
        }
        tonalAccumulator *= decay
        if total > 0 {
            for i in 0..<12 {
                accumulator[i] += chroma[i] / total
                shortAccumulator[i] += chroma[i] / total
            }
            tonalAccumulator += min(1, Float(peaks.count) / Float(tuning.tonalPeaks))
        }
        updateEstimate()
    }

    private func updateEstimate() {
        let tonalSeconds = Double(tonalAccumulator) * hopSeconds
        guard secondsOfMusic >= tuning.minMusicSeconds, tonalSeconds >= tuning.minTonalSeconds,
              var main = evaluate(accumulator) else {
            estimate = nil
            diagnostics.main = nil
            diagnostics.short = nil
            return
        }
        // Key change: the recent chroma has named one other note set, confidently, for long enough.
        let short = evaluate(shortAccumulator)
        diagnostics.short = short
        if let short, short.noteSet != main.noteSet,
           confidence(short.setMargin) >= tuning.changeMinConfidence {
            if pendingSet == short.noteSet {
                pendingSeconds += hopSeconds
            } else {
                pendingSet = short.noteSet
                pendingSeconds = hopSeconds
            }
            if pendingSeconds >= tuning.changeHoldSeconds {
                accumulator = shortAccumulator
                pendingSet = nil
                pendingSeconds = 0
                diagnostics.reseeds.append(secondsOfMusic)
                if let reseeded = evaluate(accumulator) { main = reseeded }
            }
        } else {
            pendingSet = nil
            pendingSeconds = 0
        }
        diagnostics.main = main

        // Thin tonal evidence scales the confidence down.
        let evidence = Float(min(1, tonalSeconds / (2 * tuning.minTonalSeconds)))
        let peak = accumulator.max() ?? 1
        estimate = KeyEstimate(key: main.key, minor: main.minor, confidence: confidence(main.setMargin) * evidence,
                               chroma: accumulator.map { $0 / peak })
    }

    private func confidence(_ setMargin: Float) -> Float {
        min(1, max(0, setMargin / tuning.marginForFullConfidence))
    }

    /// Key by profile correlation; note-set lead by energy share. Nil for an empty chroma.
    func evaluate(_ acc: [Float]) -> Evaluation? {
        let energy = acc.reduce(0, +)
        guard energy > 0 else { return nil }
        var x = acc
        Self.standardise(&x)
        var scores = [Float](repeating: 0, count: 24)
        for i in 0..<24 { scores[i] = vDSP.dot(x, profiles[i]) }
        let order = scores.indices.sorted { scores[$0] > scores[$1] }
        let best = order[0]
        let key = best % 12, minor = best >= 12
        let bestSet = minor ? (key + 3) % 12 : key

        var setScores = [Float](repeating: 0, count: 12)
        for s in 0..<12 {
            var e: Float = 0
            for step in Self.majorSteps { e += acc[(s + step) % 12] }
            setScores[s] = e / energy
        }
        var rival: Float = 0
        for s in 0..<12 where s != bestSet { rival = max(rival, setScores[s]) }
        return Evaluation(key: key, minor: minor, setMargin: setScores[bestSet] - rival,
                          candidates: order.prefix(3).map { (key: $0 % 12, minor: $0 >= 12, r: scores[$0]) },
                          setScores: setScores)
    }

    /// Zero mean, unit norm (left as zeros when constant).
    private static func standardise(_ v: inout [Float]) {
        let mean = v.reduce(0, +) / Float(v.count)
        for i in v.indices { v[i] -= mean }
        let norm = sqrtf(v.reduce(0) { $0 + $1 * $1 })
        if norm > 0 { for i in v.indices { v[i] /= norm } }
    }
}
