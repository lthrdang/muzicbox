import Foundation

/// The live mixer state, saved while the app runs and resumed at the next launch.
public struct SessionState: Encodable, Equatable, Sendable {
    public static let defaultsKey = "session.state"
    static let masterRange: ClosedRange<Float> = -90...10

    public var mixer: MixerSettings
    public var presetName: String
    public var routing: [ChannelRouting]
    public var masterVolumeDb: Float
    public var mainOutMuted: Bool
    public var sub: SubOutSettings
    public var monitorMuted: Bool
    public var micEnabled: Bool
    public var bufferSize: UInt32

    public init(launch: LaunchState, bufferSize: UInt32) {
        mixer = launch.mixer
        presetName = launch.presetName
        routing = launch.routing
        masterVolumeDb = launch.masterVolumeDb
        mainOutMuted = launch.mainOutMuted
        sub = launch.sub
        monitorMuted = launch.monitorMuted
        micEnabled = launch.micEnabled
        self.bufferSize = bufferSize
    }

    /// Reads a session written by any version of the app: a missing or unreadable part comes from `fallback`.
    public static func decodeLenient(_ data: Data, fallback: SessionState) -> SessionState? {
        guard let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func json(_ key: CodingKeys) -> Data? {
            guard let part = stored[key.rawValue], JSONSerialization.isValidJSONObject(part) else { return nil }
            return try? JSONSerialization.data(withJSONObject: part)
        }
        func value<T>(_ key: CodingKeys, _ type: T.Type) -> T? { stored[key.rawValue] as? T }

        var s = fallback
        if let d = json(.mixer), let m = try? MixerSettings.decodeLenient(from: d) { s.mixer = m }
        if let name = value(.presetName, String.self) { s.presetName = name }
        if let d = json(.routing), let r = try? JSONDecoder().decode([ChannelRouting].self, from: d) {
            s.routing = ChannelRouting.normalized(r)
        }
        if let db = value(.masterVolumeDb, Double.self), db.isFinite {
            s.masterVolumeDb = min(masterRange.upperBound, max(masterRange.lowerBound, Float(db)))
        }
        if let muted = value(.mainOutMuted, Bool.self) { s.mainOutMuted = muted }
        if let d = json(.sub), let sub = SubOutSettings.decodeLenient(d) { s.sub = sub }
        if let muted = value(.monitorMuted, Bool.self) { s.monitorMuted = muted }
        if let on = value(.micEnabled, Bool.self) { s.micEnabled = on }
        if let size = value(.bufferSize, Int.self), let frames = UInt32(exactly: size),
           AudioEngineManager.bufferSizes.contains(frames) {
            s.bufferSize = frames
        }
        return s
    }

    enum CodingKeys: String, CodingKey {
        case mixer, presetName, routing, masterVolumeDb, mainOutMuted, sub, monitorMuted, micEnabled, bufferSize
    }

    public static func load(fallback: SessionState, _ defaults: UserDefaults = .standard) -> SessionState? {
        defaults.data(forKey: defaultsKey).flatMap { decodeLenient($0, fallback: fallback) }
    }

    @discardableResult
    public func save(_ defaults: UserDefaults = .standard) -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        defaults.set(data, forKey: Self.defaultsKey)
        return true
    }
}

extension LaunchState {
    /// Everything as it was left, except what could howl: Advanced opens with MUTE ALL on and the engine
    /// stopped; Simple plays by itself but with the mic off and its channels muted.
    /// `self.sub` is the setup stored for Advanced, which can differ from the live one Simple mode used.
    public func resuming(_ session: SessionState, in mode: UIMode) -> LaunchState {
        var s = self
        s.mixer = session.mixer
        s.presetName = session.presetName
        s.routing = session.routing
        s.masterVolumeDb = session.masterVolumeDb
        s.mainOutMuted = session.mainOutMuted
        s.sub = session.sub
        s.monitorMuted = session.monitorMuted
        s.micEnabled = session.micEnabled
        switch mode {
        case .advanced:
            s.muteAll = true
            s.startsEngine = false
            if sub.source == .aux, session.sub.source == .crossover {
                s.sub = sub
                s.sub.muted = session.sub.muted
            }
        case .simple:
            s.muteAll = false
            s.startsEngine = true
            s.micEnabled = false
            for i in s.routing.indices where s.routing[i].source.usesInterface { s.routing[i].muted = true }
            if session.sub.source == .aux, session.mixer.subSendsSilent(routing: session.routing) {
                s.sub = session.sub.simpleFeed
            }
        }
        return s
    }
}
