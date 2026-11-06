import AVFoundation
import CLiveMicDSP
import Foundation
import Testing
@testable import LiveMicCore

@Suite struct AutotuneTests {
    static let rate = 48_000.0
    static let chromatic: Int32 = 0xFFF
    static let major: Int32 = TuneScale.major.mask

    static func midiHz(_ m: Double) -> Double { 440 * pow(2, (m - 69) / 12) }

    final class Rig {
        let s = UnsafeMutablePointer<LMTuneStage>.allocate(capacity: 1)
        let block = 256
        let input: AVAudioPCMBuffer
        let output: AVAudioPCMBuffer
        var phase = 0.0
        init(key: Int32 = 0, mask: Int32 = 0xFFF, retuneMs: Float = 0, amount: Float = 1, enabled: Bool = true) {
            lm_tune_init(s)
            lm_tune_set(s, enabled, key, mask, retuneMs, amount)
            _ = lm_tune_allocate(s, 2, 2, 4096, AutotuneTests.rate)
            let f = AVAudioFormat(standardFormatWithSampleRate: AutotuneTests.rate, channels: 2)!
            input = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(block))!
            output = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(block))!
            input.frameLength = AVAudioFrameCount(block)
            output.frameLength = AVAudioFrameCount(block)
        }
        deinit { lm_tune_deallocate(s); s.deallocate() }

        /// Runs a voice-like tone (fundamental + 4 harmonics) for `seconds`; returns the last second of output.
        func run(hz: Double, seconds: Double, vibrato: Double = 0) -> [Float] {
            var tail: [Float] = []
            let blocks = Int(seconds * AutotuneTests.rate) / block
            var t = 0.0
            for b in 0..<blocks {
                for i in 0..<block {
                    let f = hz + vibrato * sin(2 * .pi * 5.5 * t)
                    phase += 2 * .pi * f / AutotuneTests.rate
                    var v = 0.0
                    for h in 1...5 { v += sin(Double(h) * phase) / Double(h) }
                    input.floatChannelData![0][i] = Float(0.2 * v)
                    input.floatChannelData![1][i] = Float(0.2 * v)
                    t += 1 / AutotuneTests.rate
                }
                lm_tune_process(s, input.audioBufferList, output.mutableAudioBufferList, UInt32(block))
                if b >= blocks - Int(AutotuneTests.rate) / block {
                    tail += UnsafeBufferPointer(start: output.floatChannelData![0], count: block)
                }
            }
            return tail
        }
    }

    /// Median YIN pitch over the signal (full rate, 130–1000 Hz).
    static func pitch(of x: [Float]) -> Double {
        var d = [Float](repeating: 0, count: Int(LM_TUNE_TAU_MAX) + 2)
        var found: [Double] = []
        var i = 0
        let need = Int(LM_TUNE_WIN) + Int(LM_TUNE_TAU_MAX) + 1
        while i + need <= x.count {
            let hz = x.withUnsafeBufferPointer { lm_yin($0.baseAddress! + i, rate, 140, 1000, &d) }
            if hz > 0 { found.append(Double(hz)) }
            i += 480
        }
        return found.sorted()[found.count / 2]
    }

    static func cents(_ a: Double, _ b: Double) -> Double { 1200 * log2(a / b) }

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
        #expect(abs(lm_tune_target_midi(rig.s) - 57) < 0.01)
        #expect(abs(lm_tune_correction_cents(rig.s) - 40) < 3)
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
        #expect(lm_tune_latency(rig.s) == 0, "disabled adds no latency")
    }

    @Test func latencyStaysLow() {
        let rig = Rig(mask: Self.chromatic, retuneMs: 0)
        _ = rig.run(hz: 196, seconds: 1)
        let ms = Double(lm_tune_latency(rig.s)) * 1000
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

    @Test func snapHysteresis() {
        // Sitting at 60.45 while the current target is C4 (60): stay; at 60.7 switch to C♯4.
        #expect(lm_tune_snap(60.45, 0, 0xFFF, 60) == 60)
        #expect(lm_tune_snap(60.70, 0, 0xFFF, 60) == 61)
        #expect(lm_tune_snap(60.9, 0, Self.major, -1) == 60, "C major: no C♯, C is closer than D")
        #expect(lm_tune_snap(61.4, 0, Self.major, -1) == 62, "C major: D is closer")
    }
}
