import AVFoundation
import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct AutotuneTests {
    static let rate = 48_000.0
    static let chromatic: Int32 = 0xFFF
    static let major: Int32 = TuneScale.major.mask

    static func midiHz(_ m: Double) -> Double { 440 * pow(2, (m - 69) / 12) }

    final class Rig {
        let s = UnsafeMutablePointer<MBTuneStage>.allocate(capacity: 1)
        let block = 256
        let input: AVAudioPCMBuffer
        let output: AVAudioPCMBuffer
        var phase = 0.0
        let params: (enabled: Bool, key: Int32, mask: Int32, retuneMs: Float, amount: Float, hard: Bool)
        /// Input of the last second of the most recent `run` (aligned with its returned output).
        var inputTail: [Float] = []
        /// `dryDelay` after each block of the last second of the most recent `run`.
        var dryDelayTail: [Float] = []
        /// `mix: nil` leaves the kernel's default (set by `mb_tune_init`) untouched.
        init(key: Int32 = 0, mask: Int32 = 0xFFF, retuneMs: Float = 0, amount: Float = 1, enabled: Bool = true,
             hard: Bool = false, mix: Float? = nil) {
            mb_tune_init(s)
            params = (enabled, key, mask, retuneMs, amount, hard)
            mb_tune_set(s, enabled, key, mask, retuneMs, amount, mix ?? s.pointee.mix, hard)
            _ = mb_tune_allocate(s, 2, 2, 4096, AutotuneTests.rate)
            let f = AVAudioFormat(standardFormatWithSampleRate: AutotuneTests.rate, channels: 2)!
            input = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(block))!
            output = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(block))!
            input.frameLength = AVAudioFrameCount(block)
            output.frameLength = AVAudioFrameCount(block)
        }
        deinit { mb_tune_deallocate(s); s.deallocate() }

        func setMix(_ mix: Float) {
            mb_tune_set(s, params.enabled, params.key, params.mask, params.retuneMs, params.amount, mix, params.hard)
        }

        var noiseState: UInt64 = 99
        func noise() -> Float {
            noiseState = noiseState &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int64(bitPattern: noiseState) >> 11) / Float(1 << 52)
        }

        /// Runs a voice-like tone (fundamental + 4 harmonics) for `seconds`; returns the last second of output.
        /// `noise` adds breathiness; `level` scales the tone (0 = silence).
        func run(hz: Double, seconds: Double, vibrato: Double = 0, noise noiseLevel: Float = 0, level: Double = 0.2) -> [Float] {
            var tail: [Float] = []
            inputTail = []
            dryDelayTail = []
            let blocks = Int(seconds * AutotuneTests.rate) / block
            var t = 0.0
            for b in 0..<blocks {
                for i in 0..<block {
                    let f = hz + vibrato * sin(2 * .pi * 5.5 * t)
                    phase += 2 * .pi * f / AutotuneTests.rate
                    var v = 0.0
                    for h in 1...5 { v += sin(Double(h) * phase) / Double(h) }
                    let x = Float(level * v) + noiseLevel * noise()
                    input.floatChannelData![0][i] = x
                    input.floatChannelData![1][i] = x
                    t += 1 / AutotuneTests.rate
                }
                mb_tune_process(s, input.audioBufferList, output.mutableAudioBufferList, UInt32(block))
                if b >= blocks - Int(AutotuneTests.rate) / block {
                    tail += UnsafeBufferPointer(start: output.floatChannelData![0], count: block)
                    inputTail += UnsafeBufferPointer(start: input.floatChannelData![0], count: block)
                    dryDelayTail.append(s.pointee.dryDelay)
                }
            }
            return tail
        }
    }

    /// Median YIN pitch over the signal (full rate, 130–1000 Hz).
    static func pitch(of x: [Float]) -> Double {
        var d = [Float](repeating: 0, count: Int(MB_TUNE_TAU_MAX) + 2)
        var found: [Double] = []
        var i = 0
        let need = Int(MB_TUNE_WIN) + Int(MB_TUNE_TAU_MAX) + 1
        while i + need <= x.count {
            let hz = x.withUnsafeBufferPointer { mb_yin($0.baseAddress! + i, rate, 140, 1000, &d) }
            if hz > 0 { found.append(Double(hz)) }
            i += 480
        }
        return found.sorted()[found.count / 2]
    }

    static func cents(_ a: Double, _ b: Double) -> Double { 1200 * log2(a / b) }

    /// Like `pitch(of:)` but tolerant of noise (for measuring breathy signals).
    static func roughPitch(of x: [Float]) -> Double {
        var d = [Float](repeating: 0, count: Int(MB_TUNE_TAU_MAX) + 2)
        var found: [Double] = []
        var i = 0
        let need = Int(MB_TUNE_WIN) + Int(MB_TUNE_TAU_MAX) + 1
        while i + need <= x.count {
            let hz = x.withUnsafeBufferPointer { mb_yin_ex($0.baseAddress! + i, rate, 140, 1000, 0.3, 0.6, 1e-7, &d) }
            if hz > 0 { found.append(Double(hz)) }
            i += 480
        }
        return found.isEmpty ? 0 : found.sorted()[found.count / 2]
    }

    // MARK: Hard tune

    @Test func hardTuneCatchesBreathyVoiceThatNormalModeMisses() {
        // Husky rap voice: tone at −20 dBFS buried in noise at roughly the same level, 40 cents flat of A3.
        let sung = Self.midiHz(57 - 0.4)
        let normal = Rig(mask: Self.chromatic, retuneMs: 0)
        let outNormal = normal.run(hz: sung, seconds: 2, noise: 0.1, level: 0.06)
        let hard = Rig(mask: Self.chromatic, retuneMs: 0, hard: true)
        let outHard = hard.run(hz: sung, seconds: 2, noise: 0.1, level: 0.06)
        let cNormal = Self.cents(Self.roughPitch(of: outNormal), 220)
        let cHard = Self.cents(Self.roughPitch(of: outHard), 220)
        #expect(abs(cHard) < 12, "hard tune should land on A3, got \(cHard)¢")
        #expect(abs(cNormal) > abs(cHard) + 15, "normal \(cNormal)¢ vs hard \(cHard)¢")
    }

    @Test func hardTuneHoldsCorrectionThroughConsonantGap() {
        let sung = Self.midiHz(57 - 0.4)
        for (hard, expectHeld) in [(false, false), (true, true)] {
            let rig = Rig(mask: Self.chromatic, retuneMs: 0, hard: hard)
            _ = rig.run(hz: sung, seconds: 1)
            _ = rig.run(hz: sung, seconds: 0.05, level: 0)   // 50 ms consonant/silence
            let cents = mb_tune_correction_cents(rig.s)
            if expectHeld {
                // The last window straddles tone + silence, so the held value is ~35–40¢ rather than exactly 40.
                #expect(cents > 25, "hard tune should hold the correction through the gap, got \(cents)")
            } else {
                #expect(abs(cents) < 3, "normal mode releases in gaps, got \(cents)")
            }
        }
    }

    @Test func hardTuneForcesInstantRetune() {
        // Even with a slow retune setting, hard tune corrects immediately.
        let rig = Rig(mask: Self.chromatic, retuneMs: 400, hard: true)
        _ = rig.run(hz: Self.midiHz(57 - 0.4), seconds: 0.3)
        #expect(abs(mb_tune_correction_cents(rig.s) - 40) < 3)
    }

    @Test func yinFindsVoicePitch() {
        for hz in [150.0, 220.0, 440.0] {
            let rig = Rig(enabled: false)
            let x = rig.run(hz: hz, seconds: 1.2)
            #expect(abs(Self.cents(Self.pitch(of: x), hz)) < 5, "\(hz) Hz")
        }
    }

    @Test func flatNoteIsPulledToNearestSemitone() {
        // A3 = 220 Hz sung 40 cents flat → must come out at 220 Hz (chromatic, hard tune).
        let rig = Rig(mask: Self.chromatic, retuneMs: 0)
        let sung = Self.midiHz(57 - 0.4)
        let out = rig.run(hz: sung, seconds: 2)
        let c = Self.cents(Self.pitch(of: out), 220)
        #expect(abs(c) < 8, "output off by \(c) cents")
        #expect(abs(mb_tune_target_midi(rig.s) - 57) < 0.01)
        #expect(abs(mb_tune_correction_cents(rig.s) - 40) < 3)
    }

    @Test func sharpNoteIsPulledDown() {
        let rig = Rig(mask: Self.chromatic, retuneMs: 0)
        let out = rig.run(hz: Self.midiHz(64 + 0.35), seconds: 2)   // E4 + 35 cents
        #expect(abs(Self.cents(Self.pitch(of: out), Self.midiHz(64))) < 8)
    }

    @Test func scaleRestrictsTargets() {
        // 60.6 (between C4 and C♯4): chromatic → C♯4; C major has no C♯ → C4.
        let sung = Self.midiHz(60.6)
        let chroma = Rig(mask: Self.chromatic, retuneMs: 0).run(hz: sung, seconds: 2)
        #expect(abs(Self.cents(Self.pitch(of: chroma), Self.midiHz(61))) < 8)
        let rig = Rig(key: 0, mask: Self.major, retuneMs: 0)
        let inMajor = rig.run(hz: sung, seconds: 2)
        #expect(abs(Self.cents(Self.pitch(of: inMajor), Self.midiHz(60))) < 8)
    }

    @Test func amountZeroAndDisabledLeavePitchAlone() {
        let sung = Self.midiHz(57 - 0.4)
        let none = Rig(mask: Self.chromatic, retuneMs: 0, amount: 0).run(hz: sung, seconds: 1.5)
        #expect(abs(Self.cents(Self.pitch(of: none), sung)) < 5)
        let rig = Rig(enabled: false)
        let off = rig.run(hz: sung, seconds: 1.5)
        #expect(abs(Self.cents(Self.pitch(of: off), sung)) < 5)
        #expect(mb_tune_latency(rig.s) == 0, "disabled adds no latency")
    }

    @Test func latencyStaysLow() {
        let rig = Rig(mask: Self.chromatic, retuneMs: 0)
        _ = rig.run(hz: 196, seconds: 1)
        let ms = Double(mb_tune_latency(rig.s)) * 1000
        #expect(ms > 1 && ms < 6, "average shifter delay \(ms) ms")
    }

    @Test func outputHasNoClicks() {
        // Shifting must not produce sample-to-sample jumps much larger than the input's own.
        let rig = Rig(mask: Self.chromatic, retuneMs: 0)
        let out = rig.run(hz: Self.midiHz(57 - 0.45), seconds: 2)
        var maxStep: Float = 0
        for i in 1..<out.count { maxStep = max(maxStep, abs(out[i] - out[i - 1])) }
        // Input max step for this tone ≈ 0.2·Σ(2πfh/sr) ≈ 0.03; allow 3×.
        #expect(maxStep < 0.1, "max sample step \(maxStep)")
    }

    @Test(arguments: [false, true]) func longRunningOutputMatchesFreshStart(hard: Bool) {
        // The write counter keeps counting for as long as the app runs (tune on or off). Reading the line
        // must not depend on its magnitude: a float position loses the fractional read offset after a few
        // minutes (2^23 samples ≈ 175 s at 48 kHz), which turned the smooth tap into a stepping, buzzing one.
        let fresh = Rig(mask: Self.chromatic, retuneMs: 0, hard: hard)
        let aged = Rig(mask: Self.chromatic, retuneMs: 0, hard: hard)
        aged.s.pointee.w = 1 << 27   // ≈ 47 minutes at 48 kHz
        let a = fresh.run(hz: Self.midiHz(57 - 0.45), seconds: 1.5, vibrato: 2)
        let b = aged.run(hz: Self.midiHz(57 - 0.45), seconds: 1.5, vibrato: 2)
        var maxDiff: Float = 0
        for i in 0..<a.count { maxDiff = max(maxDiff, abs(a[i] - b[i])) }
        #expect(maxDiff < 1e-4, "max difference after a long run: \(maxDiff)")
    }

    // MARK: Mix (dry/wet)

    @Test func mixOneIsSampleIdenticalToDefault() {
        let sung = Self.midiHz(57 - 0.4)
        let a = Rig(mask: Self.chromatic, retuneMs: 0).run(hz: sung, seconds: 1.5)
        let b = Rig(mask: Self.chromatic, retuneMs: 0, mix: 1.0).run(hz: sung, seconds: 1.5)
        #expect(a == b)
    }

    @Test func mixZeroIsTimeAlignedDryVoice() {
        // 452 Hz is ~+47 cents off A4 (440): with mix 1 it would be pulled to a semitone.
        let sung = 452.0
        let rig = Rig(mask: Self.chromatic, retuneMs: 0, amount: 1, mix: 0)
        // A little noise makes the cross-correlation peak unique (a pure periodic tone repeats every period).
        let out = rig.run(hz: sung, seconds: 2, noise: 0.03)
        let inp = rig.inputTail
        #expect(abs(mb_tune_correction_cents(rig.s)) > 20, "the tuner itself is still correcting")
        let c = Self.cents(Self.roughPitch(of: out), Self.roughPitch(of: inp))
        #expect(abs(c) < 5, "mix 0 must keep the input pitch, off by \(c)¢")

        // Dry follows the wet tap's actual delay (slew-limited). While correcting, the wet delay is a
        // sawtooth across [dMin, dMin + L] and dry wanders slowly inside it, so the lag is compared
        // with the mean dryDelay over the correlated output window.
        let n = 24_000, start = 1000
        let reported = Double(mb_tune_latency(rig.s)) * Self.rate
        let b0 = (start + Int(reported)) / rig.block, b1 = (start + n + Int(reported)) / rig.block
        let meanDry = rig.dryDelayTail[b0..<b1].reduce(0.0) { $0 + Double($1) } / Double(b1 - b0)
        let expectedLag = Int(meanDry.rounded())
        // The latency readout still describes the average shifter delay (centre of the tap window),
        // and dry stays within that window.
        #expect(abs(reported - Double(rig.s.pointee.dMin + 0.5 * rig.s.pointee.L)) < 0.5)
        #expect(abs(meanDry - reported) <= Double(rig.s.pointee.L) / 2 + 1, "mean dry \(meanDry) vs latency \(reported)")
        var bestLag = 0
        var best = -Double.infinity
        for lag in 0..<600 {
            var acc = 0.0
            for i in 0..<n { acc += Double(out[i + lag + start]) * Double(inp[i + start]) }
            if acc > best { best = acc; bestLag = lag }
        }
        #expect(abs(bestLag - expectedLag) <= 2, "lag \(bestLag) vs mean dryDelay \(meanDry) samples (latency \(reported))")
    }

    @Test func mixHalfNoCombAfterRetune() {
        // A detuned note makes the wet tap drift and jump; then an in-tune note (r = 1) freezes it
        // wherever it ended up. Dry must sit on the same delay, or mix 0.5 comb-filters / cancels.
        let rig = Rig(mask: Self.chromatic, retuneMs: 0, amount: 1, mix: 0.5)
        _ = rig.run(hz: 452, seconds: 1.0)
        let out = rig.run(hz: 440, seconds: 1.5)
        let inp = rig.inputTail
        func rms(_ x: ArraySlice<Float>) -> Double { sqrt(x.reduce(0) { $0 + Double($1) * Double($1) } / Double(x.count)) }
        let half = out.count / 2
        let ratio = rms(out[half...]) / rms(inp[half...])
        #expect(ratio >= 0.95, "RMS out/in \(ratio), wet d \(rig.s.pointee.d), dry \(rig.s.pointee.dryDelay)")
    }

    @Test func mixSweepHasNoClicks() {
        let rig = Rig(mask: Self.chromatic, retuneMs: 0, mix: 0.5)
        let sung = Self.midiHz(57 - 0.45)
        var out = rig.run(hz: sung, seconds: 1)
        rig.setMix(0)
        out += rig.run(hz: sung, seconds: 0.05)
        for k in 0...20 {
            rig.setMix(Float(k) / 20)
            out += rig.run(hz: sung, seconds: 0.02)
        }
        out += rig.run(hz: sung, seconds: 0.3)
        var maxStep: Float = 0
        for i in 1..<out.count { maxStep = max(maxStep, abs(out[i] - out[i - 1])) }
        #expect(maxStep < 0.1, "max sample step \(maxStep)")
    }

    @Test func presetWithoutMixDecodesTo100() throws {
        let json = #"{"autotune": {"enabled": true, "amountPercent": 60, "retuneMs": 20}}"#
        let s = try ChainSettings.decodeLenient(from: Data(json.utf8))
        #expect(s.autotune.enabled && s.autotune.amountPercent == 60 && s.autotune.mixPercent == 100)
    }

    @Test func snapHysteresis() {
        // Sitting at 60.45 while the current target is C4 (60): stay; at 60.7 switch to C♯4.
        #expect(mb_tune_snap(60.45, 0, 0xFFF, 60) == 60)
        #expect(mb_tune_snap(60.70, 0, 0xFFF, 60) == 61)
        #expect(mb_tune_snap(60.9, 0, Self.major, -1) == 60, "C major: no C♯, C is closer than D")
        #expect(mb_tune_snap(61.4, 0, Self.major, -1) == 62, "C major: D is closer")
    }
}
