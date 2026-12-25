import Foundation
import Testing
@testable import MuzicBox
import MuzicBoxCore

@Suite struct SimpleModeTests {
    private func loaded() -> LaunchState {
        var mixer = builtIn("Karaoke") ?? MixerSettings()
        mixer.channels[2].sends.monDb = -6
        var routing = ChannelRouting.defaults(appSource: .app(bundleID: "com.example.player", name: "Player"))
        routing[0].faderDb = -4
        routing[3].source = .interface(firstChannel: 2, stereo: true)
        var sub = SubOutSettings()
        sub.levelDb = 3
        return LaunchState(mixer: mixer, presetName: "Karaoke", routing: routing, masterVolumeDb: -30, muteAll: true,
                           mainOutMuted: false, sub: sub, monitorMuted: false, micEnabled: true)
    }

    private func defaults() -> UserDefaults {
        let name = "SimpleModeTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func simpleStartPlaysTheAppChannelAtUnity() {
        let s = loaded().starting(in: .simple)
        #expect(s.startsEngine)
        #expect(s.presetName == PresetStore.simplePresetName)
        #expect(s.masterVolumeDb == 0)
        #expect(!s.muteAll)
        #expect(!s.mainOutMuted)
        #expect(s.sub.levelDb == -90 && !s.sub.muted)
        #expect(!s.sub.mainHighPass, "mains stay full range while the sub is at −∞")
        #expect(s.sub.crossoverHz == loaded().sub.crossoverHz, "the rest of the sub tuning is kept")
        #expect(s.monitorMuted)
        #expect(!s.micEnabled)
        #expect(s.routing.count == MixerSettings.channelCount)
        #expect(s.routing[0] == ChannelRouting(source: .interface(firstChannel: 0, stereo: false), faderDb: 0, muted: true))
        #expect(s.routing[1] == ChannelRouting(source: .app(.allApps), faderDb: 0, muted: false))
        for r in s.routing.dropFirst(2) { #expect(r.source.isOff && r.muted && !r.solo) }
    }

    @Test func simpleSceneHasEveryEffectOff() {
        let m = loaded().starting(in: .simple).mixer
        #expect(m == PresetStore.simpleScene)
        #expect(builtIn(PresetStore.simplePresetName) == m)
        for ch in m.channels {
            #expect(!ch.highPass.enabled && !ch.gate.enabled && !ch.preampComp.enabled && !ch.feedback.enabled)
            #expect(ch.notches.isEmpty && !ch.autotune.enabled && !ch.compressor.enabled)
            #expect(ch.eq.enabled && ch.eq.isFlat && ch.eq == PEQ())
            #expect(ch.sends.monDb == -90 && ch.sends.subDb == -90 && ch.sends.revDb == -90 && ch.sends.echoDb == -90 && ch.sends.main)
            #expect(ch.inputGainDb == 0 && ch.balance == 0 && !ch.invert)
        }
        #expect(m.reverb.returnMuted && m.reverb.returnsSilence && m.echo.returnMuted && m.echo.returnsSilence)
        #expect(!m.advancedEffectsActive(routing: LaunchState.simpleRouting))
    }

    @Test func simpleStartAppliesTheRememberedGenres() {
        let rock = GenreEQ.preset(id: "rock")!
        let s = loaded().starting(in: .simple, genres: [nil, rock])
        #expect(s.mixer.channels[1].eq == rock.eq)
        #expect(s.mixer.channels[0].eq == PEQ())
        #expect(GenreEQ.matching(s.mixer.channels[1].eq) == rock)
    }

    @Test func advancedStartIsTheSafeStart() {
        let before = loaded()
        let s = before.starting(in: .advanced)
        #expect(!s.startsEngine)
        #expect(s.mixer == before.mixer && s.presetName == before.presetName)
        #expect(s.routing.allSatisfy { $0.muted })
        #expect(s.routing.map(\.source) == before.routing.map(\.source))
        #expect(s.routing.map(\.faderDb) == before.routing.map(\.faderDb))
        #expect(s.masterVolumeDb == before.masterVolumeDb && s.muteAll == before.muteAll)
        #expect(s.mainOutMuted && s.sub.muted && s.monitorMuted)
        #expect(s.sub.levelDb == before.sub.levelDb)
        #expect(s.micEnabled == before.micEnabled)
    }

    @Test func simpleStartFeedsTheSubFromMain() {
        var before = loaded()
        before.sub.source = .aux
        #expect(before.starting(in: .simple).sub.source == .crossover)
        #expect(before.starting(in: .advanced).sub.source == .aux)
    }

    @Test func simpleModeKeepsTheAuxSubSetup() throws {
        var original = SubOutSettings()
        original.source = .aux
        original.levelDb = -6
        original.crossoverHz = 110
        let applied = original.simpleFeed
        let o = try #require(SimpleSubOverride(original: original, applied: applied))
        #expect(applied.crossoverHz == 110)
        #expect(o.settingsToSave(live: applied) == original)
        #expect(o.settingsForAdvanced(live: applied, auxSilent: true) == original)
        #expect(o.settingsForAdvanced(live: applied, auxSilent: false) == nil)

        var raised = applied
        raised.levelDb = -12
        #expect(o.settingsToSave(live: raised).source == .aux && o.settingsToSave(live: raised).levelDb == -12)
        #expect(o.settingsForAdvanced(live: raised, auxSilent: true) == nil, "a sub in use keeps playing")
        #expect(SimpleSubOverride(original: SubOutSettings(), applied: SubOutSettings().simpleFeed) == nil)
    }

    @Test func subSendsSilentIgnoresChannelsWithoutASource() {
        var m = PresetStore.simpleScene
        #expect(m.subSendsSilent(routing: LaunchState.simpleRouting))
        m.channels[5].sends.subDb = 0
        #expect(m.subSendsSilent(routing: LaunchState.simpleRouting))
        m.channels[1].sends.subDb = -10
        #expect(!m.subSendsSilent(routing: LaunchState.simpleRouting))
    }

    @Test func genreTableStaysWithinSixDecibels() {
        #expect(GenreEQ.all.count == 10)
        #expect(Set(GenreEQ.all.map(\.id)).count == GenreEQ.all.count)
        #expect(Set(GenreEQ.all.map(\.name)).count == GenreEQ.all.count)
        #expect(GenreEQ.all.first == GenreEQ.flat && GenreEQ.flat.eq == PEQ())
        for g in GenreEQ.all {
            #expect(g.gains.count == 4, "\(g.id)")
            #expect(g.gains.allSatisfy { abs($0) <= GenreEQ.maxGainDb }, "\(g.id)")
            #expect(g.eq == g.eq.clamped(), "\(g.id)")
            #expect(GenreEQ.matching(g.eq) == g, "\(g.id)")
        }
        let pop = GenreEQ.preset(id: "pop")!
        #expect(pop.gains == [2, -1, 1, 3] && pop.eq.high.gainDb == 3 && pop.eq.high.frequency == 10_000)
    }

    @Test func genreChoicesPersistPerChannel() {
        let d = defaults()
        #expect(GenreEQ.loadChoices(d) == [GenreEQ?](repeating: nil, count: MixerSettings.channelCount))
        GenreEQ.saveChoice(GenreEQ.preset(id: "edm"), channel: 1, d)
        GenreEQ.saveChoice(GenreEQ.preset(id: "karaoke"), channel: 0, d)
        GenreEQ.saveChoice(.flat, channel: 99, d)
        let choices = GenreEQ.loadChoices(d)
        #expect(choices[0]?.id == "karaoke" && choices[1]?.id == "edm" && choices[2] == nil)
        d.set(["bogus"], forKey: GenreEQ.defaultsKey)
        #expect(GenreEQ.loadChoices(d)[0] == nil)
    }

    @Test func modeDefaultsToSimpleAndPersists() {
        let d = defaults()
        #expect(UIMode.load(d) == .simple)
        UIMode.advanced.save(d)
        #expect(UIMode.load(d) == .advanced)
        #expect(d.string(forKey: "ui.mode") == "advanced")
        d.set("garbage", forKey: UIMode.defaultsKey)
        #expect(UIMode.load(d) == .simple)
    }

    @Test func switchingModesTouchesOnlyTheModeKey() {
        let name = "SimpleModeTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        d.set(["pop"], forKey: GenreEQ.defaultsKey)
        func ownKeys() -> [String] {
            (d.persistentDomain(forName: name) ?? [:]).keys.filter { $0 != UIMode.defaultsKey }.sorted()
        }
        let before = ownKeys()
        UIMode.simple.save(d)
        UIMode.advanced.save(d)
        let after = ownKeys()
        #expect(before == after)
        #expect(d.stringArray(forKey: GenreEQ.defaultsKey) == ["pop"])
    }

    @Test func hiddenEffectsAreDetectedOnlyOnChannelsWithASource() {
        var m = PresetStore.simpleScene
        let routing = LaunchState.simpleRouting
        m.channels[4].compressor.enabled = true
        #expect(!m.advancedEffectsActive(routing: routing), "CH 5 has no source")
        m.channels[1].gate.enabled = true
        #expect(m.advancedEffectsActive(routing: routing))
        m = PresetStore.simpleScene
        m.channels[1].sends.revDb = -10
        #expect(!m.advancedEffectsActive(routing: routing), "reverb return muted")
        m.reverb.returnMuted = false
        m.reverb.enabled = true
        #expect(m.advancedEffectsActive(routing: routing))
        m = PresetStore.simpleScene
        m.channels[1].sends.echoDb = -10
        m.echo.enabled = true
        #expect(!m.advancedEffectsActive(routing: routing), "echo return muted")
        m.echo.toReverb = true
        m.reverb.enabled = true
        m.reverb.returnMuted = false
        #expect(m.advancedEffectsActive(routing: routing), "echo heard through the reverb")
        m = PresetStore.simpleScene
        m.channels[1].sends.main = false
        #expect(m.advancedEffectsActive(routing: routing), "CH 2 off MAIN is silent in simple mode")
        m = PresetStore.simpleScene
        m.channels[1].eq = GenreEQ.preset(id: "rock")!.eq
        #expect(!m.advancedEffectsActive(routing: routing), "the genre EQ is visible in simple mode")
    }
}

private func builtIn(_ name: String) -> MixerSettings? {
    PresetStore.builtIns.first { $0.name == name }?.mixer
}
