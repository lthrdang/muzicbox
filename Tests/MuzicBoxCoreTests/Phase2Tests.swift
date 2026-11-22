import AVFoundation
import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct CleanStageTests {
    static let rate = 48_000.0
    static let block: UInt32 = 512

    final class Rig {
        let s = UnsafeMutablePointer<MBCleanStage>.allocate(capacity: 1)
        let input: AVAudioPCMBuffer
        let output: AVAudioPCMBuffer
        init() {
            mb_clean_init(s)
            _ = mb_clean_allocate(s, 2, 2, 4096, CleanStageTests.rate)
            let f = AVAudioFormat(standardFormatWithSampleRate: CleanStageTests.rate, channels: 2)!
            input = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: CleanStageTests.block)!
            output = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: CleanStageTests.block)!
            input.frameLength = CleanStageTests.block
            output.frameLength = CleanStageTests.block
        }
        deinit { mb_clean_deallocate(s); s.deallocate() }

        /// Runs `seconds` of a sine (or silence if amplitude 0); returns output peak over the last half.
        func run(freq: Double, amplitude: Float, seconds: Double) -> Float {
            let blocks = Int(seconds * CleanStageTests.rate) / Int(CleanStageTests.block)
            var phase = 0.0
            var peak: Float = 0
            for b in 0..<blocks {
                for i in 0..<Int(CleanStageTests.block) {
                    let v = amplitude * Float(sin(phase))
                    phase += 2 * .pi * freq / CleanStageTests.rate
                    input.floatChannelData![0][i] = v
                    input.floatChannelData![1][i] = v
                }
                mb_clean_process(s, input.audioBufferList, output.mutableAudioBufferList, CleanStageTests.block)
                if b >= blocks / 2 {
                    for i in 0..<Int(CleanStageTests.block) { peak = max(peak, abs(output.floatChannelData![0][i])) }
                }
            }
            return peak
        }
    }

    static func db(_ x: Float) -> Float { 20 * log10f(max(x, 1e-9)) }

    @Test func highPassCutsRumbleKeepsVoice() {
        let rig = Rig()
        mb_clean_set_hpf(rig.s, true, 100)
        mb_clean_set_gate(rig.s, false, -55, -30, 200)
        let at30 = Self.db(rig.run(freq: 30, amplitude: 0.5, seconds: 0.5) / 0.5)
        let at100 = Self.db(rig.run(freq: 100, amplitude: 0.5, seconds: 0.5) / 0.5)
        let at1k = Self.db(rig.run(freq: 1000, amplitude: 0.5, seconds: 0.5) / 0.5)
        #expect(at30 < -35, "30 Hz should be ~−42 dB with 24 dB/oct at 100 Hz, got \(at30)")
        #expect(abs(at100 + 3) < 1, "−3 dB at the corner, got \(at100)")
        #expect(abs(at1k) < 0.2, "1 kHz passes, got \(at1k)")
    }

    @Test func highPassBypassIsTransparent() {
        let rig = Rig()
        mb_clean_set_hpf(rig.s, false, 200)
        let at30 = rig.run(freq: 30, amplitude: 0.5, seconds: 0.3)
        #expect(abs(at30 - 0.5) < 0.01)
    }

    @Test func gateClosesOnQuietAndOpensOnVoice() {
        let rig = Rig()
        mb_clean_set_hpf(rig.s, false, 100)
        mb_clean_set_gate(rig.s, true, -50, -30, 100)
        // Room hiss at −70 dBFS: gate must close and attenuate ~30 dB.
        let quiet = rig.run(freq: 1000, amplitude: 0.000316, seconds: 1.0)
        #expect(!mb_clean_gate_open(rig.s))
        #expect(Self.db(quiet / 0.000316) < -25)
        // Voice at −20 dBFS: gate opens, signal passes.
        let loud = rig.run(freq: 300, amplitude: 0.1, seconds: 0.5)
        #expect(mb_clean_gate_open(rig.s))
        #expect(abs(Self.db(loud / 0.1)) < 0.5)
    }
}

@Suite struct PresetTests {
    @Test func builtInsRoundTripThroughJSON() throws {
        for p in PresetStore.builtIns {
            let data = try JSONEncoder().encode(p)
            let back = try JSONDecoder().decode(Preset.self, from: data)
            #expect(back == p)
        }
        #expect(PresetStore.builtInNames == ["Phổ thông", "Nói", "Karaoke", "Ballad nhiều reverb"])
    }

    @Test func lenientDecodeKeepsDefaultsForMissingKeys() throws {
        // An "old" preset that only knows a few fields, plus an unknown one.
        let json = #"{"reverb": {"mixPercent": 42}, "gate": {"enabled": true}, "futureThing": 1, "eq": "garbage"}"#
        let s = try ChainSettings.decodeLenient(from: Data(json.utf8))
        #expect(s.reverb.mixPercent == 42)
        #expect(s.reverb.preset == ChainSettings.Reverb().preset)
        #expect(s.gate.enabled)
        #expect(s.gate.thresholdDb == ChainSettings.Gate().thresholdDb)
        #expect(s.eq == PEQ(), "wrong-typed value falls back to default")
    }

    @Test func storeSavesLoadsAndDeletes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muzicbox-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PresetStore(directory: dir)
        #expect(store.userPresets.isEmpty)

        // (API change: presets store a mixer scene; same checks on the scene.)
        var s = MixerSettings()
        s.fx.delay.enabled = true
        s.channels[0].notches = [.init(frequency: 2500, depthDb: -9, q: 30)]
        s.channels[4].sends.monDb = -6
        try store.save(name: "Phòng khách", mixer: s)

        let reopened = PresetStore(directory: dir)
        #expect(reopened.preset(named: "Phòng khách")?.mixer == s)
        #expect(throws: PresetStore.StoreError.self) { try reopened.save(name: "Karaoke", mixer: s) }

        try reopened.delete(name: "Phòng khách")
        #expect(reopened.userPresets.isEmpty)
    }
}

@Suite struct CompressorTests {
    @Test func gainComputerFollowsRatioAndKnee() {
        // Well below threshold: no reduction. 12 dB over at 4:1 → −9 dB.
        #expect(mb_comp_gain_db(-40, -20, 4, 6) == 0)
        #expect(abs(mb_comp_gain_db(-8, -20, 4, 6) - (-9)) < 1e-4)
        // At the threshold with a 6 dB knee: (1/4−1)·3²/12 = −0.5625 dB.
        #expect(abs(mb_comp_gain_db(-20, -20, 4, 6) - (-0.5625)) < 1e-4)
        #expect(mb_comp_gain_db(0, -20, 1, 6) == 0, "ratio 1 = no compression")
    }

    @Test func compressesLoudSignalWithoutDelay() {
        let s = UnsafeMutablePointer<MBCompStage>.allocate(capacity: 1)
        defer { mb_comp_deallocate(s); s.deallocate() }
        mb_comp_init(s)
        mb_comp_set(s, true, -20, 4, 0, 1, 100, 0)
        #expect(mb_comp_allocate(s, 2, 2, 4096, 48_000))
        let f = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let input = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 4800)!
        let output = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 4800)!
        input.frameLength = 4800
        output.frameLength = 4800
        // Impulse at sample 0 then constant 0 dBFS DC: output sample 0 must already be non-zero (no look-ahead).
        for c in 0..<2 { for i in 0..<4800 { input.floatChannelData![c][i] = 1.0 } }
        for _ in 0..<5 { mb_comp_process(s, input.audioBufferList, output.mutableAudioBufferList, 4800) }
        // 20 dB over at 4:1 → −15 dB steady state.
        let y = output.floatChannelData![0][4799]
        #expect(abs(20 * log10f(y) - (-15)) < 0.3, "got \(20 * log10f(y)) dB")
        #expect(abs(mb_comp_reduction_db(s) - (-15)) < 0.3)
    }
}
