import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

/// Scenes and preset files written before the reverb / echo split (one FX bus: delay → reverb in series,
/// one return, one FX send per channel), and the reverb stage of the engine graph.
@Suite struct FXBusMigrationTests {
    /// A v2 scene as the app wrote it with the single FX bus (CH 1 and CH 3 send to FX, CH 2 does not).
    static func oldScene(delayOn: Bool?, reverbOn: Bool?, preset: String = "plate", returnDb: Float = -3, returnMuted: Bool = false,
                         withFX: Bool = true) -> [String: Any] {
        var delay: [String: Any] = ["timeMs": 320, "feedbackPercent": 35, "lowPassCutoff": 5000]
        if let delayOn { delay["enabled"] = delayOn }
        var reverb: [String: Any] = ["preset": preset]
        if let reverbOn { reverb["enabled"] = reverbOn }
        var top: [String: Any] = [
            "version": 2,
            "channels": [
                ["name": "MIC", "sends": ["main": true, "monDb": -90, "monPre": true, "subDb": -90, "subPre": false, "fxDb": -8, "fxPre": false]],
                ["name": "APP", "sends": ["main": true, "monDb": -90, "monPre": true, "subDb": -90, "subPre": false, "fxDb": -90, "fxPre": false]],
                ["name": "GTR", "sends": ["main": true, "monDb": -90, "monPre": true, "subDb": -90, "subPre": false, "fxDb": -14, "fxPre": true]],
            ],
            "limiter": ["attackMs": 1, "releaseMs": 25],
        ]
        if withFX {
            top["fx"] = ["delay": delay, "reverb": reverb, "returnDb": returnDb, "returnMuted": returnMuted]
        }
        return top
    }

    static func decode(_ obj: [String: Any]) throws -> MixerSettings {
        try MixerSettings.decodeLenient(from: JSONSerialization.data(withJSONObject: obj))
    }

    @Test func reverbOnlySceneSendsToTheReverb() throws {
        let m = try Self.decode(Self.oldScene(delayOn: false, reverbOn: true))
        #expect(m.reverb.enabled && m.reverb.preset == .plate && m.reverb.returnDb == -3 && !m.reverb.returnMuted)
        #expect(!m.echo.enabled && m.echo.timeMs == 320 && m.echo.feedbackPercent == 35 && m.echo.lowPassCutoff == 5000)
        #expect(m.channels[0].sends.revDb == -8 && m.channels[0].sends.echoDb == -90, "no hidden echo send on CH 1")
        #expect(m.channels[2].sends.revDb == -14 && m.channels[2].sends.revPre && m.channels[2].sends.echoDb == -90)
        #expect(m.channels[1].sends.revDb == -90 && m.channels[1].sends.echoDb == -90)
        #expect(!m.echo.toReverb)
    }

    @Test func delayOnlySceneSendsToTheEcho() throws {
        let m = try Self.decode(Self.oldScene(delayOn: true, reverbOn: false))
        #expect(m.echo.enabled && !m.reverb.enabled && m.echo.returnDb == -3)
        #expect(m.channels[0].sends.echoDb == -8 && m.channels[0].sends.revDb == -90)
        #expect(m.channels[2].sends.echoDb == -14 && m.channels[2].sends.echoPre)
        #expect(!m.echo.toReverb)
    }

    /// The old bus ran delay → reverb in series at 100 % wet: the return was reverb(delay(send)).
    @Test func bothOnSceneKeepsTheSerialSound() throws {
        let m = try Self.decode(Self.oldScene(delayOn: true, reverbOn: true, preset: "largeHall2"))
        #expect(m.echo.enabled && m.reverb.enabled && m.reverb.preset == .largeHall2)
        #expect(m.echo.toReverb && m.echo.toReverbDb == 0 && m.echo.returnDb == -90, "echo heard only through the reverb")
        #expect(m.reverb.returnDb == -3)
        #expect(m.channels[0].sends.echoDb == -8 && m.channels[0].sends.revDb == -90)
        #expect(m.channels[2].sends.echoDb == -14 && m.channels[2].sends.revDb == -90)
    }

    @Test func bothOffSceneKeepsTheSendOnBoth() throws {
        let m = try Self.decode(Self.oldScene(delayOn: false, reverbOn: false, returnMuted: true))
        #expect(!m.echo.enabled && !m.reverb.enabled && m.reverb.returnMuted && m.echo.returnMuted)
        #expect(m.channels[0].sends.revDb == -8 && m.channels[0].sends.echoDb == -8)
    }

    @Test func missingKeysUseTheOldDefaults() throws {
        // Old defaults: reverb on (Phòng nhỏ), delay off, return 0 dB.
        var obj = Self.oldScene(delayOn: nil, reverbOn: nil)
        var fx = obj["fx"] as! [String: Any]
        fx["reverb"] = [String: Any]()
        fx.removeValue(forKey: "returnDb")
        obj["fx"] = fx
        let m = try Self.decode(obj)
        #expect(m.reverb.enabled && m.reverb.preset == .smallRoom && m.reverb.returnDb == 0 && !m.echo.enabled)
        #expect(m.channels[0].sends.revDb == -8 && m.channels[0].sends.echoDb == -90)
        // Unknown preset name → Phòng nhỏ.
        let odd = try Self.decode(Self.oldScene(delayOn: false, reverbOn: true, preset: "stadium"))
        #expect(odd.reverb.preset == .smallRoom)
    }

    @Test func sceneWithoutFXKeyStillMigratesItsSends() throws {
        let m = try Self.decode(Self.oldScene(delayOn: nil, reverbOn: nil, withFX: false))
        #expect(m.reverb == ReverbSettings() && m.echo == EchoSettings())
        #expect(m.channels[0].sends.revDb == -8 && m.channels[0].sends.echoDb == -90)
        #expect(m.channels[2].sends.revDb == -14 && m.channels[2].sends.revPre)
    }

    @Test func newSceneIgnoresStrayOldKeys() throws {
        var m = MixerSettings()
        m.reverb.load(.cathedral)
        m.channels[0].sends.echoDb = -4
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(m)) as! [String: Any]
        obj["fx"] = ["returnDb": -50]
        var chans = obj["channels"] as! [[String: Any]]
        var sends = chans[0]["sends"] as! [String: Any]
        sends["fxDb"] = 5
        chans[0]["sends"] = sends
        obj["channels"] = chans
        #expect(try Self.decode(obj) == m)
        #expect(!MixerSettings.isLegacyJSON(["version": 2, "reverb": [String: Any]()]), "a scene with a top-level reverb is not an old chain")
        #expect(MixerSettings.isLegacyJSON(["reverb": ["mixPercent": 10]]))
    }

    @Test func oldScenePresetFileLoadsMigrated() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muzicbox-fx-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = try JSONSerialization.data(withJSONObject: ["name": "Show", "version": 2,
                                                              "settings": Self.oldScene(delayOn: true, reverbOn: true)])
        try file.write(to: dir.appendingPathComponent("Show.json"))
        let p = try #require(PresetStore(directory: dir).preset(named: "Show"))
        #expect(p.mixer.echo.toReverb && p.mixer.channels[0].sends.echoDb == -8 && p.mixer.reverb.preset == .plate)
        // Saved again it has the new shape and reads back identical.
        let store = PresetStore(directory: dir)
        try store.save(name: "Show 2", mixer: p.mixer)
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url(for: "Show 2"))) as? [String: Any]
        let settings = try #require(raw?["settings"] as? [String: Any])
        #expect(settings["fx"] == nil && settings["reverb"] != nil && settings["echo"] != nil)
        #expect(PresetStore(directory: dir).preset(named: "Show 2")?.mixer == p.mixer)
    }

    @Test func loadedLevelsAreClamped() throws {
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(MixerSettings())) as! [String: Any]
        obj["reverb"] = ["returnDb": 60, "decaySeconds": 99]
        obj["echo"] = ["toReverbDb": 60, "returnDb": -500, "timeMs": 0]
        let m = try Self.decode(obj)
        #expect(m.reverb.returnDb == 10 && m.reverb.decaySeconds == 10)
        #expect(m.echo.toReverbDb == 10 && m.echo.returnDb == -90 && m.echo.timeMs == 20)
    }

    @Test func swiftAndCPresetListsMatch() {
        #expect(ReverbPreset.allCases.count == Int(MBReverbPresetCount.rawValue))
        for (i, p) in ReverbPreset.allCases.enumerated() {
            #expect(mb_reverb_preset_key(Int32(i)).map { String(cString: $0) } == p.rawValue)
            let s = ReverbSettings(preset: p)
            #expect(s.preset == p && s.clamped() == s, "\(p)")
        }
        #expect(ReverbSettings().preset == .smallRoom)
        var r = ReverbSettings()
        r.decaySeconds += 0.5
        #expect(r.preset == nil)
        r.decaySeconds = .nan
        r.width = 7
        #expect(r.clamped().decaySeconds == 0.2 && r.clamped().width == 1)
    }
}

@Suite struct ReverbStageTests {
    final class Stage {
        let s = UnsafeMutablePointer<MBReverbStage>.allocate(capacity: 1)
        let frames: UInt32 = 128
        var outL: [Float], outR: [Float]

        init() {
            mb_reverb_stage_init(s)
            _ = mb_reverb_stage_allocate(s, 2, 2, 512, 48_000)
            outL = [Float](repeating: 0, count: 128)
            outR = outL
        }
        deinit {
            mb_reverb_stage_destroy(s)
            s.deallocate()
        }

        /// One block of `x` on both inputs; returns the output.
        func run(_ x: (Int) -> Float, at n: Int) -> ([Float], [Float]) {
            let input = mb_reverb_stage_prepare(s, frames)!
            let abl = UnsafeMutableAudioBufferListPointer(input)
            for c in 0..<2 {
                let p = abl[c].mData!.assumingMemoryBound(to: Float.self)
                for i in 0..<Int(frames) { p[i] = x(n + i) }
            }
            let out = AudioBufferList.allocate(maximumBuffers: 2)
            defer { free(out.unsafeMutablePointer) }
            out.count = 2
            outL.withUnsafeMutableBufferPointer { l in
                outR.withUnsafeMutableBufferPointer { r in
                    out[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4, mData: l.baseAddress)
                    out[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4, mData: r.baseAddress)
                    mb_reverb_stage_process(s, input, out.unsafeMutablePointer, frames)
                }
            }
            return (outL, outR)
        }
    }

    @Test func offIsSilentAndSkipsTheKernel() {
        let st = Stage()
        #expect(st.s.pointee.reverb != nil)
        let (l, r) = st.run({ sinf(Float($0) * 0.05) * 0.5 }, at: 0)
        #expect(l.allSatisfy { $0 == 0 } && r.allSatisfy { $0 == 0 })
        #expect(!mb_reverb_stage_ran(st.s), "disabled: the kernel does not run")
    }

    @Test func onOffFadesAndThenStops() {
        let st = Stage()
        var p = ReverbSettings(preset: .largeHall).kernelParams
        mb_reverb_stage_set_params(st.s, &p)
        mb_reverb_stage_set_enabled(st.s, true)
        var n = 0, prev: Float = 0, worst: Float = 0, peak: Float = 0
        func block() {
            let (l, _) = st.run({ sinf(2 * .pi * 220 * Float($0) / 48_000) * 0.5 }, at: n)
            n += 128
            for v in l { worst = max(worst, abs(v - prev)); prev = v; peak = max(peak, abs(v)) }
        }
        for _ in 0..<200 { block() }
        #expect(peak > 0.01 && mb_reverb_stage_ran(st.s), "on: wet signal")
        mb_reverb_stage_set_enabled(st.s, false)
        for _ in 0..<5 { block() }   // 10 ms fade = 480 frames, then a block without the kernel
        #expect(st.outL.allSatisfy { $0 == 0 } && !mb_reverb_stage_ran(st.s), "faded out, then stopped")
        mb_reverb_stage_set_enabled(st.s, true)
        for _ in 0..<20 { block() }
        #expect(mb_reverb_stage_ran(st.s))
        // A 220 Hz tone at 0.5 moves ≤ 0.015 per sample; the reverb's own output stays near that, never a step.
        #expect(worst < 0.1, "max sample step \(worst)")
    }
}
