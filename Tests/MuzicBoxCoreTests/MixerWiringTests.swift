import AVFoundation
import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

/// Phase 3: scene model + migration, FS/tune limits, the legacy shim, channel offsets, and the IO
/// callback driving the mixer.
@Suite struct SceneMigrationTests {
    /// An old single-channel preset body, as the app wrote it (every key present), with non-defaults.
    static func oldChain() -> ChainSettings {
        var c = PresetStore.karaokeChain
        c.inputGainDb = 4
        c.notches = [.init(frequency: 2500, depthDb: -9, q: 30)]
        c.autotune.enabled = true
        c.autotune.key = 7
        c.preampComp.enabled = true
        c.appChannel.trimDb = -5
        c.appChannel.eq = .init(enabled: true, lowFrequency: 150, lowGainDb: 3, midFrequency: 1000, midGainDb: -4,
                                midBandwidth: 1.5, highFrequency: 8000, highGainDb: 2)
        return c
    }

    @Test func oldPresetJSONMigratesToScene() throws {
        let old = Self.oldChain()
        let json = try JSONEncoder().encode(old)
        let m = try MixerSettings.decodeLenient(from: json)
        #expect(m.channels.count == 8)
        // CH 1 = the old mic chain.
        let ch = m.channels[0]
        #expect(ch.inputGainDb == 4 && ch.highPass == old.highPass && ch.gate == old.gate && ch.preampComp == old.preampComp)
        #expect(ch.feedback == old.feedback && ch.notches == old.notches && ch.autotune == old.autotune)
        #expect(ch.eq == old.eq && ch.compressor == old.compressor)
        // FX: parameters moved; the old mixes became CH 1's send (delay 10 % + reverb 20 % → W = 0.28).
        #expect(m.fx.delay.enabled && m.fx.delay.timeMs == 180 && m.fx.delay.feedbackPercent == 20 && m.fx.delay.lowPassCutoff == 6000)
        #expect(m.fx.reverb.enabled && m.fx.reverb.preset == .mediumHall)
        let w: Float = 1 - 0.9 * 0.8
        #expect(abs(ch.sends.fxDb - 20 * log10(w / (1 - w))) < 0.01, "fx send \(ch.sends.fxDb)")
        #expect(ch.sends.main && ch.sends.monDb <= -90 && ch.sends.subDb <= -90)
        // CH 2 from appChannel: trim + 3-band EQ → PEQ with the same response.
        let app = m.channels[1]
        #expect(app.inputGainDb == -5)
        #expect(app.eq.low.type == .lowShelf && app.eq.high.type == .highShelf && app.eq.lowMid.type == .peak)
        #expect(abs(app.eq.lowMid.q - PEQ.q(fromOctaves: 1.5)) < 0.01 && app.eq.lowMid.gainDb == -4)
        for f in [60.0, 400, 1000, 3000, 12_000] {
            #expect(abs(Response.eqDb(old.appChannel.eq, at: f) - Response.peqDb(app.eq, at: f)) < 0.3, "CH 2 EQ at \(f) Hz")
        }
        #expect(app.sends.fxDb <= -90, "app channel had no reverb")
        // CH 3–8 neutral, limiter kept.
        #expect(m.channels[2...].allSatisfy { !$0.highPass.enabled && !$0.compressor.enabled && !$0.feedback.enabled })
        #expect(m.limiter == old.limiter)
    }

    @Test func oldFileInPresetStoreLoadsMigrated() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muzicbox-mig-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Exactly what the single-channel app saved: {"name", "version": 1, "settings": ChainSettings}.
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.oldChain()))
        let file = try JSONSerialization.data(withJSONObject: ["name": "Cũ", "version": 1, "settings": body])
        try file.write(to: dir.appendingPathComponent("Cũ.json"))
        let store = PresetStore(directory: dir)
        let p = try #require(store.preset(named: "Cũ"))
        #expect(p.version == 1)
        #expect(p.mixer == MixerSettings(migrating: Self.oldChain()))
        // Saving it again writes the scene shape (and reads back identical).
        try store.save(name: "Cũ 2", mixer: p.mixer)
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url(for: "Cũ 2"))) as? [String: Any]
        #expect((raw?["settings"] as? [String: Any])?["channels"] != nil)
        #expect(PresetStore(directory: dir).preset(named: "Cũ 2")?.mixer == p.mixer)
    }

    @Test func builtInsAreMigratedChains() {
        let k = PresetStore.builtIns.first { $0.name == "Karaoke" }!
        #expect(k.mixer == MixerSettings(migrating: PresetStore.karaokeChain))
        #expect(k.mixer.channels[0].highPass.frequency == 90)
        // Ballad: delay 14 % + reverb 35 %.
        let b = PresetStore.builtIns.first { $0.name == "Ballad nhiều reverb" }!
        let w: Float = 1 - 0.86 * 0.65
        #expect(abs(b.mixer.channels[0].sends.fxDb - 20 * log10(w / (1 - w))) < 0.01)
    }

    @Test func sceneRoundTripsThroughJSON() throws {
        var m = MixerSettings()
        m.channels[3].name = "Guitar"
        m.channels[3].balance = -0.4
        m.channels[3].sends = .init()
        m.channels[3].sends.monDb = -3
        m.channels[3].sends.subPre = true
        m.channels[5].eq.highMid.gainDb = 4.5
        m.fx.returnDb = -2
        m.fx.reverb.preset = .plate
        let data = try JSONEncoder().encode(m)
        #expect(try JSONDecoder().decode(MixerSettings.self, from: data) == m)
        #expect(try MixerSettings.decodeLenient(from: data) == m)
        for p in PresetStore.builtIns {
            let back = try JSONDecoder().decode(Preset.self, from: JSONEncoder().encode(p))
            #expect(back == p)
        }
    }

    @Test func partialJSONKeepsDefaultsAndPadsChannels() throws {
        let json = #"{"channels": [{"inputGainDb": 6, "sends": {"fxDb": -12}}, {"name": "Nhạc", "bogus": 1}, "garbage"], "fx": {"returnDb": -4}, "future": true}"#
        let m = try MixerSettings.decodeLenient(from: Data(json.utf8))
        let d = MixerSettings()
        #expect(m.channels.count == 8)
        #expect(m.channels[0].inputGainDb == 6 && m.channels[0].sends.fxDb == -12)
        #expect(m.channels[0].highPass == d.channels[0].highPass, "missing key → CH 1's default (the mic chain)")
        #expect(m.channels[0].sends.monPre, "missing nested key → default")
        #expect(m.channels[1].name == "Nhạc" && m.channels[1].eq == d.channels[1].eq)
        #expect(m.channels[2] == d.channels[2], "undecodable entry → default")
        #expect(Array(m.channels[3...]) == Array(d.channels[3...]), "padded")
        #expect(m.fx.returnDb == -4 && m.fx.reverb == d.fx.reverb)
        // Truncated to 8.
        let ten = "{\"channels\": [" + Array(repeating: "{}", count: 10).joined(separator: ",") + "]}"
        #expect(try MixerSettings.decodeLenient(from: Data(ten.utf8)).channels.count == 8)
        // An empty body is a fresh scene.
        #expect(try MixerSettings.decodeLenient(from: Data("{}".utf8)) == MixerSettings())
    }

    @Test func freshInstallDefaults() {
        let m = MixerSettings()
        let old = ChainSettings()
        var mic = ChannelSettings(chain: old)
        mic.name = "MIC"
        mic.sends.fxDb = MixerSettings.fxSendDb(delay: old.delay, reverb: old.reverb)
        #expect(m.channels[0] == mic)
        #expect(abs(m.channels[0].sends.fxDb - (-19.085)) < 0.01, "reverb 10 % → −19.1 dB")
        #expect(m.channels[0].feedback.enabled && m.channels[0].compressor.enabled && m.channels[0].highPass.enabled)
        #expect(!m.channels[1].feedback.enabled && !m.channels[1].compressor.enabled && !m.channels[1].highPass.enabled)
        let r = ChannelRouting.defaults(appSource: .allApps)
        #expect(r.count == 8 && r[0].source == .interface(firstChannel: 0, stereo: false) && r[1].source == .app(.allApps))
        #expect(r[2...].allSatisfy { $0.source == .off })
        #expect(ChannelRouting.defaults()[1].source == .off)
        // Routing JSON round trip (persisted by the app layer).
        let back = try? JSONDecoder().decode([ChannelRouting].self, from: JSONEncoder().encode(r))
        #expect(back == r)
        #expect(ChannelRouting.normalized([ChannelRouting(faderDb: 40)]).count == 8)
        #expect(ChannelRouting.normalized([ChannelRouting(faderDb: 40)])[0].faderDb == 10)
    }

    @Test func fxSendFormula() {
        #expect(MixerSettings.fxSendDb(delayMix: 0, delayOn: false, reverbMix: 50, reverbOn: true) == 0)
        #expect(abs(MixerSettings.fxSendDb(delayMix: 12, delayOn: false, reverbMix: 35, reverbOn: true) - (-5.37)) < 0.01,
                "disabled delay does not count")
        #expect(MixerSettings.fxSendDb(delayMix: 0, delayOn: true, reverbMix: 0, reverbOn: true) == -90)
        #expect(MixerSettings.fxSendDb(delayMix: 0, delayOn: false, reverbMix: 95, reverbOn: true) == 10, "clamped")
        // Both off: the mixes still count (re-enabling restores the level; the return is silent meanwhile).
        #expect(abs(MixerSettings.fxSendDb(delayMix: 0, delayOn: false, reverbMix: 10, reverbOn: false) - (-19.085)) < 0.01)
        var fx = FXBusSettings()
        fx.reverb.enabled = false
        #expect(fx.returnsSilence)
        fx.delay.enabled = true
        #expect(!fx.returnsSilence)
        // Inverse.
        #expect(MixerSettings.legacyMixPercent(fromSendDb: 0) == 50)
        #expect(abs(MixerSettings.legacyMixPercent(fromSendDb: -19.085) - 10) < 0.05)
        #expect(MixerSettings.legacyMixPercent(fromSendDb: -90) == 0)
    }

    @Test func appleCompressorMapsToTheCKernel() throws {
        var c = ChainSettings.Compressor()
        c.type = .apple
        c.headroomDb = 10
        c.thresholdDb = -18
        let n = c.normalizedForC()
        #expect(n.type == .muzicBox && n.ratio == 3 && n.kneeDb == 6 && n.thresholdDb == -18 && n.attackMs == c.attackMs)
        c.headroomDb = 1
        #expect(c.normalizedForC().ratio == 10)
        var old = ChainSettings()
        old.compressor = c
        #expect(MixerSettings(migrating: old).channels[0].compressor.type == .muzicBox)
        let json = #"{"channels": [{"compressor": {"type": "apple", "headroomDb": 5}}]}"#
        #expect(try MixerSettings.decodeLenient(from: Data(json.utf8)).channels[0].compressor.ratio == 5)
    }
}

@Suite struct ChannelLimitTests {
    @Test func atMostTwoFeedbackAndTuneChannels() {
        var m = MixerSettings()   // CH 1 has FS on by default
        #expect(m.feedbackChannels == [0])
        var ok = m.setFeedback(true, channel: 3)
        #expect(ok)
        ok = m.setFeedback(true, channel: 5)
        #expect(!ok, "third FS channel is refused")
        #expect(m.feedbackChannels == [0, 3])
        ok = m.setFeedback(false, channel: 0) && m.setFeedback(true, channel: 5)
        #expect(ok && m.feedbackChannels == [3, 5])
        ok = m.setAutotune(true, channel: 1) && m.setAutotune(true, channel: 2)
        #expect(ok)
        ok = m.setAutotune(true, channel: 7)
        #expect(!ok && m.tuneChannels == [1, 2])
        ok = m.setAutotune(true, channel: 1)
        #expect(ok, "already on: allowed")
        ok = m.setFeedback(true, channel: 9)
        #expect(!ok, "out of range")
    }

    @Test func decodeClearsChannelsPastTheLimit() throws {
        var m = MixerSettings()
        for i in 0..<5 {
            m.channels[i].feedback.enabled = true
            m.channels[i].autotune.enabled = true
        }
        let cleared = m.enforceLimits()
        #expect(m.feedbackChannels == [0, 1] && m.tuneChannels == [0, 1])
        #expect(cleared.count == 6 && cleared.first == "CH 3: feedback suppressor")
        var bad = MixerSettings()
        for i in 0..<4 { bad.channels[i].feedback.enabled = true }
        // decodeLenient enforces it too (a hand-edited preset).
        let decoded = try MixerSettings.decodeLenient(from: JSONEncoder().encode(bad))
        #expect(decoded.feedbackChannels == [0, 1])
    }

    /// The engine enables the kernels only on the first two channels, whatever the scene says.
    @Test @MainActor func engineEnablesOnlyTheFirstTwo() {
        let e = AudioEngineManager(devices: DeviceManager(listen: false))
        var m = MixerSettings()
        for i in 0..<4 {
            m.channels[i].feedback.enabled = true
            m.channels[i].autotune.enabled = true
        }
        e.mixer = m
        func fs(_ i: Int) -> Bool { lm_load_i32(&lm_strip_fs(e.strip(i))!.pointee.enabled) != 0 }
        func tune(_ i: Int) -> Bool { lm_load_i32(&lm_strip_tune(e.strip(i))!.pointee.enabled) != 0 }
        #expect(fs(0) && fs(1) && !fs(2) && !fs(3))
        #expect(tune(0) && tune(1) && !tune(2) && !tune(3))
        // Freeing a slot hands it to the next channel in order.
        e.mixer.channels[0].feedback.enabled = false
        #expect(!fs(0) && fs(1) && fs(2) && !fs(3))
    }
}

@Suite @MainActor struct RoutingWiringTests {
    @Test func routingThroughRealAPI() async {
        let e = AudioEngineManager(devices: DeviceManager(listen: false))
        e.channelRouting[0].faderDb = -6
        e.channelRouting[0].muted = true
        e.channelRouting[1].faderDb = 3
        e.channelRouting[1].muted = true
        #expect(e.channelRouting[0].faderDb == -6 && e.channelRouting[0].muted && e.channelRouting[1].faderDb == 3 && e.channelRouting[1].muted)
        await e.setSource(.app(.allApps), channel: 1)
        #expect(e.channelRouting[1].source == .app(.allApps))
        await e.setSource(.off, channel: 1)
        #expect(e.channelRouting[1].source == .off)
        await e.setSource(.interface(firstChannel: 1, stereo: false), channel: 0)
        #expect(e.channelRouting[0].source == .interface(firstChannel: 1, stereo: false))
        await e.setSource(.interface(firstChannel: 0, stereo: true), channel: 0)
        #expect(e.channelRouting[0].source == .interface(firstChannel: 0, stereo: true))
        var saved: [ChannelRouting]?
        e.onRoutingChange = { saved = $0 }
        e.channelRouting[4].solo = true
        #expect(saved?[4].solo == true)
    }

    @Test func sceneEditsThroughMixer() {
        let e = AudioEngineManager(devices: DeviceManager(listen: false))
        e.mixer = MixerSettings(migrating: SceneMigrationTests.oldChain())
        let before = e.mixer
        e.mixer.channels[0].gate.thresholdDb = -40
        var expected = before
        expected.channels[0].gate.thresholdDb = -40
        #expect(e.mixer == expected, "nothing else moved")
        e.mixer.channels[1].inputGainDb = 6
        #expect(e.mixer.channels[1].inputGainDb == 6)
        e.mixer.fx.delay.timeMs = 375
        #expect(e.mixer.fx.delay.timeMs == 375)
    }
}

@Suite struct ChannelPlannerTests {
    typealias M = AggregateLayout.Member
    typealias T = AggregateLayout.Tap

    @Test func outputWithInputsMicSubMonitorAndTaps() {
        // USB interface as output (2 in / 4 out), a separate mic interface (8 in / 2 out), sub (0/2),
        // monitor headphones (0/2), two taps.
        let layout = AggregateLayout(members: [M(uid: "out", inputs: 2, outputs: 4), M(uid: "mic", inputs: 8, outputs: 2),
                                               M(uid: "sub", inputs: 0, outputs: 2), M(uid: "mon", inputs: 0, outputs: 2)],
                                     taps: [T(uid: "TAP-A", channels: 2), T(uid: "tap-b", channels: 2)])
        #expect(layout.totalInputs == 14 && layout.totalOutputs == 10)
        let sources: [ChannelSource] = [.interface(firstChannel: 0, stereo: false), .app(.allApps),
                                        .interface(firstChannel: 6, stereo: true), .app(.app(bundleID: "com.x", name: "X")),
                                        .interface(firstChannel: 7, stereo: true), .off, .app(.off), .app(.allApps)]
        let plans = ChannelPlanner.strips(sources: sources, micEnabled: true, interfaceUID: "mic",
                                          tapUIDs: ["all": "tap-a", "bundle:com.x": "TAP-B"], layout: layout)
        #expect(plans[0] == StripPlan(offset: 2, channels: 1), "mic inputs follow the output device's 2 inputs")
        #expect(plans[1] == StripPlan(offset: 10, channels: 2), "taps after every member's inputs (UIDs case-insensitive)")
        #expect(plans[2] == StripPlan(offset: 8, channels: 2))
        #expect(plans[3] == StripPlan(offset: 12, channels: 2))
        #expect(plans[4].channels == 0 && plans[4].status != nil, "pair 8–9 does not exist on an 8-input interface")
        #expect(plans[5] == .off && plans[6] == .off)
        #expect(plans[7] == plans[1], "same app source shares the tap")
        #expect(ChannelPlanner.outputs(of: "sub", layout: layout)! == (6, 2))
        #expect(ChannelPlanner.outputs(of: "mon", layout: layout)! == (8, 2))
        #expect(ChannelPlanner.outputs(of: "nope", layout: layout) == nil)
    }

    @Test func micOffAndDirectDevice() {
        // Direct: the output device is also the interface (no aggregate, no taps).
        let direct = AggregateLayout(members: [M(uid: "iface", inputs: 2, outputs: 2)])
        let src: [ChannelSource] = [.interface(firstChannel: 1, stereo: false), .interface(firstChannel: 0, stereo: true)]
        #expect(ChannelPlanner.strips(sources: src, micEnabled: true, interfaceUID: "iface", tapUIDs: [:], layout: direct)
                == [StripPlan(offset: 1, channels: 1), StripPlan(offset: 0, channels: 2)])
        let off = ChannelPlanner.strips(sources: src, micEnabled: false, interfaceUID: nil, tapUIDs: [:], layout: direct)
        #expect(off.allSatisfy { $0.channels == 0 && $0.status == "MIC OFF" })
        // MIC OFF with a tap only (output without inputs): the tap starts at 0.
        let tapOnly = AggregateLayout(members: [M(uid: "spk", inputs: 0, outputs: 2)], taps: [T(uid: "t", channels: 2)])
        #expect(ChannelPlanner.strips(sources: [.app(.allApps)], micEnabled: false, interfaceUID: nil, tapUIDs: ["all": "t"],
                                      layout: tapOnly) == [StripPlan(offset: 0, channels: 2)])
        // A tap that failed / is missing from the layout.
        let missing = ChannelPlanner.strips(sources: [.app(.allApps)], micEnabled: true, interfaceUID: nil, tapUIDs: ["all": "zz"],
                                            layout: tapOnly)
        #expect(missing[0].channels == 0 && missing[0].status != nil)
        #expect(ChannelPlanner.strips(sources: [.app(.allApps)], micEnabled: true, interfaceUID: nil, tapUIDs: [:],
                                      layout: tapOnly)[0].status != nil)
        // Mono tap → mono strip.
        let mono = AggregateLayout(members: [M(uid: "spk", inputs: 0, outputs: 2)], taps: [T(uid: "t", channels: 1)])
        #expect(ChannelPlanner.strips(sources: [.app(.allApps)], micEnabled: true, interfaceUID: nil, tapUIDs: ["all": "t"],
                                      layout: mono) == [StripPlan(offset: 0, channels: 1)])
    }

    @Test(arguments: 0...3)
    func tapsFollowEveryMemberInput(tapCount: Int) {
        // Interface = mic + monitor (one member), output with no inputs, a mono-output sub.
        let taps = (0..<tapCount).map { T(uid: "t\($0)", channels: 2) }
        let layout = AggregateLayout(members: [M(uid: "out", inputs: 0, outputs: 2), M(uid: "iface", inputs: 4, outputs: 4),
                                               M(uid: "sub", inputs: 1, outputs: 1)], taps: taps)
        var sources: [ChannelSource] = [.interface(firstChannel: 3, stereo: false)]
        var keys: [String: String] = [:]
        for i in 0..<tapCount {
            sources.append(.app(.app(bundleID: "b\(i)", name: "B\(i)")))
            keys["bundle:b\(i)"] = "t\(i)"
        }
        let plans = ChannelPlanner.strips(sources: sources, micEnabled: true, interfaceUID: "iface", tapUIDs: keys, layout: layout)
        #expect(plans[0] == StripPlan(offset: 3, channels: 1))
        for i in 0..<tapCount { #expect(plans[i + 1] == StripPlan(offset: 5 + 2 * i, channels: 2)) }
        #expect(ChannelPlanner.outputs(of: "iface", layout: layout)! == (2, 2), "monitor on the interface: its first pair")
        #expect(ChannelPlanner.outputs(of: "sub", layout: layout)! == (6, 1))
        #expect(layout.totalInputs == 5 + 2 * tapCount)
    }
}

/// The IO callback with the mixer attached, no hardware: injected capture → mixer → engine (input node
/// serves MAIN) → outputs, monitor and aux sub.
@Suite struct MixerIOTests {
    @Test func unityStripReachesMainMonitorAndSub() throws {
        let frames: UInt32 = 256
        let io = UnsafeMutablePointer<LMIO>.allocate(capacity: 1)
        lm_io_init(io)
        let mixer = UnsafeMutablePointer<LMMixer>.allocate(capacity: 1)
        lm_mixer_init(mixer)
        let monitor = UnsafeMutablePointer<LMMonitorStage>.allocate(capacity: 1)
        lm_monitor_init(monitor)
        let sub = UnsafeMutablePointer<LMSubStage>.allocate(capacity: 1)
        lm_sub_init(sub)
        defer {
            lm_io_unbind_engine(io)
            lm_io_deallocate(io)
            io.deallocate()
            lm_mixer_deallocate(mixer)
            mixer.deallocate()
            monitor.deallocate()
            sub.deallocate()
        }
        // Strip 3 = capture 2–3 (stereo), neutral, MON 0 dB pre, SUB 0 dB.
        let s = lm_mixer_strip(mixer, 2)!
        lm_strip_set_mon(s, 0, true)
        lm_strip_set_sub(s, 0, false)
        #expect(lm_mixer_set_source(mixer, 2, 2, 2))
        #expect(lm_mixer_allocate(mixer, 4096, 48_000))
        lm_sub_set(sub, true, 90, true, false, 30, false, 0, 0, false)
        lm_sub_set_aux(sub, true)
        lm_sub_reset(sub, 48_000)
        lm_monitor_reset(monitor, 48_000)

        #expect(lm_io_allocate(io, 4, false, 0, 1, 0, 0, 4096, 48_000))
        #expect(lm_io_set_mixer(io, mixer))
        lm_io_set_monitor(io, monitor, 2, 2)
        lm_io_set_sub(io, sub, 4, 1)
        var cap = [Float](repeating: 0, count: 4 * Int(frames))
        for i in 0..<Int(frames) {
            cap[2 * Int(frames) + i] = 0.25    // capture ch 3 (L)
            cap[3 * Int(frames) + i] = -0.125  // capture ch 4 (R)
            cap[i] = 0.9                       // ch 1: not routed, must not appear
        }
        #expect(lm_io_test_inject_capture(io, cap, 4, frames))

        let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.realtime, format: stereo, maximumFrameCount: 4096)
        #expect(lm_io_bind_engine(io, engine, stereo))
        engine.connect(engine.inputNode, to: engine.mainMixerNode, format: stereo)
        engine.prepare()
        try engine.start()
        defer { engine.stop() }

        // 5 device outputs: main L/R, monitor L/R, sub.
        let layout5 = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 5)!
        let outFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout5)
        let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: frames)!
        out.frameLength = frames
        var flags = AudioUnitRenderActionFlags()
        var ts = AudioTimeStamp()
        ts.mFlags = .sampleTimeValid
        for cycle in 0..<40 {
            ts.mSampleTime = Double(cycle) * Double(frames)
            _ = lm_io_render(io, &flags, &ts, 0, frames, out.mutableAudioBufferList)
        }
        #expect(lm_io_input_errors(io) == 0 && lm_io_render_errors(io) == 0)
        let o = out.floatChannelData!
        let last = Int(frames) - 1
        #expect(abs(o[0][last] - 0.25) < 1e-4 && abs(o[1][last] + 0.125) < 1e-4, "MAIN = unity stereo strip: \(o[0][last]) \(o[1][last])")
        #expect(abs(o[2][last] - 0.25) < 1e-4 && abs(o[3][last] + 0.125) < 1e-4, "monitor = MON bus (0 dB, under the −1 dBFS ceiling)")
        // Aux sub: (L+R)/2 = 0.0625 DC; the 90 Hz crossover low-pass passes DC at unity.
        #expect(abs(o[4][last] - 0.0625) < 2e-3, "sub = SUB bus through the sub stage: \(o[4][last])")
        // MAIN view = the mixer's MAIN bus.
        let main = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: lm_io_main_view(io)!))
        #expect(main.count == 2 && abs(main[0].mData!.assumingMemoryBound(to: Float.self)[last] - 0.25) < 1e-6)
        #expect(abs(lm_strip_in_peak(s) - 0.25) < 1e-3)

        // Panic: the monitor fades out (MAIN mute is the output stage's job, not in this graph).
        lm_monitor_set_panic(monitor, true)
        for cycle in 40..<44 {
            ts.mSampleTime = Double(cycle) * Double(frames)
            _ = lm_io_render(io, &flags, &ts, 0, frames, out.mutableAudioBufferList)
        }
        #expect(o[2][last] == 0 && o[3][last] == 0)
    }

    /// CH 1 with its default chain processes exactly like the old standalone kernels did (input gain →
    /// HPF/gate/preamp comp → [FS] → [tune] → EQ (flat) → comp + fader): same kernels, same order. A
    /// stereo strip is unity on MAIN; a mono strip is −3.01 dB per side (constant-power pan).
    @Test @MainActor func defaultMicChainMatchesTheOldKernels() {
        let n = 480, blocks = 50
        var ch = MixerSettings().channels[0]
        ch.inputGainDb = 6
        ch.gate.enabled = true
        ch.preampComp.enabled = true
        ch.feedback.enabled = false   // the old FS stage with no notches is a pass-through too
        func signal(_ b: Int, _ i: Int) -> Float {
            let t = Float(b * n + i) / 48_000
            return 0.3 * sinf(2 * .pi * 220 * t) + 0.05 * sinf(2 * .pi * 40 * t)
        }

        // Old chain: standalone kernels, stereo, like EffectsChain + InputStage did.
        let clean = UnsafeMutablePointer<LMCleanStage>.allocate(capacity: 1)
        let comp = UnsafeMutablePointer<LMCompStage>.allocate(capacity: 1)
        defer { lm_clean_deallocate(clean); clean.deallocate(); lm_comp_deallocate(comp); comp.deallocate() }
        lm_clean_init(clean)
        lm_comp_init(comp)
        lm_clean_set_hpf(clean, ch.highPass.enabled, ch.highPass.frequency)
        lm_clean_set_gate(clean, ch.gate.enabled, ch.gate.thresholdDb, ch.gate.rangeDb, ch.gate.releaseMs)
        lm_clean_set_precomp(clean, true, ch.preampComp.amountPercent / 100, ch.preampComp.fast, ch.preampComp.outputDb)
        let c = ch.compressor
        lm_comp_set(comp, c.enabled, c.thresholdDb, c.ratio, c.kneeDb, c.attackMs, c.releaseMs, c.makeupGainDb)
        #expect(lm_clean_allocate(clean, 2, 2, 4096, 48_000) && lm_comp_allocate(comp, 2, 2, 4096, 48_000))
        let f = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buf = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(n))!
        buf.frameLength = AVAudioFrameCount(n)
        var old: [Float] = []
        let gain = powf(10, 6 / 20)
        for b in 0..<blocks {
            for i in 0..<n { let x = signal(b, i) * gain; buf.floatChannelData![0][i] = x; buf.floatChannelData![1][i] = x }
            lm_clean_process(clean, buf.audioBufferList, buf.mutableAudioBufferList, UInt32(n))
            lm_comp_process(comp, buf.audioBufferList, buf.mutableAudioBufferList, UInt32(n))
            old += Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: n))
        }

        // New: the same settings pushed to a strip the way the engine does (before allocate).
        for (channels, expectedGain) in [(UInt32(2), Float(1)), (UInt32(1), Float(sqrtf(0.5)))] {
            let t = TestMixer(frames: UInt32(n)) { tm in
                StripPush.push(tm.strip(0), ch, old: nil, fsAllowed: true, tuneAllowed: true, oldFSAllowed: nil, oldTuneAllowed: nil)
                _ = lm_mixer_set_source(tm.m, 0, 0, channels)
            }
            let cap = TestCapture(channels: 2, frames: n)
            var new: [Float] = []
            for b in 0..<blocks {
                cap.fill(0) { signal(b, $0) }
                cap.fill(1) { signal(b, $0) }
                t.process(cap)
                new += t.bus(LMBusMain, 0)
            }
            let maxErr = zip(old, new).map { abs($0 * expectedGain - $1) }.max() ?? 1
            #expect(maxErr < 1e-5, "\(channels) ch strip vs old chain: max error \(maxErr)")
        }
    }
}
