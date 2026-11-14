import Accelerate
import Foundation

/// A peak the detector believes is acoustic feedback.
public struct FeedbackDetection: Equatable, Sendable {
    public var frequency: Float
    public var levelDb: Float
    public var paprDb: Float
}

/// Spectral feedback detector. Not real-time: runs on its own thread (or offline in tests).
///
/// Every `hop` samples it takes the last `size` samples (Hann window), computes the spectrum, and
/// flags a peak as feedback only when ALL of these hold:
/// 1. it stands ≥ PAPR dB above the mean of its neighbourhood;
/// 2. it has been present continuously for ≥ the persistence time;
/// 3. its frequency has moved ≤ stabilityHz over that time (voice vibrato moves more);
/// 4. it is not part of a harmonic series (unless harmonic rejection is off);
/// 5. its level is rising or holding (not decaying).
public final class FeedbackDetector {
    public let size: Int
    public let hop: Int
    public let sampleRate: Double
    public var params: ChainSettings.Feedback

    /// Latest magnitude spectrum in dBFS (size/2 + 1 bins; a full-scale sine reads ≈ 0 dB).
    public private(set) var spectrumDb: [Float]
    /// Frames (hops) analysed so far.
    public private(set) var frameIndex = 0

    private let log2n: vDSP_Length
    private let fft: FFTSetup
    private let window: [Float]
    private let windowSum: Float
    private var history: [Float]          // circular, last `size` samples
    private var historyPos = 0
    private var filled = 0
    private var sinceHop = 0
    private var frame: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var power: [Float]
    private var tracks: [Track] = []

    struct Track {
        var freqs: [Float] = []
        var levels: [Float] = []
        var harmonic: [Bool] = []
        var missed = 0
        var lastFired = Int.min / 2
        var current: Float { freqs.last ?? 0 }
    }

    /// Minimum frames between two detections of the same peak (≈ 85 ms at 48 kHz/512).
    public var cooldownFrames = 8

    public init(sampleRate: Double, size: Int = 4096, hop: Int = 512, params: ChainSettings.Feedback = .init()) {
        precondition(size.nonzeroBitCount == 1, "FFT size must be a power of two")
        self.size = size
        self.hop = hop
        self.sampleRate = sampleRate
        self.params = params
        log2n = vDSP_Length(log2(Double(size)))
        fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        windowSum = window.reduce(0, +)
        history = [Float](repeating: 0, count: size)
        frame = [Float](repeating: 0, count: size)
        real = [Float](repeating: 0, count: size / 2)
        imag = [Float](repeating: 0, count: size / 2)
        power = [Float](repeating: 0, count: size / 2 + 1)
        spectrumDb = [Float](repeating: -120, count: size / 2 + 1)
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    public var binHz: Double { sampleRate / Double(size) }
    public var persistenceFrames: Int { max(2, Int((Double(params.persistenceMs) / 1000 * sampleRate / Double(hop)).rounded(.up))) }

    public func reset() {
        tracks.removeAll()
        history = [Float](repeating: 0, count: size)
        filled = 0
        sinceHop = 0
    }

    /// Feeds samples; returns detections from every analysis frame completed inside them.
    @discardableResult
    public func push(_ samples: UnsafeBufferPointer<Float>) -> [FeedbackDetection] {
        var out: [FeedbackDetection] = []
        for x in samples {
            history[historyPos] = x
            historyPos = (historyPos + 1) & (size - 1)
            if filled < size { filled += 1 }
            sinceHop += 1
            if sinceHop >= hop {
                sinceHop = 0
                if filled == size { out += analyze() }
            }
        }
        return out
    }

    public func push(_ samples: [Float]) -> [FeedbackDetection] {
        samples.withUnsafeBufferPointer { push($0) }
    }

    // MARK: - Analysis

    private func analyze() -> [FeedbackDetection] {
        frameIndex += 1
        // Oldest → newest, windowed.
        let tail = size - historyPos
        history.withUnsafeBufferPointer { h in
            frame.withUnsafeMutableBufferPointer { f in
                f.baseAddress!.update(from: h.baseAddress! + historyPos, count: tail)
                (f.baseAddress! + tail).update(from: h.baseAddress!, count: historyPos)
            }
        }
        vDSP.multiply(frame, window, result: &frame)

        // Real FFT (packed split complex).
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
        // zrip output is 2 × DFT; a sine of amplitude A gives |X| = A·Σw/2 → normalise by Σw.
        let norm = 1 / windowSum
        power[0] = (real[0] * norm) * (real[0] * norm)
        power[size / 2] = (imag[0] * norm) * (imag[0] * norm)
        for k in 1..<(size / 2) {
            let re = real[k] * norm, im = imag[k] * norm
            power[k] = re * re + im * im
        }
        for k in 0...(size / 2) { spectrumDb[k] = 10 * log10f(power[k] + 1e-14) }

        let peaks = findPeaks()
        updateTracks(with: peaks)
        return evaluateTracks()
    }

    struct Peak {
        var bin: Int
        var freq: Float
        var levelDb: Float
        var paprDb: Float
        /// Prominence against the close neighbourhood only (±3…6 bins): tells a harmonic partial from
        /// a bump in noise even when other partials sit inside the wide PAPR window.
        var narrowDb: Float
        var harmonic = false
    }

    private func findPeaks() -> [Peak] {
        let lo = max(3, Int(100 / binHz))
        let hi = min(size / 2 - 3, Int(12_000 / binHz))
        let floor = params.minLevelDb
        var all: [Peak] = []
        guard hi > lo else { return [] }
        for k in lo...hi {
            let b = spectrumDb[k]
            guard b > floor, b > spectrumDb[k - 1], b >= spectrumDb[k + 1] else { continue }
            // Neighbourhood: ±4…40 bins (skip the Hann main lobe), power average.
            var sum: Float = 0
            var n: Float = 0
            for d in 4...40 {
                if k - d >= 1 { sum += power[k - d]; n += 1 }
                if k + d < size / 2 { sum += power[k + d]; n += 1 }
            }
            let papr = b - 10 * log10f(sum / max(n, 1) + 1e-14)
            var nsum: Float = 0
            var nn: Float = 0
            for d in 3...6 {
                nsum += power[k - d]; nn += 1
                if k + d <= size / 2 { nsum += power[k + d]; nn += 1 }
            }
            let narrow = b - 10 * log10f(nsum / max(nn, 1) + 1e-14)
            // Sub-bin frequency by parabolic interpolation on the dB spectrum.
            let a = spectrumDb[k - 1], c = spectrumDb[k + 1]
            let denom = a - 2 * b + c
            let delta = denom != 0 ? 0.5 * (a - c) / denom : 0
            all.append(Peak(bin: k, freq: Float((Double(k) + Double(delta)) * binHz), levelDb: b, paprDb: papr, narrowDb: narrow))
        }
        let strong = all.filter { $0.paprDb >= params.paprDb }
        guard params.rejectHarmonics else { return strong }

        // Harmonic series check: a strong peak with a clearly tonal partner at 2×, 3×, ½ or ⅓ of its
        // frequency (within 1.5 %, at most 20 dB quieter) is treated as voice, not feedback.
        let tonal = all.filter { $0.narrowDb >= 10 }
        return strong.map { p in
            var p = p
            for ratio: Float in [2, 3, 0.5, 1.0 / 3.0] {
                let target = p.freq * ratio
                if tonal.contains(where: { abs($0.freq - target) <= 0.015 * target && $0.levelDb >= p.levelDb - 20 }) {
                    p.harmonic = true
                    break
                }
            }
            return p
        }
    }

    private func updateTracks(with peaks: [Peak]) {
        let keep = persistenceFrames + 4
        var used = [Bool](repeating: false, count: tracks.count)
        var newTracks: [Track] = []
        for p in peaks.sorted(by: { $0.levelDb > $1.levelDb }).prefix(16) {
            let tolerance = max(12, 0.02 * p.freq)
            var best = -1
            var bestDist = Float.greatestFiniteMagnitude
            for (i, t) in tracks.enumerated() where !used[i] {
                let d = abs(t.current - p.freq)
                if d < tolerance && d < bestDist { best = i; bestDist = d }
            }
            if best >= 0 {
                used[best] = true
                tracks[best].freqs.append(p.freq)
                tracks[best].levels.append(p.levelDb)
                tracks[best].harmonic.append(p.harmonic)
                tracks[best].missed = 0
                if tracks[best].freqs.count > keep {
                    tracks[best].freqs.removeFirst()
                    tracks[best].levels.removeFirst()
                    tracks[best].harmonic.removeFirst()
                }
            } else {
                newTracks.append(Track(freqs: [p.freq], levels: [p.levelDb], harmonic: [p.harmonic]))
            }
        }
        for i in tracks.indices where !used[i] {
            tracks[i].missed += 1
        }
        // A peak may blink out for a frame (e.g. right after a notch step); 2 misses resets it.
        tracks.removeAll { $0.missed > 2 }
        tracks += newTracks
    }

    private func evaluateTracks() -> [FeedbackDetection] {
        let n = persistenceFrames
        var out: [FeedbackDetection] = []
        for i in tracks.indices {
            let t = tracks[i]
            guard t.missed == 0, t.freqs.count >= n else { continue }
            guard frameIndex - t.lastFired >= cooldownFrames else { continue }
            let f = t.freqs.suffix(n)
            let l = t.levels.suffix(n)
            // 3. stable frequency
            guard let fMax = f.max(), let fMin = f.min(), fMax - fMin <= params.stabilityHz else { continue }
            // 4. not harmonic (allow a few noisy frames)
            if params.rejectHarmonics {
                let harmonicFrames = t.harmonic.suffix(n).filter { $0 }.count
                if Float(harmonicFrames) > 0.2 * Float(n) { continue }
            }
            // 5. rising or holding: the newest quarter is not quieter than the oldest quarter by > 1 dB.
            let q = max(1, n / 4)
            let early = l.prefix(q).reduce(0, +) / Float(q)
            let late = l.suffix(q).reduce(0, +) / Float(q)
            guard late - early >= -1 else { continue }
            tracks[i].lastFired = frameIndex
            out.append(FeedbackDetection(frequency: f.reduce(0, +) / Float(f.count), levelDb: l.last ?? 0,
                                         paprDb: 0))
        }
        return out
    }

    /// Downsamples the spectrum onto `points` log-spaced frequencies (max of the bins each point covers).
    public func logSpectrum(points: Int, from fLow: Double = 40, to fHigh: Double = 16_000) -> [Float] {
        var out = [Float](repeating: -120, count: points)
        let ratio = log(fHigh / fLow)
        for i in 0..<points {
            let f0 = fLow * exp(ratio * Double(i) / Double(points))
            let f1 = fLow * exp(ratio * Double(i + 1) / Double(points))
            var k0 = Int(f0 / binHz), k1 = Int(f1 / binHz)
            k0 = max(1, min(size / 2, k0))
            k1 = max(k0, min(size / 2, k1))
            var m: Float = -120
            for k in k0...k1 where spectrumDb[k] > m { m = spectrumDb[k] }
            out[i] = m
        }
        return out
    }
}
