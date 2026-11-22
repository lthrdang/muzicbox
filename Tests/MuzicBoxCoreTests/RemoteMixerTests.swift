import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct RemoteMixerTests {
    private func decode(_ json: String) throws -> RemoteCommand { try RemoteCommand.decode(Data(json.utf8)) }

    @Test func channelCommandsDecodeAndClamp() throws {
        let c = try decode(#"{"channels": {"3": {"faderDb": 40, "balance": -7, "gainDb": -99, "monDb": -200, "revPre": true,"#
                           + #" "revDb": 40, "echoDb": -500, "echoPre": false,"#
                           + #" "hpfHz": 5, "compRatio": 99, "eq": {"low": {"gainDb": 3}}, "name": "  Guitar  ", "source": "in:2"}}}"#)
        let p = try #require(c.channels[3])
        #expect(p.floats["faderDb"] == 10 && p.floats["balance"] == -1 && p.floats["gainDb"] == -12)
        #expect(p.floats["monDb"] == -90 && p.floats["hpfHz"] == 20 && p.floats["compRatio"] == 20)
        #expect(p.floats["revDb"] == 10 && p.floats["echoDb"] == -90)
        #expect(p.bools["revPre"] == true && p.bools["echoPre"] == false && p.name == "Guitar" && p.source == "in:2")
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"channels": {"0": {"fxDb": -6}}}"#) }

        // Single-parameter form.
        let one = try decode(#"{"cmd": "channel", "ch": 5, "param": "faderDb", "value": -6}"#)
        #expect(one.channels[5]?.floats["faderDb"] == -6)

        // Rejected: unknown param, wrong type, bad channel, booleans as numbers.
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"channels": {"0": {"volume": 1}}}"#) }
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"channels": {"0": {"muted": 1}}}"#) }
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"channels": {"0": {"faderDb": true}}}"#) }
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"channels": {"8": {"muted": true}}}"#) }
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"cmd": "channel", "ch": -1, "param": "muted", "value": true}"#) }
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"cmd": "channel", "ch": 1.5, "param": "muted", "value": true}"#) }
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"cmd": "mixer"}"#) }
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"channels": {"0": {"name": "   "}}}"#) }
    }

    @Test func channelPatchAppliesToSceneAndRouting() throws {
        var m = MixerSettings()
        var r = ChannelRouting.defaults()
        let c = try decode(#"{"channels": {"2": {"faderDb": -6, "muted": true, "solo": true, "invert": true, "hpfOn": true,"#
                           + #" "hpfHz": 150, "gateOn": true, "gateDb": -50, "eqOn": false, "eq": {"highMid": {"gainDb": 30, "q": 2}},"#
                           + #" "compOn": true, "compThresholdDb": -20, "compRatio": 4, "compMakeupDb": 2, "balance": 0.5,"#
                           + #" "main": false, "monDb": -3, "monPre": false, "subDb": -10, "subPre": true, "revDb": -12, "revPre": true, "echoDb": -20, "name": "VOX 2"}}}"#)
        let refused = try #require(c.channels[2]).apply(channel: 2, mixer: &m, routing: &r)
        #expect(refused.isEmpty)
        let ch = m.channels[2]
        #expect(r[2].faderDb == -6 && r[2].muted && r[2].solo)
        #expect(ch.invert && ch.highPass.enabled && ch.highPass.frequency == 150 && ch.gate.enabled && ch.gate.thresholdDb == -50)
        #expect(!ch.eq.enabled && ch.eq.highMid.gainDb == PEQ.gainRange.upperBound && ch.eq.highMid.q == 2, "EQ clamped by PEQ")
        #expect(ch.compressor.enabled && ch.compressor.thresholdDb == -20 && ch.compressor.ratio == 4 && ch.compressor.makeupGainDb == 2)
        #expect(ch.balance == 0.5 && !ch.sends.main && ch.sends.monDb == -3 && !ch.sends.monPre)
        #expect(ch.sends.subDb == -10 && ch.sends.subPre && ch.sends.revDb == -12 && ch.sends.revPre && ch.name == "VOX 2")
        #expect(ch.sends.echoDb == -20 && !ch.sends.echoPre)
        #expect(m.channels[0] == MixerSettings().channels[0], "other channels untouched")
        #expect(r[2].source == ChannelRouting.defaults()[2].source, "the source is not applied by the patch")
    }

    @Test func feedbackAndTuneLimitIsRefused() throws {
        var m = MixerSettings()
        var r = ChannelRouting.defaults()
        for i in 0..<MixerSettings.channelCount { m.channels[i].feedback.enabled = false; m.channels[i].autotune.enabled = false }
        for i in [0, 1] {
            let p = try #require(try decode(#"{"channels": {"\#(i)": {"fbOn": true, "tuneOn": true}}}"#).channels[i])
            #expect(try p.apply(channel: i, mixer: &m, routing: &r).isEmpty)
        }
        // Third channel: both switches refused, the fader in the same patch still applies.
        let p = try #require(try decode(#"{"channels": {"4": {"fbOn": true, "tuneOn": true, "faderDb": -3}}}"#).channels[4])
        let refused = try p.apply(channel: 4, mixer: &m, routing: &r)
        #expect(refused.count == 2)
        #expect(refused[0].contains("CH 1, CH 2") && refused[0].contains("tối đa 2"))
        #expect(!m.channels[4].feedback.enabled && !m.channels[4].autotune.enabled && r[4].faderDb == -3)
        #expect(m.feedbackChannels == [0, 1] && m.tuneChannels == [0, 1])
        // Turning one off frees a slot.
        _ = try #require(try decode(#"{"channels": {"0": {"fbOn": false}}}"#).channels[0]).apply(channel: 0, mixer: &m, routing: &r)
        #expect(try p.apply(channel: 4, mixer: &m, routing: &r).count == 1, "FB now fits, tune still refused")
        #expect(m.feedbackChannels == [1, 4])

        // The old single-channel settings patch is limited too (CH 1).
        var m2 = m
        _ = try RemoteLegacy.apply(patch: ["autotune": ["enabled": false]], to: &m2)
        #expect(m2.tuneChannels == [1])
        m2.channels[2].autotune.enabled = true
        let legacyRefused = try RemoteLegacy.apply(patch: ["autotune": ["enabled": true, "key": 3]], to: &m2)
        #expect(legacyRefused.count == 1 && !m2.channels[0].autotune.enabled && m2.channels[0].autotune.key == 3)
    }

    @Test func oldCommandsMapToChannelsOneAndTwo() throws {
        let c = try decode(#"{"channelDb": -12, "channelMuted": true, "appDb": 99, "appMuted": false, "appSource": "bundle:com.spotify.client"}"#)
        #expect(c.channelDb == -12 && c.appDb == 10, "old fields still decoded")
        let all = c.allChannelPatches
        #expect(all[0]?.floats["faderDb"] == -12 && all[0]?.bools["muted"] == true)
        #expect(all[1]?.floats["faderDb"] == 10 && all[1]?.bools["muted"] == false && all[1]?.source == "bundle:com.spotify.client")
        // An explicit channels entry wins over the old key.
        let both = try decode(#"{"channelDb": -12, "channels": {"0": {"faderDb": -3}}}"#).allChannelPatches
        #expect(both[0]?.floats["faderDb"] == -3)

        var m = MixerSettings()
        var r = ChannelRouting.defaults()
        for (i, p) in all { try p.apply(channel: i, mixer: &m, routing: &r) }
        #expect(r[0].faderDb == -12 && r[0].muted && r[1].faderDb == 10 && !r[1].muted)
        let src = try ChannelSource.fromRemote(key: try #require(all[1]?.source), apps: [], inputChannels: 2)
        #expect(src == .app(.app(bundleID: "com.spotify.client", name: "com.spotify.client")))
    }

    @Test func legacySettingsPatchWritesOnlyGivenGroups() throws {
        var m = MixerSettings()
        m.channels[1].eq.highMid.gainDb = 0
        m.channels[1].eq.lowMid.frequency = 800
        let before = m
        try RemoteLegacy.apply(patch: ["inputGainDb": 99, "eq": ["lowMid": ["gainDb": 4]], "appChannel": ["eq": ["midGainDb": 5]],
                                       "reverb": ["mixPercent": 50], "limiter": ["releaseMs": 40]], to: &m)
        #expect(m.channels[0].inputGainDb == 24, "clamped")
        #expect(m.channels[0].eq.lowMid.gainDb == 4)
        #expect(m.channels[1].eq.highMid.gainDb == 5 && m.channels[1].eq.lowMid == before.channels[1].eq.lowMid,
                "only the changed 3-band field is written to CH 2's PEQ")
        #expect(abs(m.channels[0].sends.revDb) < 0.01, "reverb 50 % ≙ reverb send 0 dB")
        #expect(m.channels[0].sends.echoDb == before.channels[0].sends.echoDb)
        #expect(m.limiter.releaseMs == 40 && m.echo == before.echo && m.reverb == before.reverb)
        try RemoteLegacy.apply(patch: ["reverb": ["preset": "plate"], "delay": ["enabled": true, "mixPercent": 10]], to: &m)
        #expect(m.reverb.preset == .plate && m.echo.enabled && abs(m.channels[0].sends.echoDb - (-19.085)) < 0.01)
        #expect(m.channels[0].highPass == before.channels[0].highPass && m.channels[0].compressor == before.channels[0].compressor)
        try RemoteLegacy.apply(patch: ["compressor": ["type": "apple"]], to: &m)
        #expect(m.channels[0].compressor.type == .muzicBox, "only the C compressor exists")
        // The view shows the scene back.
        let view = RemoteLegacy.chain(from: m)
        #expect(view.inputGainDb == 24 && view.appChannel.eq.midGainDb == 5 && view.reverb.mixPercent == 50)
    }

    @Test func sourceKeys() throws {
        let apps = [AudioApp(bundleID: "com.apple.Music", name: "Music", isPlaying: true)]
        for s: ChannelSource in [.off, .interface(firstChannel: 3, stereo: false), .interface(firstChannel: 4, stereo: true),
                                 .app(.allApps), .app(.app(bundleID: "com.apple.Music", name: "Music"))] {
            #expect(try ChannelSource.fromRemote(key: s.remoteKey, apps: apps, inputChannels: 8) == s)
        }
        #expect(throws: RemoteCommand.Invalid.self) { try ChannelSource.fromRemote(key: "in:2", apps: [], inputChannels: 2) }
        #expect(throws: RemoteCommand.Invalid.self) { try ChannelSource.fromRemote(key: "st:1", apps: [], inputChannels: 2) }
        #expect(throws: RemoteCommand.Invalid.self) { try ChannelSource.fromRemote(key: "in:x", apps: [], inputChannels: 2) }
        #expect(throws: RemoteCommand.Invalid.self) { try ChannelSource.fromRemote(key: "bundle:", apps: [], inputChannels: 2) }
        #expect(throws: RemoteCommand.Invalid.self) { try ChannelSource.fromRemote(key: "mic", apps: [], inputChannels: 2) }
        #expect(try ChannelSource.fromRemote(key: "in:40", apps: [], inputChannels: 0) == .interface(firstChannel: 40, stereo: false),
                "unknown interface: any channel up to the maximum")
        let choices = RemoteState.sourceChoices(inputChannels: 4, apps: apps, assigned: [.app(.app(bundleID: "x.y", name: "Gone"))])
        #expect(choices.map { $0[0] } == ["off", "in:0", "in:1", "in:2", "in:3", "st:0", "st:2", "all", "bundle:com.apple.Music", "bundle:x.y"])
        #expect(choices[8][2] == "1")
    }

    @Test func stateEncodesEightChannelsFxAndMonitor() throws {
        var st = RemoteState(run: "running", runError: nil, muted: false, masterDb: -20, channelDb: 0, channelMuted: false,
                             learning: false, latencyMs: 5, input: "In", output: "Out", preset: "Mặc định", presets: [],
                             modified: false, settings: RemoteLegacy.chain(from: MixerSettings()))
        var routing = ChannelRouting.defaults(appSource: .allApps)
        routing[0].faderDb = -4
        st.channels = RemoteState.channels(mixer: MixerSettings(), routing: routing, active: [true, false],
                                           status: [nil, "Chưa có quyền"], learning: [])
        st.monitor.levelDb = -6
        st.reverb.returnDb = -3
        st.echo.timeMs = 250
        st.reverbPreset = "smallRoom"
        let obj = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(st)) as? [String: Any])
        let chans = try #require(obj["channels"] as? [[String: Any]])
        #expect(chans.count == 8)
        #expect(chans[0]["source"] as? String == "in:0" && chans[0]["kind"] as? String == "in" && chans[0]["faderDb"] as? Double == -4)
        #expect(chans[0]["active"] as? Bool == true && chans[0]["name"] as? String == "MIC")
        #expect(chans[1]["source"] as? String == "all" && chans[1]["kind"] as? String == "app" && chans[1]["status"] as? String == "Chưa có quyền")
        #expect(chans[7]["kind"] as? String == "off" && chans[7]["name"] as? String == "CH 8" && chans[7]["i"] as? Int == 7)
        for k in ["gainDb", "invert", "hpfOn", "hpfHz", "gateOn", "eq", "compOn", "compThresholdDb", "compRatio", "fbOn", "tuneOn",
                  "tuneAuto", "balance", "main", "monDb", "monPre", "subDb", "subPre", "revDb", "revPre", "echoDb", "echoPre", "faderDb", "muted", "solo"] {
            #expect(chans[3][k] != nil, "channel field \(k)")
        }
        #expect((obj["reverb"] as? [String: Any])?["returnDb"] as? Double == -3)
        #expect((obj["reverb"] as? [String: Any])?["decaySeconds"] != nil)
        #expect((obj["echo"] as? [String: Any])?["timeMs"] as? Double == 250)
        #expect(obj["reverbPreset"] as? String == "smallRoom" && obj["fx"] == nil)
        #expect((obj["monitor"] as? [String: Any])?["levelDb"] as? Double == -6)
        #expect(((obj["sub"] as? [String: Any])?["settings"] as? [String: Any])?["source"] as? String == "crossover")
        #expect(obj["settings"] != nil, "single-channel view kept for old pages")
        // Round trip.
        #expect(try JSONDecoder().decode(RemoteState.self, from: JSONEncoder().encode(st)) == st)
    }

    @Test func reverbEchoPatchesAndMonitorCommands() throws {
        let c = try decode(#"{"echo": {"timeMs": 5000, "enabled": true, "toReverbDb": 99, "bogus": 1}, "reverb": {"returnDb": 50, "decaySeconds": 30, "width": -2, "preDelayMs": 12},"#
                           + #" "monitorDb": -300, "monitorMuted": true, "monitorDevice": ""}"#)
        let echo = try EchoSettings().applying(patch: try #require(c.echoPatch))
        #expect(echo.timeMs == 1000 && echo.enabled && echo.toReverbDb == 10 && echo.returnDb == 0)
        let rev = try ReverbSettings().applying(patch: try #require(c.reverbPatch))
        #expect(rev.returnDb == 10 && rev.decaySeconds == 10 && rev.width == 0 && rev.preDelayMs == 12)
        #expect(rev.preset == nil, "edited parameters match no preset")
        #expect(c.monitorDb == -90 && c.monitorMuted == true && c.monitorDevice == "")
        // A preset loads first, the other keys of the same patch win; the return is kept.
        var base = ReverbSettings()
        base.returnDb = -6
        let hall = try base.applying(patch: ["preset": "largeHall"])
        #expect(hall.preset == .largeHall && hall.returnDb == -6)
        let hall2 = try base.applying(patch: ["preset": "largeHall", "decaySeconds": 5])
        #expect(hall2.decaySeconds == 5 && hall2.size == ReverbSettings(preset: .largeHall).size)
        #expect(throws: RemoteCommand.Invalid.self) { try ReverbSettings().applying(patch: ["preset": "stadium"]) }
        #expect(try ReverbSettings().applying(patch: ["size": "big"]) == ReverbSettings(), "a string for a number is ignored")
        #expect(throws: RemoteCommand.Invalid.self) { try EchoSettings().applying(patch: ["enabled": 3]) }
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"reverb": 1}"#) }
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"echo": [1]}"#) }
        let learn = try decode(#"{"action": "learn", "ch": 3}"#)
        #expect(learn.action == "learn" && learn.actionChannel == 3)
        #expect(throws: RemoteCommand.Invalid.self) { try decode(#"{"action": "learn", "ch": 9}"#) }
    }

    @Test func meterFrame() {
        var live = LiveMeters()
        live.channels[2].input = MeterReading(peakDb: -12.34, rmsDb: -20)
        live.channels[2].input.clipped = true
        live.channels[2].compressorReductionDb = -3.25
        live.channels[2].gateOpen = false
        live.buses.monitor = MeterReading(peakDb: -1, rmsDb: -.infinity)
        live.buses.reverbReturn = MeterReading(peakDb: -7, rmsDb: -9)
        live.buses.echoReturn = MeterReading(peakDb: -11, rmsDb: -13)
        let v = RemoteMeters.mixerValues(live)
        #expect(v.count == MixerSettings.channelCount * RemoteMeters.perChannel + 16)
        let bus = RemoteMeters.busBase - RemoteMeters.legacyCount
        #expect(v[bus + 8] == -7 && v[bus + 12] == -11 && v[bus + 14] == -1, "REV ret, ECHO ret, monitor")
        let b = RemoteMeters.channelBase(2) - RemoteMeters.legacyCount
        #expect(v[b] == -12.34 && v[b + 4] == -3.25 && v[b + 5] == 1, "clip flag only (gate closed)")
        #expect(v[RemoteMeters.channelBase(0) - RemoteMeters.legacyCount + 5] == 4, "gate open flag")
        #expect(RemoteMeters.busBase == 70)
        #expect(RemoteMeters.encode([-12.34, 0, 1, -.infinity, .nan, -0.04, 3.25]) == "[-12.3,0,1,-120,-120,0,3.3]"
                || RemoteMeters.encode([-12.34, 0, 1, -.infinity, .nan, -0.04, 3.25]) == "[-12.3,0,1,-120,-120,0,3.2]")
    }
}
