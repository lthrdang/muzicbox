import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct SessionStateTests {
    private func launch(sub: SubOutSettings = SubOutSettings()) -> LaunchState {
        LaunchState(mixer: MixerSettings(), presetName: PresetStore.defaultPresetName, routing: ChannelRouting.defaults(),
                    masterVolumeDb: -30, muteAll: true, mainOutMuted: false, sub: sub, monitorMuted: false, micEnabled: true)
    }

    private func fallback() -> SessionState {
        SessionState(launch: launch().starting(in: .advanced), bufferSize: 128)
    }

    private func used() -> SessionState {
        var s = SessionState(launch: launch(), bufferSize: 256)
        s.mixer.channels[1].eq.low.gainDb = 5
        s.mixer.reverb.enabled = false
        s.presetName = "Karaoke"
        s.routing[0].faderDb = -7
        s.routing[1] = ChannelRouting(source: .app(.app(bundleID: "com.example.player", name: "Player")), faderDb: -3)
        s.routing[2].muted = true
        s.masterVolumeDb = -12.5
        s.mainOutMuted = true
        s.sub.levelDb = -8
        s.monitorMuted = true
        return s
    }

    private func edited(_ s: SessionState, _ change: (inout [String: Any]) -> Void) throws -> Data {
        var obj = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        change(&obj)
        return try JSONSerialization.data(withJSONObject: obj)
    }

    @Test func savedSessionLoadsUnchanged() throws {
        let suite = "SessionStateTests.\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        #expect(SessionState.load(fallback: fallback(), d) == nil)
        #expect(used().save(d))
        #expect(SessionState.load(fallback: fallback(), d) == used())
    }

    @Test func missingAndUnknownKeysKeepTheRest() throws {
        let data = try edited(used()) {
            $0["masterVolumeDb"] = nil
            $0["fromTheFuture"] = 1
            var mixer = $0["mixer"] as! [String: Any]
            mixer["limiter"] = nil
            $0["mixer"] = mixer
        }
        var expected = used()
        expected.masterVolumeDb = fallback().masterVolumeDb
        #expect(SessionState.decodeLenient(data, fallback: fallback()) == expected)
    }

    @Test func badValuesFallBackToTheSafeStart() throws {
        let data = try edited(used()) {
            $0["routing"] = "garbage"
            $0["masterVolumeDb"] = 500
            $0["bufferSize"] = 100_000
        }
        let s = try #require(SessionState.decodeLenient(data, fallback: fallback()))
        #expect(s.routing == fallback().routing && s.routing.allSatisfy { $0.muted })
        #expect(s.masterVolumeDb == 10)
        #expect(s.bufferSize == 128)
        #expect(s.mixer == used().mixer)
        #expect(SessionState.decodeLenient(Data("nope".utf8), fallback: fallback()) == nil)
    }

    @Test func advancedResumesEverythingBehindMuteAll() {
        let s = launch().resuming(used(), in: .advanced)
        #expect(s.muteAll && !s.startsEngine)
        #expect(SessionState(launch: s, bufferSize: 256) == used())
    }

    @Test func simpleResumesPlayingWithTheMicClosed() {
        let s = launch().resuming(used(), in: .simple)
        #expect(!s.muteAll && s.startsEngine && !s.micEnabled)
        #expect(s.routing[0].muted && s.routing[0].faderDb == -7)
        #expect(s.routing[1] == used().routing[1])
        #expect(s.mixer == used().mixer && s.masterVolumeDb == -12.5 && s.mainOutMuted)
        #expect(s.sub == used().sub)
    }

    @Test func subRaisedInSimpleModeIsResumedAndTheAuxSetupSurvives() throws {
        var original = SubOutSettings()
        original.source = .aux
        original.levelDb = -6
        var session = used()
        session.sub = original.simpleFeed
        session.sub.levelDb = -20

        let simple = launch(sub: original).resuming(session, in: .simple)
        #expect(simple.sub.levelDb == -20)
        let raised = try #require(SimpleSubOverride(original: original, live: simple.sub))
        #expect(raised.settingsForAdvanced(live: simple.sub, auxSilent: true) == nil)
        #expect(raised.settingsToSave(live: simple.sub).source == .aux)

        var untouched = original.simpleFeed
        untouched.muted = true
        let idle = try #require(SimpleSubOverride(original: original, live: untouched))
        #expect(idle.settingsToSave(live: untouched) == original)

        #expect(launch(sub: original).resuming(session, in: .advanced).sub == original)
    }

    @Test func auxSubStaysOnlyWhileItsBusIsHeardInSimpleMode() {
        var session = used()
        session.sub.source = .aux
        #expect(launch().resuming(session, in: .simple).sub == session.sub.simpleFeed)
        session.mixer.channels[1].sends.subDb = -10
        #expect(launch().resuming(session, in: .simple).sub == session.sub)
    }
}
