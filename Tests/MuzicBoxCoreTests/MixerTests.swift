import AVFoundation
import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct MixerTests {
    /// Runs 0.1 s of a 0 dBFS DC signal through a compressor stage; returns the last output sample.
    private func run(_ s: UnsafeMutablePointer<LMCompStage>, blocks: Int = 1) -> Float {
        let f = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let input = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 4800)!
        let output = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 4800)!
        input.frameLength = 4800
        output.frameLength = 4800
        for c in 0..<2 { for i in 0..<4800 { input.floatChannelData![c][i] = 0.5 } }
        for _ in 0..<blocks { lm_comp_process(s, input.audioBufferList, output.mutableAudioBufferList, 4800) }
        return output.floatChannelData![1][4799]
    }

    @Test func channelFaderAppliesWithCompressorBypassed() {
        let s = UnsafeMutablePointer<LMCompStage>.allocate(capacity: 1)
        defer { lm_comp_deallocate(s); s.deallocate() }
        lm_comp_init(s)
        lm_comp_set(s, false, -20, 4, 0, 1, 100, 0)
        #expect(lm_comp_allocate(s, 2, 2, 4096, 48_000))
        #expect(abs(run(s, blocks: 2) - 0.5) < 1e-4, "unity by default")
        lm_comp_set_fader(s, -6, false)
        #expect(abs(20 * log10f(run(s) / 0.5) - (-6)) < 0.05)
        lm_comp_set_fader(s, 0, true)
        #expect(abs(run(s)) < 1e-6, "channel mute")
        lm_comp_set_fader(s, -95, false)
        #expect(abs(run(s)) < 1e-6, "fader at −∞")
    }

    @Test func faderRampsWithoutClicks() {
        let s = UnsafeMutablePointer<LMCompStage>.allocate(capacity: 1)
        defer { lm_comp_deallocate(s); s.deallocate() }
        lm_comp_init(s)
        lm_comp_set(s, false, -20, 4, 0, 1, 100, 0)
        #expect(lm_comp_allocate(s, 1, 1, 4096, 48_000))
        let f = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let input = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 256)!
        let output = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 256)!
        input.frameLength = 256
        output.frameLength = 256
        for i in 0..<256 { input.floatChannelData![0][i] = 1 }
        lm_comp_set_fader(s, 0, true)   // mute from unity: must fade, not jump
        lm_comp_process(s, input.audioBufferList, output.mutableAudioBufferList, 256)
        let y = output.floatChannelData![0]
        var maxStep: Float = 0
        for i in 1..<256 { maxStep = max(maxStep, abs(y[i] - y[i - 1])) }
        #expect(y[0] > 0.9 && maxStep < 0.01, "first \(y[0]), max step \(maxStep)")
    }

    @Test func eqResponseMatchesSettings() {
        var eq = PEQ()
        #expect(abs(Response.peqDb(eq, at: 1000)) < 0.01, "flat EQ")
        eq.highMid.gainDb = 6
        eq.highMid.frequency = 2000
        #expect(abs(Response.peqDb(eq, at: 2000) - 6) < 0.05)
        eq.low.gainDb = -6
        #expect(abs(Response.peqDb(eq, at: 30) - (-6)) < 0.3)
        eq.low.type = .highPass
        eq.low.frequency = 100
        #expect(abs(Response.peqDb(eq, at: 100) - (-3.01)) < 0.1 && Response.peqDb(eq, at: 25) < -20)
        eq.enabled = false
        #expect(Response.peqDb(eq, at: 2000) == 0)
        let hp = ChainSettings.HighPass(enabled: true, frequency: 100)
        #expect(abs(Response.highPassDb(hp, at: 100) - (-3.01)) < 0.1, "Butterworth −3 dB at fc")
        #expect(Response.highPassDb(hp, at: 50) < -22, "24 dB/oct")
        let notch = Response.notchesDb([(frequency: 3000, depthDb: -12, q: 30)], at: 3000)
        #expect(abs(notch - (-12)) < 0.05)
    }

    @Test func compressorCurve() {
        var c = ChainSettings.Compressor()
        c.thresholdDb = -20; c.ratio = 4; c.kneeDb = 0; c.makeupGainDb = 2
        #expect(abs(Response.compressorOutDb(c, inputDb: -40) - (-38)) < 1e-4)
        #expect(abs(Response.compressorOutDb(c, inputDb: -8) - (-20 + 3 + 2)) < 1e-4)
        c.enabled = false
        #expect(Response.compressorOutDb(c, inputDb: -8) == -8)
    }

    /// 0.5 s of a constant-amplitude signal through the clean stage (HPF off) → last output sample.
    private func runClean(_ s: UnsafeMutablePointer<LMCleanStage>, level: Float, seconds: Double = 0.5) -> Float {
        let f = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let input = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 480)!
        let output = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 480)!
        input.frameLength = 480
        output.frameLength = 480
        for c in 0..<2 { for i in 0..<480 { input.floatChannelData![c][i] = level } }
        for _ in 0..<Int(seconds * 100) { lm_clean_process(s, input.audioBufferList, output.mutableAudioBufferList, 480) }
        return output.floatChannelData![0][479]
    }

    @Test func preampCompressorLevelsAndMatchesCurve() {
        let s = UnsafeMutablePointer<LMCleanStage>.allocate(capacity: 1)
        defer { lm_clean_deallocate(s); s.deallocate() }
        lm_clean_init(s)
        lm_clean_set_hpf(s, false, 100)
        #expect(lm_clean_allocate(s, 2, 2, 4096, 48_000))
        #expect(runClean(s, level: 0.5) == 0.5, "bypassed by default = untouched")

        var p = ChainSettings.PreampComp()
        p.enabled = true
        p.amountPercent = 70
        lm_clean_set_precomp(s, true, 0.7, false, 0)
        let loud = runClean(s, level: 0.5, seconds: 1.5)
        let expected = Response.preampOutDb(p, inputDb: 20 * log10f(0.5))
        #expect(abs(20 * log10f(loud) - expected) < 0.3, "steady state \(20 * log10f(loud)) vs curve \(expected)")
        #expect(lm_clean_precomp_reduction_db(s) < -3)

        // Fast mode reaches the same static curve; output trim adds on top.
        lm_clean_set_precomp(s, true, 0.7, true, 4)
        p.outputDb = 4
        let trimmed = runClean(s, level: 0.5, seconds: 1)
        #expect(abs(20 * log10f(trimmed) - Response.preampOutDb(p, inputDb: 20 * log10f(0.5))) < 0.3)

        // More amount = more reduction of a loud voice, quiet signals mostly untouched.
        let c0 = Response.preampCurve(amountPercent: 10), c1 = Response.preampCurve(amountPercent: 90)
        #expect(c1.thresholdDb < c0.thresholdDb && c1.ratio > c0.ratio)
        var q = ChainSettings.PreampComp(); q.enabled = true; q.amountPercent = 90
        #expect(abs(Response.preampOutDb(q, inputDb: -60) - (-60 + c1.makeupDb)) < 0.01)
    }

    @Test func preampBypassIsClickFree() {
        let s = UnsafeMutablePointer<LMCleanStage>.allocate(capacity: 1)
        defer { lm_clean_deallocate(s); s.deallocate() }
        lm_clean_init(s)
        lm_clean_set_hpf(s, false, 100)
        #expect(lm_clean_allocate(s, 1, 1, 4096, 48_000))
        let f = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let input = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 256)!
        let output = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 256)!
        input.frameLength = 256
        output.frameLength = 256
        for i in 0..<256 { input.floatChannelData![0][i] = 0.8 }
        lm_clean_set_precomp(s, true, 1.0, true, 0)
        lm_clean_process(s, input.audioBufferList, output.mutableAudioBufferList, 256)
        let y = output.floatChannelData![0]
        var maxStep: Float = 0
        for i in 1..<256 { maxStep = max(maxStep, abs(y[i] - y[i - 1])) }
        #expect(abs(y[0] - 0.8) < 0.01 && maxStep < 0.01, "first \(y[0]), max step \(maxStep)")
    }

    @Test func oldPresetWithoutPreampDecodes() throws {
        let json = #"{"inputGainDb": 3, "gate": {"enabled": true}}"#.data(using: .utf8)!
        let s = try ChainSettings.decodeLenient(from: json)
        #expect(s.inputGainDb == 3 && s.preampComp == ChainSettings.PreampComp())
    }
}
