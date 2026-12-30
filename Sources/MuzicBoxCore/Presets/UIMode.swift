import Foundation

public enum UIMode: String, Codable, CaseIterable, Sendable {
    case simple, advanced

    public static let defaultsKey = "ui.mode"

    public static func load(_ defaults: UserDefaults = .standard) -> UIMode {
        defaults.string(forKey: defaultsKey).flatMap(UIMode.init(rawValue:)) ?? .simple
    }

    public func save(_ defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// The mixer state the app applies once at launch, before the engine runs.
public struct LaunchState: Equatable, Sendable {
    public var mixer: MixerSettings
    public var presetName: String
    public var routing: [ChannelRouting]
    public var masterVolumeDb: Float
    public var muteAll: Bool
    public var mainOutMuted: Bool
    public var sub: SubOutSettings
    public var monitorMuted: Bool
    public var micEnabled: Bool
    public var startsEngine: Bool

    public init(mixer: MixerSettings, presetName: String, routing: [ChannelRouting], masterVolumeDb: Float, muteAll: Bool,
                mainOutMuted: Bool, sub: SubOutSettings, monitorMuted: Bool, micEnabled: Bool, startsEngine: Bool = false) {
        self.mixer = mixer
        self.presetName = presetName
        self.routing = routing
        self.masterVolumeDb = masterVolumeDb
        self.muteAll = muteAll
        self.mainOutMuted = mainOutMuted
        self.sub = sub
        self.monitorMuted = monitorMuted
        self.micEnabled = micEnabled
        self.startsEngine = startsEngine
    }

    /// Advanced: every channel and output muted, the rest as loaded. Simple: the "Phổ thông" scene with
    /// the remembered genre EQs, the app channel at unity, the mic channel muted with MIC off, and the
    /// engine starting by itself.
    public func starting(in mode: UIMode, genres: [GenreEQ?] = []) -> LaunchState {
        var s = self
        switch mode {
        case .advanced:
            s.routing = routing.map { var r = $0; r.muted = true; return r }
            s.mainOutMuted = true
            s.sub.muted = true
            s.monitorMuted = true
        case .simple:
            s.mixer = PresetStore.simpleScene
            for (i, genre) in genres.prefix(MixerSettings.channelCount).enumerated() {
                if let genre { s.mixer.channels[i].eq = genre.eq }
            }
            s.presetName = PresetStore.simplePresetName
            s.routing = Self.simpleRouting
            s.masterVolumeDb = 0
            s.muteAll = false
            s.mainOutMuted = false
            s.sub = s.sub.simpleFeed
            s.sub.muted = false
            s.monitorMuted = true
            s.micEnabled = false
            s.startsEngine = true
        }
        return s
    }

    public static var simpleRouting: [ChannelRouting] {
        var r = (0..<MixerSettings.channelCount).map { _ in ChannelRouting(source: .off, faderDb: 0, muted: true) }
        r[0] = ChannelRouting(source: .interface(firstChannel: 0, stereo: false), faderDb: 0, muted: true)
        r[1] = ChannelRouting(source: .app(.allApps), faderDb: 0, muted: false)
        return r
    }
}

extension SubOutSettings {
    /// Simple mode hides the SUB sends, so the sub follows MAIN there; −∞ and full-range mains keep it inaudible until raised.
    public var simpleFeed: SubOutSettings {
        var s = self
        s.source = .crossover
        s.levelDb = -90
        s.mainHighPass = false
        return s
    }
}

/// The aux-fed sub setup that simple mode replaced, so that it is neither overwritten on disk nor lost on the way back.
public struct SimpleSubOverride: Equatable, Sendable {
    public let original: SubOutSettings
    public let applied: SubOutSettings

    public init?(original: SubOutSettings, applied: SubOutSettings) {
        guard original.source == .aux, applied.source == .crossover else { return nil }
        self.original = original
        self.applied = applied
    }

    /// At launch: `live` counts as untouched only if it is the plain simple feed of `original`.
    public init?(original: SubOutSettings, live: SubOutSettings) {
        guard live.source == .crossover else { return nil }
        var untouched = original.simpleFeed
        untouched.muted = live.muted
        self.init(original: original, applied: untouched)
    }

    public func settingsToSave(live: SubOutSettings) -> SubOutSettings {
        if live == applied { return original }
        var s = live
        s.source = original.source
        return s
    }

    /// Back in Advanced: the original setup if nobody touched the sub and the SUB bus is silent, so nothing audible changes.
    public func settingsForAdvanced(live: SubOutSettings, auxSilent: Bool) -> SubOutSettings? {
        guard live == applied, auxSilent else { return nil }
        var s = original
        s.muted = live.muted
        return s
    }
}

extension MixerSettings {
    public func subSendsSilent(routing: [ChannelRouting]) -> Bool {
        !zip(channels, routing).contains { !$1.source.isOff && $0.sends.subDb > -90 }
    }

    /// A processor, or a reverb / echo send that is heard, is on for a channel that has a source:
    /// simple mode hides these controls, so it points the user to Advanced.
    public func advancedEffectsActive(routing: [ChannelRouting]) -> Bool {
        let reverbHeard = !reverb.returnsSilence
        let echoHeard = !echo.returnsSilence || (echo.feedsReverb && reverbHeard)
        return channels.indices.contains { i in
            guard i < routing.count, !routing[i].source.isOff else { return false }
            let ch = channels[i]
            return !ch.sends.main || ch.highPass.enabled || ch.gate.enabled || ch.preampComp.enabled || ch.feedback.enabled
                || ch.autotune.enabled || ch.compressor.enabled
                || (ch.sends.revDb > -90 && reverbHeard) || (ch.sends.echoDb > -90 && echoHeard)
        }
    }
}
