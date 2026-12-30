import Foundation

// MARK: - Scene (what a preset stores)

/// One mixer scene: the processing of all 8 channel strips, the reverb and echo buses and the limiter. This is what a
/// preset stores. Routing/system state — each channel's source, fader, mute and solo, the master, the
/// monitor master, sub settings, main PEQ, MIC ON/OFF and the devices — is deliberately NOT part of it:
/// loading a preset must never re-route inputs or make the speakers louder.
public struct MixerSettings: Codable, Equatable, Sendable {
    public static let currentVersion = 2
    public static let channelCount = 8
    /// The feedback suppressor and the autotune are heavy per-channel options: at most this many each.
    public static let maxFeedbackChannels = 2
    public static let maxTuneChannels = 2

    public var version = MixerSettings.currentVersion
    /// Always exactly `channelCount` entries (decode pads/truncates).
    public var channels: [ChannelSettings]
    public var reverb = ReverbSettings()
    public var echo = EchoSettings()
    public var limiter = ChainSettings.Limiter()

    /// Fresh install: CH 1 = the mic chain the single-channel app shipped with, CH 2 = the app channel
    /// (neutral), CH 3–8 neutral.
    public init() {
        channels = (0..<Self.channelCount).map(Self.defaultChannel)
    }

    public static func defaultChannel(_ index: Int) -> ChannelSettings {
        switch index {
        case 0:
            let old = ChainSettings()
            var ch = ChannelSettings(chain: old)
            ch.name = "MIC"
            (ch.sends.revDb, ch.sends.echoDb) = legacySends(delay: old.delay, reverb: old.reverb)
            return ch
        case 1:
            var ch = ChannelSettings()
            ch.name = "APP"
            return ch
        default:
            var ch = ChannelSettings()
            ch.name = "CH \(index + 1)"
            return ch
        }
    }

    /// The strip left behind by a removed channel: neutral whatever its number, unlike `defaultChannel`.
    public static func blankChannel(_ index: Int) -> ChannelSettings {
        var ch = ChannelSettings()
        ch.name = "CH \(index + 1)"
        return ch
    }

    // MARK: Limits (feedback suppressor / autotune on at most 2 channels each)

    public var feedbackChannels: [Int] { channels.indices.filter { channels[$0].feedback.enabled } }
    public var tuneChannels: [Int] { channels.indices.filter { channels[$0].autotune.enabled } }

    /// Turns the feedback suppressor of `channel` on/off. Refuses (returns false, nothing changes) to turn
    /// it on when `maxFeedbackChannels` other channels already use it.
    @discardableResult
    public mutating func setFeedback(_ on: Bool, channel: Int) -> Bool {
        guard channels.indices.contains(channel) else { return false }
        if on, !channels[channel].feedback.enabled, feedbackChannels.count >= Self.maxFeedbackChannels { return false }
        channels[channel].feedback.enabled = on
        return true
    }

    /// Same rule for the autotune.
    @discardableResult
    public mutating func setAutotune(_ on: Bool, channel: Int) -> Bool {
        guard channels.indices.contains(channel) else { return false }
        if on, !channels[channel].autotune.enabled, tuneChannels.count >= Self.maxTuneChannels { return false }
        channels[channel].autotune.enabled = on
        return true
    }

    /// `setFeedback` / `setAutotune` for a UI that hides channels without a source: such a channel gives up
    /// its place instead of blocking one that is in use.
    @discardableResult
    public mutating func setFeedback(_ on: Bool, channel: Int, routing: [ChannelRouting]) -> Bool {
        if on, let idle = Self.idle(feedbackChannels, max: Self.maxFeedbackChannels, asking: channel, routing: routing) {
            channels[idle].feedback.enabled = false
        }
        return setFeedback(on, channel: channel)
    }

    @discardableResult
    public mutating func setAutotune(_ on: Bool, channel: Int, routing: [ChannelRouting]) -> Bool {
        if on, let idle = Self.idle(tuneChannels, max: Self.maxTuneChannels, asking: channel, routing: routing) {
            channels[idle].autotune.enabled = false
        }
        return setAutotune(on, channel: channel)
    }

    private static func idle(_ users: [Int], max: Int, asking channel: Int, routing: [ChannelRouting]) -> Int? {
        guard users.count >= max, !users.contains(channel) else { return nil }
        return users.last { !routing.indices.contains($0) || routing[$0].source.isOff }
    }

    /// Clears the feedback suppressor / autotune on every channel past the first two that use it (in
    /// channel order). Returns what was cleared, for the log ("CH 3: feedback suppressor", …).
    @discardableResult
    public mutating func enforceLimits() -> [String] {
        var cleared: [String] = []
        for i in feedbackChannels.dropFirst(Self.maxFeedbackChannels) {
            channels[i].feedback.enabled = false
            cleared.append("CH \(i + 1): feedback suppressor")
        }
        for i in tuneChannels.dropFirst(Self.maxTuneChannels) {
            channels[i].autotune.enabled = false
            cleared.append("CH \(i + 1): autotune")
        }
        return cleared
    }

    /// Exactly `channelCount` channels, compressors normalized to the C kernel, FS/tune limits applied.
    public func normalized() -> MixerSettings {
        var m = self
        if m.channels.count > Self.channelCount { m.channels = Array(m.channels.prefix(Self.channelCount)) }
        while m.channels.count < Self.channelCount { m.channels.append(Self.defaultChannel(m.channels.count)) }
        for i in m.channels.indices { m.channels[i].compressor = m.channels[i].compressor.normalizedForC() }
        m.enforceLimits()
        return m
    }
}

/// One channel strip's processing (order of the signal path). Source, fader, mute and solo are routing
/// (`ChannelRouting`), not part of the scene.
public struct ChannelSettings: Codable, Equatable, Sendable {
    public var name = ""
    /// Trim before everything (−12…+24 dB in the UI).
    public var inputGainDb: Float = 0
    /// Polarity (Ø).
    public var invert = false
    public var highPass = ChainSettings.HighPass(enabled: false, frequency: 100)
    public var gate = ChainSettings.Gate()
    public var preampComp = ChainSettings.PreampComp()
    public var feedback: ChainSettings.Feedback = { var f = ChainSettings.Feedback(); f.enabled = false; return f }()
    /// Fixed notches learned by "Ring out" on this channel.
    public var notches: [ChainSettings.FixedNotch] = []
    public var autotune = ChainSettings.AutoTune()
    public var eq = PEQ()
    /// Always the zero-latency C compressor; `type` is kept only so old JSON decodes.
    public var compressor: ChainSettings.Compressor = { var c = ChainSettings.Compressor(); c.enabled = false; return c }()
    /// −1 (left) … 0 … +1 (right): constant-power pan for a mono source, balance for a stereo pair.
    public var balance: Float = 0
    public var sends = Sends()

    /// A neutral strip: every processor off, flat EQ, on MAIN, no aux sends.
    public init() {}

    /// The processing of the old single-mic chain (`ChainSettings`) as a strip. Delay/reverb are not
    /// part of a strip (they live on the echo and reverb buses); the caller sets the sends.
    public init(chain c: ChainSettings) {
        self.init()
        inputGainDb = c.inputGainDb
        highPass = c.highPass
        gate = c.gate
        preampComp = c.preampComp
        feedback = c.feedback
        notches = c.notches
        autotune = c.autotune
        eq = c.eq
        compressor = c.compressor.normalizedForC()
    }

    public struct Sends: Codable, Equatable, Sendable {
        /// Assigned to MAIN (post-fader).
        public var main = true
        /// Levels in dB, ≤ −90 = off. MON defaults to pre-fader (a performer's mix must not follow the
        /// FOH fader), SUB, REVERB and ECHO to post-fader.
        public var monDb: Float = -90
        public var monPre = true
        public var subDb: Float = -90
        public var subPre = false
        public var revDb: Float = -90
        public var revPre = false
        public var echoDb: Float = -90
        public var echoPre = false
        public init() {}
    }
}

// MARK: - Routing (not in presets; persisted by the app layer)

/// What a channel strip listens to.
public enum ChannelSource: Codable, Equatable, Sendable {
    case off
    /// Channel(s) of the selected audio interface (the input device): `firstChannel` is 0-based;
    /// `stereo` = the pair firstChannel, firstChannel + 1.
    case interface(firstChannel: Int, stereo: Bool)
    /// Audio of other apps (Core Audio process tap).
    case app(AppInputSource)

    public var usesInterface: Bool { if case .interface = self { return true } else { return false } }
    /// The app source, nil for anything else (an `.app(.off)` counts as off).
    public var appSource: AppInputSource? {
        if case .app(let s) = self, s != .off { return s }
        return nil
    }
    public var isOff: Bool {
        switch self {
        case .off: return true
        case .app(let s): return s == .off
        case .interface: return false
        }
    }

    public var label: String {
        switch self {
        case .off: return "Tắt"
        case .interface(let c, let stereo): return stereo ? "In \(c + 1)–\(c + 2)" : "In \(c + 1)"
        case .app(let s): return s == .off ? "Tắt" : s.label
        }
    }
}

/// Per-channel routing/system state.
public struct ChannelRouting: Codable, Equatable, Sendable {
    public var source: ChannelSource = .off
    /// −90 (−∞)…+10 dB.
    public var faderDb: Float = 0
    public var muted = false
    public var solo = false
    public init(source: ChannelSource = .off, faderDb: Float = 0, muted: Bool = false, solo: Bool = false) {
        self.source = source
        self.faderDb = faderDb
        self.muted = muted
        self.solo = solo
    }

    /// Fresh install: CH 1 = interface input 1 (mono), CH 2 = the given app source (or off), CH 3–8 off.
    public static func defaults(appSource: AppInputSource = .off) -> [ChannelRouting] {
        var r = [ChannelRouting](repeating: ChannelRouting(), count: MixerSettings.channelCount)
        r[0].source = .interface(firstChannel: 0, stereo: false)
        r[1].source = appSource == .off ? .off : .app(appSource)
        return r
    }

    /// Exactly 8 entries (missing ones off), faders in range.
    public static func normalized(_ list: [ChannelRouting]) -> [ChannelRouting] {
        var r = Array(list.prefix(MixerSettings.channelCount))
        while r.count < MixerSettings.channelCount { r.append(ChannelRouting()) }
        for i in r.indices {
            let f = r[i].faderDb
            r[i].faderDb = f.isFinite ? min(10, max(-90, f)) : -90
            if case .interface(let c, let s) = r[i].source, c < 0 { r[i].source = .interface(firstChannel: 0, stereo: s) }
        }
        return r
    }
}

// MARK: - Compressor normalization (C kernel only)

extension ChainSettings.Compressor {
    /// The C compressor equivalent: `.apple` (AU DynamicsProcessor, removed) maps to the zero-latency
    /// compressor with the same threshold/attack/release/make-up. DynamicsProcessor has no ratio; its
    /// "headroom" (dB above threshold to full compression) acts like one: ratio = 1 + 20 / headroom,
    /// clamped 1.5…10 (headroom 10 dB → 3:1, 5 dB → 5:1, 40 dB → 1.5:1), 6 dB soft knee.
    public func normalizedForC() -> ChainSettings.Compressor {
        guard type == .apple else { return self }
        var c = self
        c.type = .muzicBox
        let h = headroomDb.isFinite ? max(0.1, headroomDb) : 10
        c.ratio = ((min(10, max(1.5, 1 + 20 / h))) * 10).rounded() / 10
        c.kneeDb = 6
        return c
    }
}

// MARK: - Migration from the single-channel `ChainSettings`

extension MixerSettings {
    /// Old preset (single mic chain + CH 2 trim/EQ + inline delay/reverb) → scene:
    /// - CH 1 = the old mic chain (same kernels; Apple compressor → C compressor, see `normalizedForC`);
    /// - delay → echo bus, reverb preset → reverb parameters; each old mix percentage → CH 1's send to
    ///   that effect (`sendDb`);
    /// - old `appChannel` → CH 2: trim → input gain, 3-band EQ → PEQ (low shelf / peak / high shelf,
    ///   bandwidth octaves → Q via `PEQ.q(fromOctaves:)`);
    /// - limiter as is; CH 3–8 neutral.
    public init(migrating c: ChainSettings) {
        self.init()
        var ch1 = ChannelSettings(chain: c)
        ch1.name = "MIC"
        (ch1.sends.revDb, ch1.sends.echoDb) = Self.legacySends(delay: c.delay, reverb: c.reverb)
        channels[0] = ch1
        echo = EchoSettings(enabled: c.delay.enabled, timeMs: c.delay.timeMs, feedbackPercent: c.delay.feedbackPercent,
                            lowPassCutoff: c.delay.lowPassCutoff).clamped()
        reverb = ReverbSettings(preset: c.reverb.preset)
        reverb.enabled = c.reverb.enabled
        limiter = c.limiter
        channels[1].inputGainDb = c.appChannel.trimDb
        channels[1].eq = PEQ.migrated(from: c.appChannel.eq)
        enforceLimits()
    }

    /// The send that keeps an old inline effect's wet-to-dry ratio. The old chain was a dry/wet
    /// crossfade (mix W ∈ 0…1); now the dry voice goes to MAIN at unity and the return (100 % wet) adds
    /// send × wet, so the same ratio needs send = W / (1 − W): 20·log10(W / (1 − W)), clamped −90…+10
    /// (W = 0 → −90 = off). e.g. 10 % → −19.1 dB, 35 % → −5.4 dB, 50 % → 0 dB.
    public static func sendDb(mixPercent: Float) -> Float {
        let w = mixPercent.isFinite ? min(1, max(0, mixPercent / 100)) : 0
        guard w > 0.0005 else { return -90 }
        guard w < 0.999 else { return 10 }   // W ≥ 0.76 would need more than the send's +10 dB maximum
        return min(10, max(-90, 20 * log10(w / (1 - w))))
    }

    /// CH 1's reverb and echo sends for an old inline chain: each effect's own mix (`sendDb`), −90 for a
    /// disabled effect; with both disabled both keep their mix (the returns are silent then).
    public static func legacySends(delay: ChainSettings.Delay, reverb: ChainSettings.Reverb) -> (rev: Float, echo: Float) {
        let any = delay.enabled || reverb.enabled
        return ((reverb.enabled || !any) ? sendDb(mixPercent: reverb.mixPercent) : -90,
                (delay.enabled || !any) ? sendDb(mixPercent: delay.mixPercent) : -90)
    }

    /// Inverse of `sendDb`: the old mix % with the same wet/dry ratio (W = s / (1 + s)).
    public static func legacyMixPercent(fromSendDb db: Float) -> Float {
        guard db > -90 else { return 0 }
        let s = powf(10, db / 20)
        return (s / (1 + s) * 1000).rounded() / 10
    }
}

// MARK: - Lenient JSON (+ old-format detection)

extension MixerSettings {
    /// Top-level keys of the old single-channel `ChainSettings` that a scene does not have.
    static let legacyKeys: Set<String> = ["inputGainDb", "highPass", "gate", "preampComp", "feedback", "notches",
                                          "autotune", "eq", "compressor", "delay", "reverb", "appChannel"]

    /// True for a preset body in the old `ChainSettings` shape (no `channels`, no `version`, some old
    /// top-level key; a scene has its own top-level `reverb`).
    public static func isLegacyJSON(_ obj: [String: Any]) -> Bool {
        obj["channels"] == nil && obj["version"] == nil && !legacyKeys.isDisjoint(with: obj.keys)
    }

    /// Decodes a scene written by any version of the app: an old single-channel preset is migrated
    /// (`init(migrating:)`); otherwise keys missing from the JSON keep their defaults, unknown keys are
    /// ignored, a channel that cannot be decoded falls back to its default, and `channels` is padded or
    /// truncated to 8. FS/tune limits are applied.
    public static func decodeLenient(from data: Data) throws -> MixerSettings {
        let stored = try JSONSerialization.jsonObject(with: data)
        guard let obj = stored as? [String: Any] else { return MixerSettings() }
        if isLegacyJSON(obj) {
            return MixerSettings(migrating: try ChainSettings.decodeLenient(from: data))
        }
        var top = obj
        var storedChannels = top.removeValue(forKey: "channels") as? [Any] ?? []
        migrateFXBus(&top, channels: &storedChannels)
        var baseTop = try JSONSerialization.jsonObject(with: JSONEncoder().encode(MixerSettings())) as? [String: Any] ?? [:]
        baseTop.removeValue(forKey: "channels")
        let merged = ChainSettings.merge(baseTop, top) as? [String: Any] ?? baseTop
        var withChannels = merged
        withChannels["channels"] = [Any]()
        var m = (try? JSONDecoder().decode(MixerSettings.self, from: JSONSerialization.data(withJSONObject: withChannels)))
            ?? MixerSettings()
        m.version = Self.currentVersion
        m.reverb = m.reverb.clamped()
        m.echo = m.echo.clamped()
        m.channels = (0..<Self.channelCount).map { i in
            guard i < storedChannels.count else { return defaultChannel(i) }
            return decodeChannel(storedChannels[i], index: i)
        }
        return m.normalized()
    }

    static func decodeChannel(_ stored: Any, index: Int) -> ChannelSettings {
        let fallback = defaultChannel(index)
        guard var d = stored as? [String: Any],
              let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(fallback)) else { return fallback }
        if let old = d["eq"], let new = PEQ.migrateJSON(old) { d["eq"] = new }
        func decode(_ obj: [String: Any]) -> ChannelSettings? {
            let merged = ChainSettings.merge(base, obj)
            guard let data = try? JSONSerialization.data(withJSONObject: merged) else { return nil }
            return try? JSONDecoder().decode(ChannelSettings.self, from: data)
        }
        // A malformed notch list must not throw away the whole channel.
        if let ch = decode(d) { return ch }
        d.removeValue(forKey: "notches")
        return decode(d) ?? fallback
    }
}
