import Foundation
import Testing
@testable import MuzicBoxCore

/// Synthetic songs for the key detector, rendered at 12 kHz (48 kHz decimated by 4).
enum KeySynth {
    static let rate = 12_000.0
    static let major = [0, 2, 4, 5, 7, 9, 11]
    static let naturalMinor = [0, 2, 3, 5, 7, 8, 10]
    static let names = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    static func label(key: Int, minor: Bool) -> String { names[key] + (minor ? "m" : "") }

    struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
        /// Uniform in [-1, 1].
        mutating func signed() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int64(bitPattern: state) >> 11) / Float(1 << 52)
        }
        mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    }

    static func hz(_ midi: Int) -> Double { 440 * pow(2, Double(midi - 69) / 12) }

    /// Adds a note with `harmonics` partials (amplitude 1/h), a 10 ms attack, an exponential decay
    /// (`decay` seconds to 1/e) and a 20 ms release.
    static func addNote(_ buf: inout [Float], midi: Int, start: Double, length: Double, amp: Float,
                        harmonics: Int = 6, decay: Double = 1.5) {
        let s0 = max(0, Int(start * rate)), n = Int(length * rate)
        let f = hz(midi)
        for i in 0..<n where s0 + i < buf.count {
            let t = Double(i) / rate
            var env = min(1, t / 0.01) * exp(-t / decay)
            env *= min(1, (length - t) / 0.02)
            var v = 0.0
            for h in 1...harmonics where f * Double(h) < rate / 2 {
                v += sin(2 * .pi * f * Double(h) * t) / Double(h)
            }
            buf[s0 + i] += amp * Float(env * v)
        }
    }

    /// A song: block chords on `degrees` (0-based scale degrees), a bass note on each root and a
    /// melody of eighth notes on scale tones. `raisedSeventh` makes chord V major (harmonic minor).
    static func song(tonic: Int, minor: Bool, degrees: [Int], seconds: Double, chordSeconds: Double = 2,
                     raisedSeventh: Bool = false, seed: UInt64 = 7, noiseDb: Float = -60) -> [Float] {
        var buf = [Float](repeating: 0, count: Int(seconds * rate))
        var rng = Random(state: seed)
        let scale = minor ? naturalMinor : major
        func pitch(_ index: Int, leading: Bool) -> Int {
            let octave = index >= 0 ? index / 7 : (index - 6) / 7
            let degree = ((index % 7) + 7) % 7
            var semis = scale[degree]
            if leading && degree == 6 { semis = 11 }
            return semis + 12 * octave
        }
        // Registers keep the tonic's pitch class: chord roots E3 … D#4, melody E4 … D#5, bass C2 … B2.
        let chordBase = 52 + (tonic + 8) % 12
        let melodyBase = 64 + (tonic + 8) % 12
        var t = 0.0, c = 0
        while t < seconds {
            let d = degrees[c % degrees.count]
            let leading = minor && raisedSeventh && d == 4
            for step in [0, 2, 4] {
                addNote(&buf, midi: chordBase + pitch(d + step, leading: leading), start: t, length: chordSeconds,
                        amp: 0.06, decay: 3)
            }
            addNote(&buf, midi: 36 + (tonic + pitch(d, leading: false) + 12) % 12, start: t, length: chordSeconds,
                    amp: 0.1, decay: 2)
            // Melody: eighth notes, mostly chord tones, sometimes a scale step.
            let eighth = chordSeconds / 4
            for e in 0..<4 {
                let step = rng.below(3) == 0 ? rng.below(7) : [0, 2, 4][rng.below(3)]
                addNote(&buf, midi: melodyBase + pitch(d + step, leading: leading), start: t + Double(e) * eighth,
                        length: eighth, amp: 0.07, harmonics: 5, decay: 0.6)
            }
            t += chordSeconds
            c += 1
        }
        if noiseDb > -200 {
            let a = powf(10, noiseDb / 20)
            for i in buf.indices { buf[i] += a * rng.signed() }
        }
        return buf
    }

    static func whiteNoise(seconds: Double, db: Float, seed: UInt64 = 3) -> [Float] {
        var rng = Random(state: seed)
        let a = powf(10, db / 20) * sqrtf(3)   // uniform: rms = a/√3
        return (0..<Int(seconds * rate)).map { _ in a * rng.signed() }
    }
}

/// Feeds `signal` hop by hop; calls `observe(time, estimate)` after each hop.
func runKeyDetector(_ det: KeyDetector, _ signal: [Float], startTime: Double = 0,
                    observe: (Double, KeyEstimate?) -> Void = { _, _ in }) {
    var i = 0
    while i < signal.count {
        let end = min(i + det.hop, signal.count)
        signal[i..<end].withUnsafeBufferPointer { det.push($0) }
        observe(startTime + Double(end) / KeySynth.rate, det.estimate)
        i = end
    }
}

/// Runs a song through a fresh detector. Returns the estimate at the end and the earliest time after
/// which the note set stayed correct with confidence ≥ the stabiliser threshold (nil = never settled).
/// Also returns the detector (for diagnostics) and when a default stabiliser fed alongside first locked.
func detectionTime(_ signal: [Float], expectedSet: Int)
    -> (estimate: KeyEstimate?, settled: Double?, detector: KeyDetector, lockedAt: Double?) {
    let det = KeyDetector(sampleRate: KeySynth.rate)
    var stab = KeyStabilizer()
    var settled: Double?
    var lockedAt: Double?
    runKeyDetector(det, signal) { t, e in
        if let e, e.noteSet == expectedSet, e.confidence >= KeyStabilizer.defaultMinConfidence {
            if settled == nil { settled = t }
        } else {
            settled = nil
        }
        if stab.update(e, now: t) != nil, lockedAt == nil { lockedAt = t }
    }
    return (det.estimate, settled, det, lockedAt)
}

/// One-line developer summary of the detector's internal evaluation.
func keyDiagnostics(_ det: KeyDetector) -> String {
    func f(_ x: Float) -> String { String(format: "%.3f", x) }
    guard let m = det.diagnostics.main else { return "no evaluation" }
    let top = m.candidates.map { KeySynth.label(key: $0.key, minor: $0.minor) + " r=" + f($0.r) }
        .joined(separator: ", ")
    let sets = m.setScores.indices.sorted { m.setScores[$0] > m.setScores[$1] }.prefix(3)
        .map { KeySynth.names[$0] + "-set " + f(m.setScores[$0]) }.joined(separator: ", ")
    let chroma = (det.estimate?.chroma ?? []).enumerated()
        .map { KeySynth.names[$0.offset] + ":" + String(format: "%.2f", $0.element) }.joined(separator: " ")
    let reseeds = det.diagnostics.reseeds.map { String(format: "%.1f", $0) }.joined(separator: ",")
    return "top [\(top)] | set margin \(f(m.setMargin)) [\(sets)] | reseeds [\(reseeds)] | chroma \(chroma)"
}

@Suite struct KeyDetectorTests {
    static let I_IV_V_I = [0, 3, 4, 0]
    static let vi_IV_I_V = [5, 3, 0, 4]
    static let i_iv_V_i = [0, 3, 4, 0]
    static let i_VI_III_VII = [0, 5, 2, 6]

    static func check(tonic: Int, minor: Bool, degrees: [Int], raised: Bool = false, name: String) {
        let signal = KeySynth.song(tonic: tonic, minor: minor, degrees: degrees, seconds: 15, raisedSeventh: raised,
                                   seed: UInt64(tonic * 31 + degrees[1] + 5))
        let expected = minor ? (tonic + 3) % 12 : tonic
        let r = detectionTime(signal, expectedSet: expected)
        let got = r.estimate.map { KeySynth.label(key: $0.key, minor: $0.minor) } ?? "nil"
        let conf = r.estimate.map { String(format: "%.2f", $0.confidence) } ?? "-"
        let when = r.settled.map { String(format: "%.1f s", $0) } ?? "never"
        let lock = r.lockedAt.map { String(format: "%.1f s", $0) } ?? "never"
        let song = "\(name) in \(KeySynth.label(key: tonic, minor: minor))"
        print("key-detect | \(song) | detected \(got) conf \(conf) | settled \(when) | stabiliser lock \(lock)")
        print("key-detect | \(song) | \(keyDiagnostics(r.detector))")
        #expect(r.estimate?.noteSet == expected, "\(name) in \(KeySynth.label(key: tonic, minor: minor)): got \(got)")
        #expect(r.settled != nil && r.settled! <= 15, "\(name) in \(KeySynth.label(key: tonic, minor: minor)) never settled")
    }

    @Test(arguments: [0, 2, 4, 5, 7, 10])
    func majorProgressions(tonic: Int) {
        Self.check(tonic: tonic, minor: false, degrees: Self.I_IV_V_I, name: "I-IV-V-I")
        Self.check(tonic: tonic, minor: false, degrees: Self.vi_IV_I_V, name: "vi-IV-I-V")
    }

    @Test(arguments: [9, 4, 2, 0])
    func minorProgressions(tonic: Int) {
        Self.check(tonic: tonic, minor: true, degrees: Self.i_iv_V_i, raised: true, name: "i-iv-V-i")
        Self.check(tonic: tonic, minor: true, degrees: Self.i_VI_III_VII, name: "i-VI-III-VII")
    }

    @Test(arguments: Array(1...11))
    func transpositionIsFollowed(semitones: Int) {
        Self.check(tonic: semitones, minor: false, degrees: Self.vi_IV_I_V, name: "vi-IV-I-V +\(semitones)")
    }

    @Test func whiteNoiseNeverLocks() {
        let det = KeyDetector(sampleRate: KeySynth.rate)
        var stab = KeyStabilizer()
        var maxConfidence: Float = 0
        runKeyDetector(det, KeySynth.whiteNoise(seconds: 40, db: -20)) { t, e in
            maxConfidence = max(maxConfidence, e?.confidence ?? 0)
            stab.update(e, now: t)
        }
        print("key-detect | white noise | max confidence \(maxConfidence)")
        #expect(maxConfidence < KeyStabilizer.defaultMinConfidence)
        #expect(stab.locked == nil)
        #expect(det.secondsOfMusic > 30, "noise is not silence")
    }

    @Test func silenceGivesNoEstimate() {
        let det = KeyDetector(sampleRate: KeySynth.rate)
        var stab = KeyStabilizer()
        runKeyDetector(det, [Float](repeating: 0, count: Int(20 * KeySynth.rate))) { t, e in
            #expect(e == nil)
            stab.update(e, now: t)
        }
        #expect(stab.locked == nil)
        #expect(det.secondsOfMusic == 0)
    }

    @Test func keyChangeMovesTheLockOnce() {
        let a = KeySynth.song(tonic: 0, minor: false, degrees: Self.I_IV_V_I, seconds: 40, seed: 1)
        let b = KeySynth.song(tonic: 2, minor: false, degrees: Self.I_IV_V_I, seconds: 40, seed: 2)
        let det = KeyDetector(sampleRate: KeySynth.rate)
        var stab = KeyStabilizer()
        var changes: [(Double, KeyStabilizer.Lock)] = []
        var nextReport = 5.0
        runKeyDetector(det, a + b) { t, e in
            if let l = stab.update(e, now: t) { changes.append((t, l)) }
            if t >= nextReport {
                nextReport += 5
                let main = e.map { KeySynth.label(key: $0.key, minor: $0.minor) + String(format: " conf %.2f", $0.confidence) }
                    ?? "nil"
                let short = det.diagnostics.short.map {
                    KeySynth.label(key: $0.key, minor: $0.minor) + String(format: " margin %.3f", $0.setMargin)
                } ?? "nil"
                let lock = stab.locked.map { KeySynth.label(key: $0.key, minor: $0.minor) } ?? "none"
                print(String(format: "key-detect | C -> D | t %.1f s | ", t)
                      + "estimate \(main) | short \(short) | lock \(lock) | \(keyDiagnostics(det))")
            }
        }
        let log = changes.map { change in
            String(format: "%.1f s ", change.0) + KeySynth.label(key: change.1.key, minor: change.1.minor)
        }
        print("key-detect | C -> D | lock changes: " + log.joined(separator: ", "))
        // Mode-only updates inside one note set are allowed; the note set must move exactly once.
        var sets: [Int] = []
        for (_, l) in changes where sets.last != l.noteSet { sets.append(l.noteSet) }
        #expect(sets == [0, 2])
        #expect(changes.first.map { $0.0 < 40 } == true)
        #expect(changes.last.map { $0.0 > 40 && $0.1.noteSet == 2 } == true)
    }

    @Test func silenceBetweenSongsResets() {
        let a = KeySynth.song(tonic: 0, minor: false, degrees: Self.I_IV_V_I, seconds: 10, seed: 1)
        let gap = [Float](repeating: 0, count: Int(3 * KeySynth.rate))
        let b = KeySynth.song(tonic: 7, minor: false, degrees: Self.I_IV_V_I, seconds: 3, seed: 2)
        let det = KeyDetector(sampleRate: KeySynth.rate)
        runKeyDetector(det, a)
        #expect(det.secondsOfMusic > 9)
        #expect(det.estimate != nil)
        runKeyDetector(det, gap)
        #expect(det.secondsOfMusic == 0)
        #expect(det.estimate == nil)
        runKeyDetector(det, b)
        #expect(det.secondsOfMusic > 2 && det.secondsOfMusic < 4)
    }

    @Test func shortPauseDoesNotReset() {
        let a = KeySynth.song(tonic: 0, minor: false, degrees: Self.I_IV_V_I, seconds: 8, seed: 1)
        let gap = [Float](repeating: 0, count: Int(1 * KeySynth.rate))
        let det = KeyDetector(sampleRate: KeySynth.rate)
        runKeyDetector(det, a + gap + a)
        #expect(det.secondsOfMusic > 14)
        #expect(det.estimate?.noteSet == 0)
    }

    @Test func explicitResetForgetsTheSong() {
        let det = KeyDetector(sampleRate: KeySynth.rate)
        runKeyDetector(det, KeySynth.song(tonic: 0, minor: false, degrees: Self.I_IV_V_I, seconds: 8))
        #expect(det.estimate != nil)
        det.reset()
        #expect(det.estimate == nil)
        #expect(det.secondsOfMusic == 0)
    }

    @Test func estimateNeedsFourSecondsOfMusic() {
        let det = KeyDetector(sampleRate: KeySynth.rate)
        runKeyDetector(det, KeySynth.song(tonic: 0, minor: false, degrees: Self.I_IV_V_I, seconds: 10)) { _, e in
            if det.secondsOfMusic < 4 { #expect(e == nil) }
        }
        #expect(det.estimate != nil)
        let chroma = det.estimate?.chroma ?? []
        #expect(chroma.count == 12)
        #expect(chroma.max() == 1)
    }

    @Test func tenSecondsAnalyseWellUnderOneSecond() {
        let signal = KeySynth.song(tonic: 5, minor: false, degrees: Self.I_IV_V_I, seconds: 10)
        let det = KeyDetector(sampleRate: KeySynth.rate)
        let start = DispatchTime.now().uptimeNanoseconds
        runKeyDetector(det, signal)
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        print("key-detect | 10 s of audio analysed in \(String(format: "%.3f", seconds)) s")
        #expect(seconds < 0.5)
    }
}

@Suite struct KeyStabilizerTests {
    static func e(_ key: Int, minor: Bool = false, _ confidence: Float = 0.8) -> KeyEstimate {
        KeyEstimate(key: key, minor: minor, confidence: confidence, chroma: [Float](repeating: 0, count: 12))
    }

    /// Feeds `estimate` every 0.25 s over [from, to); returns the changes.
    static func feed(_ s: inout KeyStabilizer, _ estimate: KeyEstimate?, from: Double, to: Double)
        -> [(Double, KeyStabilizer.Lock)] {
        var out: [(Double, KeyStabilizer.Lock)] = []
        var t = from
        while t < to - 1e-9 {
            if let l = s.update(estimate, now: t) { out.append((t, l)) }
            t += 0.25
        }
        return out
    }

    @Test func firstLockAfterLockSeconds() {
        var s = KeyStabilizer(minConfidence: 0.3, lockSeconds: 6, changeSeconds: 10)
        let c = Self.feed(&s, Self.e(7), from: 0, to: 10)
        #expect(c.count == 1)
        #expect(c.first?.0 == 6)
        #expect(s.locked == KeyStabilizer.Lock(key: 7, minor: false))
    }

    @Test func weakOrMissingEvidenceRestartsTheClock() {
        var s = KeyStabilizer(minConfidence: 0.3, lockSeconds: 6, changeSeconds: 10)
        _ = Self.feed(&s, Self.e(2), from: 0, to: 5)
        _ = Self.feed(&s, Self.e(2, 0.1), from: 5, to: 6)       // below threshold
        _ = Self.feed(&s, Self.e(2), from: 6, to: 11)
        #expect(s.locked == nil)
        _ = Self.feed(&s, nil, from: 11, to: 12)
        let c = Self.feed(&s, Self.e(2), from: 12, to: 20)
        #expect(c.map { $0.0 } == [18])
    }

    @Test func oneFrameDipDoesNotRestartTheClock() {
        var s = KeyStabilizer(minConfidence: 0.3, lockSeconds: 6, changeSeconds: 10)
        _ = Self.feed(&s, Self.e(2), from: 0, to: 3)
        _ = Self.feed(&s, Self.e(2, 0.1), from: 3, to: 3.25)    // one weak update, shorter than the grace
        let c = Self.feed(&s, Self.e(2), from: 3.25, to: 10)
        #expect(c.map { $0.0 } == [6])
    }

    @Test func otherNoteSetNeedsChangeSeconds() {
        var s = KeyStabilizer(minConfidence: 0.3, lockSeconds: 6, changeSeconds: 10)
        _ = Self.feed(&s, Self.e(0), from: 0, to: 7)
        #expect(s.locked?.key == 0)
        // A brief excursion to G does not move the lock.
        let excursion = Self.feed(&s, Self.e(7), from: 7, to: 16)
        #expect(excursion.isEmpty)
        let back = Self.feed(&s, Self.e(0), from: 16, to: 20)
        #expect(back.isEmpty)
        // A sustained one does, after exactly changeSeconds.
        let c = Self.feed(&s, Self.e(2), from: 20, to: 40)
        #expect(c.count == 1)
        #expect(c.first?.0 == 30)
        #expect(s.locked == KeyStabilizer.Lock(key: 2, minor: false))
    }

    @Test func lockSurvivesLowConfidence() {
        var s = KeyStabilizer()
        _ = Self.feed(&s, Self.e(5), from: 0, to: 7)
        let silent = Self.feed(&s, nil, from: 7, to: 60)
        #expect(silent.isEmpty)
        let weak = Self.feed(&s, Self.e(9, 0.05), from: 60, to: 90)
        #expect(weak.isEmpty)
        #expect(s.locked?.key == 5)
    }

    @Test func relativeMinorUpdatesAfterLockSeconds() {
        var s = KeyStabilizer(minConfidence: 0.3, lockSeconds: 6, changeSeconds: 10)
        _ = Self.feed(&s, Self.e(0), from: 0, to: 7)
        // A minor = same note set as C major: shown after lockSeconds, not changeSeconds.
        let c = Self.feed(&s, Self.e(9, minor: true), from: 7, to: 20)
        #expect(c.count == 1)
        #expect(c.first?.0 == 13)
        #expect(s.locked == KeyStabilizer.Lock(key: 9, minor: true))
        #expect(s.locked?.noteSet == 0)
    }

    @Test func alternatingRelativeModesDoNotFlap() {
        var s = KeyStabilizer(minConfidence: 0.3, lockSeconds: 6, changeSeconds: 10)
        var changes: [(Double, KeyStabilizer.Lock)] = []
        // C major and A minor alternate every second: the note set is steady, so it locks once.
        var t = 0.0
        while t < 60 {
            let est = Int(t) % 2 == 0 ? Self.e(0) : Self.e(9, minor: true)
            if let l = s.update(est, now: t) { changes.append((t, l)) }
            t += 0.25
        }
        #expect(changes.count == 1)
        #expect(changes.first?.0 == 6)
        #expect(changes.first?.1.noteSet == 0)
    }

    @Test func alternatingNoteSetsNeverLock() {
        var s = KeyStabilizer()
        var t = 0.0
        while t < 60 {
            s.update(Self.e(Int(t / 4) % 2 == 0 ? 0 : 7), now: t)   // flips every 4 s
            t += 0.25
        }
        #expect(s.locked == nil)
    }

    @Test func resetClearsTheLock() {
        var s = KeyStabilizer()
        _ = Self.feed(&s, Self.e(4), from: 0, to: 7)
        #expect(s.locked != nil)
        s.reset()
        #expect(s.locked == nil)
        // The clock restarts after a reset.
        let c = Self.feed(&s, Self.e(4), from: 7, to: 20)
        #expect(c.map { $0.0 } == [13])
    }
}
