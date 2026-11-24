import Foundation

// Wire format of the browser remote control.
//
//   GET  /                 → the web page (no PIN needed to load it)
//   GET  /api/auth?pin=…   → 204 if the PIN is right, 401 if not
//   GET  /api/events?pin=… → Server-Sent Events: `s` = full RemoteState (on change), `m` = meters (~15 Hz)
//   POST /api/cmd          → header `X-PIN`, JSON body with any of:
//        {"settings": {…partial ChainSettings…}, "masterDb": −60…0, "muted": bool,
//         "channelDb": −90…10, "channelMuted": bool, "preset": "name",
//         "action": "panic" | "start" | "stop" | "learn" | "stopLearn" | "resetNotches" | "recStart" | "recStop",
//         "appSource": "off" | "all" | "bundle:<id>", "appDb": −90…10, "appMuted": bool,
//         "sub": {…partial SubOutSettings…}, "subDevice": "<device UID>" | "",
//         "mainEQ": {…partial PEQ…}, "mainOutMuted": bool,
//         "micEnabled": bool,     ← MIC ON/OFF (OFF = the mic device is not opened; restarts the audio)
//         "channels": {"<0…7>": {…RemoteChannelPatch…}},
//         "reverb": {…partial ReverbSettings, "preset": "<ReverbPreset>"…}, "echo": {…partial EchoSettings…},
//         "monitorDb": −90…10, "monitorMuted": bool, "monitorDevice": "<device UID>" | "",
//         "ch": 0…7 (channel of learn/stopLearn/resetNotches, default 0)}
//      or one channel parameter: {"cmd": "channel", "ch": 3, "param": "faderDb", "value": −6}
//      The 8-channel part is documented in RemoteMixer.swift. The single-channel keys (settings,
//      channelDb/channelMuted = CH 1, appSource/appDb/appMuted = CH 2) keep working.

/// Full state pushed to remotes whenever it changes.
public struct RemoteState: Codable, Equatable, Sendable {
    public var run: String              // stopped | starting | running | failed
    public var runError: String?
    public var muted: Bool
    public var masterDb: Float
    public var channelDb: Float
    public var channelMuted: Bool
    public var learning: Bool
    public var latencyMs: Double?
    public var input: String
    public var output: String
    public var preset: String
    public var presets: [String]
    public var modified: Bool
    public var settings: ChainSettings
    /// CH 2 (app audio).
    public var app = App()
    public struct App: Codable, Equatable, Sendable {
        public var source = "off"
        public var label = "Tắt"
        public var faderDb: Float = 0
        public var muted = false
        public var active = false
        public var status: String?
        /// [key, label, "1" if playing]
        public var choices: [[String]] = []
        public init() {}
    }
    /// MAIN bus EQ and MAIN OUT mute (L/R only).
    public var mainEQ = PEQ()
    public var mainOutMuted = false
    /// MIC ON/OFF and why OFF may not be fully honoured (nil = fine).
    public var micEnabled = true
    public var micStatus: String?
    /// Sub out.
    public var sub = Sub()
    public struct Sub: Codable, Equatable, Sendable {
        public var settings = SubOutSettings()
        public var device = ""
        public var deviceName = ""
        /// [uid, name] — output devices other than the main output ("" = none).
        public var choices: [[String]] = []
        public var active = false
        public var status: String?
        public init() {}
    }
    /// The 8 channel strips, the reverb and echo buses, the monitor master and the sources a channel can take.
    public var channels: [Channel] = []
    public var reverb = ReverbSettings()
    /// `ReverbPreset` raw value the reverb parameters match, "" = edited.
    public var reverbPreset = ""
    public var echo = EchoSettings()
    public var monitor = Monitor()
    /// [key, label, "1" if playing] — `ChannelSource.remoteKey` values.
    public var sources: [[String]] = []
    /// Detected key of the music (drives the autotune of channels with `tuneAuto`).
    public var key = Key()
    public struct Key: Codable, Equatable, Sendable {
        /// `KeySnapshot.Status` raw value: "off" | "noSource" | "listening" | "locked".
        public var status = KeySnapshot.Status.off.rawValue
        /// Current best estimate (0 = C … 11 = B), nil while there is not enough music.
        public var key: Int?
        public var minor = false
        public var confidence: Float = 0
        /// The lock the autotune follows, nil while listening.
        public var lockedKey: Int?
        public var lockedMinor = false
        /// Note names (`TuneScale.noteNames`) of `key` / `lockedKey`, "" when nil.
        public var name = ""
        public var lockedName = ""
        public init() {}
        public init(_ s: KeySnapshot) {
            status = s.status.rawValue
            key = s.key
            minor = s.minor
            confidence = (s.confidence * 100).rounded() / 100
            lockedKey = s.lockedKey
            lockedMinor = s.lockedMinor
            name = s.key.map { KeySnapshot.noteName($0) } ?? ""
            lockedName = s.lockedKey.map { KeySnapshot.noteName($0) } ?? ""
        }
    }
    /// Recording status; nil from an older MuzicBox. The remote only starts and stops a take.
    public var rec: Rec?
    public struct Rec: Codable, Equatable, Sendable {
        public var recording = false
        public var busy = false
        public var canStart = false
        /// Whole seconds of the running take.
        public var elapsed = 0
        public var sources: [String] = []
        public var format = ""
        public var error: String?
        public init() {}
    }
    /// Feedback suppressor / autotune: at most this many channels each.
    public var fbMax = MixerSettings.maxFeedbackChannels
    public var tuneMax = MixerSettings.maxTuneChannels
    /// Static lists for the page's pickers: [id, label].
    public var reverbPresets: [[String]] = ReverbPreset.allCases.map { [$0.rawValue, $0.label] }
    public var scales: [[String]] = TuneScale.allCases.map { [$0.rawValue, $0.label] }
    /// Increases with every change; pages ignore a state older than one they already have
    /// (a command reply can arrive after a newer pushed state).
    public var rev = 0
    /// Random per app launch, so a page notices the revision counter restarting.
    public var boot = ""

    public init(run: String, runError: String?, muted: Bool, masterDb: Float, channelDb: Float, channelMuted: Bool,
                learning: Bool, latencyMs: Double?, input: String, output: String, preset: String,
                presets: [String], modified: Bool, settings: ChainSettings) {
        self.run = run
        self.runError = runError
        self.muted = muted
        self.masterDb = masterDb
        self.channelDb = channelDb
        self.channelMuted = channelMuted
        self.learning = learning
        self.latencyMs = latencyMs
        self.input = input
        self.output = output
        self.preset = preset
        self.presets = presets
        self.modified = modified
        self.settings = settings
    }
}

/// A decoded POST /api/cmd body.
public struct RemoteCommand: Equatable {
    public var settingsPatch: [String: Any]?
    public var masterDb: Float?
    public var muted: Bool?
    public var channelDb: Float?
    public var channelMuted: Bool?
    public var preset: String?
    public var action: String?
    public var appSource: String?
    public var appDb: Float?
    public var appMuted: Bool?
    public var subPatch: [String: Any]?
    public var mainEQPatch: [String: Any]?
    public var mainOutMuted: Bool?
    public var subDevice: String?
    public var micEnabled: Bool?
    /// Channel-indexed changes (0…7).
    public var channels: [Int: RemoteChannelPatch] = [:]
    public var reverbPatch: [String: Any]?
    public var echoPatch: [String: Any]?
    public var monitorDb: Float?
    public var monitorMuted: Bool?
    public var monitorDevice: String?
    /// Channel of `learn` / `stopLearn` / `resetNotches` (nil = CH 1).
    public var actionChannel: Int?

    public static let actions: Set<String> = ["panic", "start", "stop", "learn", "stopLearn", "resetNotches", "recStart", "recStop"]
    public static let masterRange: ClosedRange<Float> = -60...0
    /// Same as AudioEngineManager.faderRange (that one is main-actor isolated).
    public static let channelRange: ClosedRange<Float> = -90...10

    public static func == (a: RemoteCommand, b: RemoteCommand) -> Bool {
        a.masterDb == b.masterDb && a.muted == b.muted && a.channelDb == b.channelDb
            && a.channelMuted == b.channelMuted && a.preset == b.preset && a.action == b.action
            && a.appSource == b.appSource && a.appDb == b.appDb && a.appMuted == b.appMuted && a.subDevice == b.subDevice
            && (a.subPatch.map { NSDictionary(dictionary: $0) } == b.subPatch.map { NSDictionary(dictionary: $0) })
            && (a.mainEQPatch.map { NSDictionary(dictionary: $0) } == b.mainEQPatch.map { NSDictionary(dictionary: $0) })
            && a.mainOutMuted == b.mainOutMuted && a.micEnabled == b.micEnabled
            && a.channels == b.channels && a.monitorDb == b.monitorDb && a.monitorMuted == b.monitorMuted
            && a.monitorDevice == b.monitorDevice && a.actionChannel == b.actionChannel
            && (a.reverbPatch.map { NSDictionary(dictionary: $0) } == b.reverbPatch.map { NSDictionary(dictionary: $0) })
            && (a.echoPatch.map { NSDictionary(dictionary: $0) } == b.echoPatch.map { NSDictionary(dictionary: $0) })
            && (a.settingsPatch.map { NSDictionary(dictionary: $0) } == b.settingsPatch.map { NSDictionary(dictionary: $0) })
    }

    public struct Invalid: Error, CustomStringConvertible {
        public let description: String
        public init(description: String) { self.description = description }
    }

    public static func decode(_ data: Data) throws -> RemoteCommand {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Invalid(description: "body must be a JSON object")
        }
        var c = RemoteCommand()
        if let v = obj["settings"] {
            guard let d = v as? [String: Any] else { throw Invalid(description: "settings must be an object") }
            c.settingsPatch = d
        }
        func float(_ k: String) throws -> Float? {
            guard let v = obj[k] else { return nil }
            guard let n = v as? NSNumber, !(v is Bool), n.doubleValue.isFinite else { throw Invalid(description: "\(k) must be a number") }
            return n.floatValue
        }
        func bool(_ k: String) throws -> Bool? {
            guard let v = obj[k] else { return nil }
            guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw Invalid(description: "\(k) must be true/false") }
            return n.boolValue
        }
        c.masterDb = try float("masterDb").map { min(masterRange.upperBound, max(masterRange.lowerBound, $0)) }
        c.channelDb = try float("channelDb").map { min(channelRange.upperBound, max(channelRange.lowerBound, $0)) }
        c.appDb = try float("appDb").map { min(channelRange.upperBound, max(channelRange.lowerBound, $0)) }
        c.appMuted = try bool("appMuted")
        if let v = obj["appSource"] {
            guard let s = v as? String, s == "off" || s == "all" || s.hasPrefix("bundle:") else { throw Invalid(description: "bad appSource") }
            c.appSource = s
        }
        if let v = obj["sub"] {
            guard let d = v as? [String: Any] else { throw Invalid(description: "sub must be an object") }
            c.subPatch = d
        }
        if let v = obj["mainEQ"] {
            guard let d = v as? [String: Any] else { throw Invalid(description: "mainEQ must be an object") }
            c.mainEQPatch = d
        }
        c.mainOutMuted = try bool("mainOutMuted")
        c.micEnabled = try bool("micEnabled")
        if let v = obj["subDevice"] {
            guard let s = v as? String else { throw Invalid(description: "subDevice must be a string") }
            c.subDevice = s
        }
        c.muted = try bool("muted")
        c.channelMuted = try bool("channelMuted")
        if let v = obj["preset"] {
            guard let s = v as? String else { throw Invalid(description: "preset must be a string") }
            c.preset = s
        }
        if let v = obj["action"] {
            guard let s = v as? String, actions.contains(s) else { throw Invalid(description: "unknown action") }
            c.action = s
        }
        func channelIndex(_ v: Any?) throws -> Int {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue == n.doubleValue.rounded(),
                  (0..<MixerSettings.channelCount).contains(n.intValue) else { throw Invalid(description: "ch must be 0…\(MixerSettings.channelCount - 1)") }
            return n.intValue
        }
        // {"cmd": "channel", "ch": 3, "param": "faderDb", "value": -6}
        if let v = obj["cmd"] {
            guard v as? String == "channel" else { throw Invalid(description: "unknown cmd") }
            let i = try channelIndex(obj["ch"])
            guard let param = obj["param"] as? String, let value = obj["value"] else { throw Invalid(description: "param and value required") }
            var p = c.channels[i] ?? RemoteChannelPatch()
            try p.set(param, value)
            c.channels[i] = p
        } else if obj["ch"] != nil {
            c.actionChannel = try channelIndex(obj["ch"])
        }
        if let v = obj["channels"] {
            guard let d = v as? [String: Any] else { throw Invalid(description: "channels must be an object") }
            for (k, body) in d {
                guard let i = Int(k), (0..<MixerSettings.channelCount).contains(i) else { throw Invalid(description: "bad channel \(k)") }
                guard let b = body as? [String: Any] else { throw Invalid(description: "channels.\(k) must be an object") }
                var p = c.channels[i] ?? RemoteChannelPatch()
                p.merge(try RemoteChannelPatch.decode(b))
                c.channels[i] = p
            }
        }
        if let v = obj["reverb"] {
            guard let d = v as? [String: Any] else { throw Invalid(description: "reverb must be an object") }
            c.reverbPatch = d
        }
        if let v = obj["echo"] {
            guard let d = v as? [String: Any] else { throw Invalid(description: "echo must be an object") }
            c.echoPatch = d
        }
        c.monitorDb = try float("monitorDb").map { min(channelRange.upperBound, max(channelRange.lowerBound, $0)) }
        c.monitorMuted = try bool("monitorMuted")
        if let v = obj["monitorDevice"] {
            guard let s = v as? String else { throw Invalid(description: "monitorDevice must be a string") }
            c.monitorDevice = s
        }
        return c
    }

    /// The channel changes including the single-channel keys: channelDb/channelMuted → CH 1,
    /// appDb/appMuted/appSource → CH 2. Explicit `channels` entries win over the old keys.
    public var allChannelPatches: [Int: RemoteChannelPatch] {
        var out = channels
        func legacy(_ i: Int, _ f: (inout RemoteChannelPatch) -> Void) {
            var p = RemoteChannelPatch()
            f(&p)
            guard !p.isEmpty else { return }
            if let explicit = out[i] { p.merge(explicit) }
            out[i] = p
        }
        legacy(0) { p in
            if let v = channelDb { p.floats["faderDb"] = v }
            if let v = channelMuted { p.bools["muted"] = v }
        }
        legacy(1) { p in
            if let v = appDb { p.floats["faderDb"] = v }
            if let v = appMuted { p.bools["muted"] = v }
            if let v = appSource { p.source = v }
        }
        return out
    }
}

extension ChainSettings {
    /// Applies a partial settings object (only keys that exist are used, wrong types are ignored),
    /// then clamps every value into the range the mixer UI allows.
    public func applying(patch: [String: Any]) throws -> ChainSettings {
        let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))
        let merged = Self.merge(base, patch)
        let s = try JSONDecoder().decode(ChainSettings.self, from: JSONSerialization.data(withJSONObject: merged))
        return s.clampedToUIRanges()
    }

    /// Every user-facing value inside the range its control allows (so no remote can push, e.g.,
    /// +60 dB of gain). Values the remote cannot edit are left alone.
    public func clampedToUIRanges() -> ChainSettings {
        func c(_ v: inout Float, _ r: ClosedRange<Float>) { v = v.isFinite ? min(r.upperBound, max(r.lowerBound, v)) : r.lowerBound }
        var s = self
        c(&s.inputGainDb, -12...24)
        c(&s.highPass.frequency, 20...500)
        c(&s.gate.thresholdDb, -80...(-20))
        c(&s.gate.rangeDb, -60...(-6))
        c(&s.gate.releaseMs, 50...1000)
        c(&s.preampComp.amountPercent, 0...100)
        c(&s.preampComp.outputDb, -12...12)
        s.autotune.key = min(11, max(0, s.autotune.key))
        c(&s.autotune.retuneMs, 0...400)
        c(&s.autotune.amountPercent, 0...100)
        c(&s.autotune.mixPercent, 0...100)
        s.eq = s.eq.clamped()
        c(&s.compressor.thresholdDb, -40...0)
        c(&s.compressor.ratio, 1...20)
        c(&s.compressor.kneeDb, 0...18)
        c(&s.compressor.headroomDb, 0.1...40)
        c(&s.compressor.attackMs, 0.1...100)
        c(&s.compressor.releaseMs, 1...1000)
        c(&s.compressor.makeupGainDb, 0...20)
        c(&s.delay.timeMs, 20...1000)
        c(&s.delay.feedbackPercent, 0...90)
        c(&s.delay.lowPassCutoff, 1000...15000)
        c(&s.delay.mixPercent, 0...100)
        c(&s.reverb.mixPercent, 0...100)
        c(&s.appChannel.trimDb, -20...12)
        c(&s.appChannel.eq.lowGainDb, -12...12)
        c(&s.appChannel.eq.midGainDb, -12...12)
        c(&s.appChannel.eq.highGainDb, -12...12)
        c(&s.appChannel.eq.lowFrequency, 60...500)
        c(&s.appChannel.eq.midFrequency, 250...8000)
        c(&s.appChannel.eq.midBandwidth, 0.2...3)
        c(&s.appChannel.eq.highFrequency, 3000...16000)
        c(&s.limiter.attackMs, 1...30)
        c(&s.limiter.releaseMs, 1...60)
        s.feedback.maxFixedNotches = min(12, max(0, s.feedback.maxFixedNotches))
        return s
    }
}

extension SubOutSettings {
    /// Partial update from a remote (unknown keys/wrong types ignored), then clamped.
    public func applying(patch: [String: Any]) throws -> SubOutSettings {
        let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))
        let merged = ChainSettings.merge(base, patch)
        return try JSONDecoder().decode(SubOutSettings.self, from: JSONSerialization.data(withJSONObject: merged)).clamped()
    }
}

/// PIN check with a per-client brake on guessing (10 000 PINs; 10 wrong tries → 60 s lockout).
public struct RemoteAuth {
    public var pin: String
    private var failures: [String: [Date]] = [:]
    public static let maxFailures = 10
    public static let window: TimeInterval = 60

    public init(pin: String) { self.pin = pin }

    public static func randomPIN() -> String { String(format: "%04d", Int.random(in: 0...9999)) }

    public enum Verdict: Equatable { case ok, wrong, locked }

    public mutating func check(_ candidate: String?, from client: String, now: Date = Date()) -> Verdict {
        var recent = (failures[client] ?? []).filter { now.timeIntervalSince($0) < Self.window }
        defer { failures[client] = recent.isEmpty ? nil : recent }
        if recent.count >= Self.maxFailures { return .locked }
        if let candidate, candidate == pin { return .ok }
        recent.append(now)
        return .wrong
    }
}
