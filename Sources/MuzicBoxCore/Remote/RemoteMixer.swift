import Foundation

// The 8-channel mixer part of the remote protocol (see RemoteProtocol.swift for the transport):
//
//   state  `channels` — 8 × RemoteState.Channel (index, name, source, processing, sends, fader…)
//          `reverb`   — ReverbSettings (parameters, return), `reverbPreset` the matching preset ("" = edited)
//          `echo`     — EchoSettings (delay, echo → reverb send, return)
//          `monitor`  — RemoteState.Monitor (level, mute, active, status, device)
//          `sources`  — [key, label, "1" if playing] every source a channel can take
//          `key`      — RemoteState.Key: detected key of the music (auto key), see `KeySnapshot`
//   cmd    {"channels": {"3": {"faderDb": -6, "eq": {"low": {"gainDb": 3}}, "source": "in:2"}}}
//          {"cmd": "channel", "ch": 3, "param": "faderDb", "value": -6}       (one parameter)
//          {"reverb": {…partial ReverbSettings, "preset": "plate"…}}, {"echo": {…partial EchoSettings…}},
//          {"monitorDb": −90…10}, {"monitorMuted": bool},
//          {"monitorDevice": "<uid>" | ""}, {"action": "learn" | "stopLearn" | "resetNotches", "ch": 0…7}
//   meters frame = the 22 legacy values, then per channel [inPk, inRms, outPk, outRms, compGR, flags]
//          (flags: 1 input clip, 2 output clip, 4 gate open), then the buses MAIN, MON, SUB, REVERB,
//          REVERB return, ECHO, ECHO return, monitor out as [pk, rms] each (`RemoteMeters`).

// MARK: - State

extension RemoteState {
    /// One channel strip as the remote sees it (scene processing + routing + run status), flat and small.
    public struct Channel: Codable, Equatable, Sendable {
        public var i: Int
        public var name: String
        /// `ChannelSource.remoteKey`: "off" | "in:N" (mono, 0-based) | "st:N" (pair N, N+1) | "all" | "bundle:<id>".
        public var source: String
        public var sourceLabel: String
        /// "off" | "in" | "app"
        public var kind: String
        public var active: Bool
        public var status: String?
        public var gainDb: Float
        public var invert: Bool
        public var hpfOn: Bool
        public var hpfHz: Float
        public var gateOn: Bool
        public var gateDb: Float
        public var eq: PEQ
        public var compOn: Bool
        public var compThresholdDb: Float
        public var compRatio: Float
        public var compMakeupDb: Float
        public var fbOn: Bool
        public var tuneOn: Bool
        /// Autotune key/scale follow the detected key of the music (`ChainSettings.AutoTune.autoKey`).
        public var tuneAuto: Bool
        public var learning: Bool
        public var balance: Float
        public var main: Bool
        public var monDb: Float
        public var monPre: Bool
        public var subDb: Float
        public var subPre: Bool
        public var revDb: Float
        public var revPre: Bool
        public var echoDb: Float
        public var echoPre: Bool
        public var faderDb: Float
        public var muted: Bool
        public var solo: Bool

        public init(index: Int, settings c: ChannelSettings, routing r: ChannelRouting,
                    active: Bool = false, status: String? = nil, learning: Bool = false) {
            i = index
            name = c.name.isEmpty ? "CH \(index + 1)" : c.name
            source = r.source.remoteKey
            sourceLabel = r.source.label
            kind = r.source.isOff ? "off" : r.source.usesInterface ? "in" : "app"
            self.active = active
            self.status = status
            gainDb = c.inputGainDb
            invert = c.invert
            hpfOn = c.highPass.enabled
            hpfHz = c.highPass.frequency
            gateOn = c.gate.enabled
            gateDb = c.gate.thresholdDb
            eq = c.eq
            compOn = c.compressor.enabled
            compThresholdDb = c.compressor.thresholdDb
            compRatio = c.compressor.ratio
            compMakeupDb = c.compressor.makeupGainDb
            fbOn = c.feedback.enabled
            tuneOn = c.autotune.enabled
            tuneAuto = c.autotune.autoKey
            self.learning = learning
            balance = c.balance
            main = c.sends.main
            monDb = c.sends.monDb
            monPre = c.sends.monPre
            subDb = c.sends.subDb
            subPre = c.sends.subPre
            revDb = c.sends.revDb
            revPre = c.sends.revPre
            echoDb = c.sends.echoDb
            echoPre = c.sends.echoPre
            faderDb = r.faderDb
            muted = r.muted
            solo = r.solo
        }
    }

    /// Monitor master (MON bus → its own output device).
    public struct Monitor: Codable, Equatable, Sendable {
        public var levelDb: Float = 0
        public var muted = false
        public var active = false
        public var status: String?
        public var device = ""
        public var deviceName = ""
        /// [uid, name] — "" = none.
        public var choices: [[String]] = []
        public init() {}
    }

    /// All 8 channels from the scene + routing (+ per-channel run status, which may be shorter/longer).
    public static func channels(mixer: MixerSettings, routing: [ChannelRouting], active: [Bool] = [],
                                status: [String?] = [], learning: [Bool] = []) -> [Channel] {
        let routing = ChannelRouting.normalized(routing)
        return (0..<MixerSettings.channelCount).map { i in
            Channel(index: i, settings: i < mixer.channels.count ? mixer.channels[i] : MixerSettings.defaultChannel(i),
                    routing: routing[i], active: i < active.count && active[i],
                    status: i < status.count ? status[i] : nil, learning: i < learning.count && learning[i])
        }
    }

    /// Every source a channel can take: off, each interface input (mono) and each pair (stereo), all apps,
    /// the apps that play audio, plus apps assigned to a channel that are not running right now.
    public static func sourceChoices(inputChannels: Int, apps: [AudioApp], assigned: [ChannelSource] = []) -> [[String]] {
        var out: [[String]] = [["off", "Tắt", ""]]
        let n = max(0, min(RemoteChannelPatch.maxInterfaceChannels, inputChannels))
        for c in 0..<n { out.append([ChannelSource.interface(firstChannel: c, stereo: false).remoteKey, "In \(c + 1)", ""]) }
        for c in stride(from: 0, to: n - 1, by: 2) {
            out.append([ChannelSource.interface(firstChannel: c, stereo: true).remoteKey, "In \(c + 1)–\(c + 2) (stereo)", ""])
        }
        out.append(["all", "Tất cả app", ""])
        out += apps.map { ["bundle:" + $0.bundleID, $0.name, $0.isPlaying ? "1" : ""] }
        for s in assigned {
            let key = s.remoteKey
            guard !out.contains(where: { $0[0] == key }) else { continue }
            out.append([key, s.label, ""])
        }
        return out
    }
}

// MARK: - Source keys

extension ChannelSource {
    /// Wire key: "off" | "in:N" | "st:N" | "all" | "bundle:<id>".
    public var remoteKey: String {
        switch self {
        case .off: return "off"
        case .interface(let c, let stereo): return (stereo ? "st:" : "in:") + String(c)
        case .app(let s): return s.key
        }
    }

    /// Parses a wire key. `inputChannels` > 0 limits interface channels to what the selected interface
    /// has; 0 (unknown / no interface) allows any channel up to `maxInterfaceChannels`.
    public static func fromRemote(key: String, apps: [AudioApp], inputChannels: Int) throws -> ChannelSource {
        func bad(_ why: String) -> RemoteCommand.Invalid { RemoteCommand.Invalid(description: why) }
        if key == "off" { return .off }
        if key.hasPrefix("in:") || key.hasPrefix("st:") {
            let stereo = key.hasPrefix("st:")
            guard let c = Int(key.dropFirst(3)), c >= 0 else { throw bad("bad source") }
            let last = c + (stereo ? 1 : 0)
            let limit = inputChannels > 0 ? min(inputChannels, RemoteChannelPatch.maxInterfaceChannels) : RemoteChannelPatch.maxInterfaceChannels
            guard last < limit else { throw bad("Card âm thanh không có kênh In \(last + 1)") }
            return .interface(firstChannel: c, stereo: stereo)
        }
        guard let app = AppInputSource.from(key: key, apps: apps) else { throw bad("bad source") }
        return app == .off ? .off : .app(app)
    }
}

// MARK: - Channel commands

/// A decoded, validated and clamped change to one channel. Unknown parameters and wrong types are
/// rejected at decode time (nothing is applied); values are clamped to the ranges the model/UI use.
public struct RemoteChannelPatch: Equatable {
    public var floats: [String: Float] = [:]
    public var bools: [String: Bool] = [:]
    public var name: String?
    /// Raw source key; resolved by the caller (needs the app list and the interface) with `ChannelSource.fromRemote`.
    public var source: String?
    public var eqPatch: [String: Any]?

    public static let maxInterfaceChannels = 64
    public static let maxNameLength = 16

    /// Number parameters and their ranges (same as the model: `ChainSettings.clampedToUIRanges`,
    /// `ChannelRouting.normalized`, sends/fader −90…+10, balance −1…+1).
    public static let ranges: [String: ClosedRange<Float>] = [
        "gainDb": -12...24,
        "hpfHz": 20...500,
        "gateDb": -80...(-20),
        "compThresholdDb": -40...0,
        "compRatio": 1...20,
        "compMakeupDb": 0...20,
        "balance": -1...1,
        "monDb": -90...10,
        "subDb": -90...10,
        "revDb": -90...10,
        "echoDb": -90...10,
        "faderDb": -90...10,
    ]
    public static let boolParams: Set<String> = ["invert", "hpfOn", "gateOn", "eqOn", "compOn", "fbOn", "tuneOn",
                                                 "tuneAuto", "main", "monPre", "subPre", "revPre", "echoPre", "muted", "solo"]

    public init() {}

    public var isEmpty: Bool { floats.isEmpty && bools.isEmpty && name == nil && source == nil && eqPatch == nil }

    public static func == (a: RemoteChannelPatch, b: RemoteChannelPatch) -> Bool {
        a.floats == b.floats && a.bools == b.bools && a.name == b.name && a.source == b.source
            && (a.eqPatch.map { NSDictionary(dictionary: $0) } == b.eqPatch.map { NSDictionary(dictionary: $0) })
    }

    public static func decode(_ obj: [String: Any]) throws -> RemoteChannelPatch {
        var p = RemoteChannelPatch()
        for (k, v) in obj { try p.set(k, v) }
        return p
    }

    /// Sets one parameter from a JSON value (validated + clamped).
    public mutating func set(_ k: String, _ v: Any) throws {
        func bad(_ why: String) -> RemoteCommand.Invalid { RemoteCommand.Invalid(description: why) }
        if let r = Self.ranges[k] {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { throw bad("\(k) must be a number") }
            floats[k] = min(r.upperBound, max(r.lowerBound, n.floatValue))
        } else if Self.boolParams.contains(k) {
            guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw bad("\(k) must be true/false") }
            bools[k] = n.boolValue
        } else if k == "name" {
            guard let s = v as? String else { throw bad("name must be a string") }
            let t = String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength))
            guard !t.isEmpty else { throw bad("name must not be empty") }
            name = t
        } else if k == "source" {
            guard let s = v as? String, !s.isEmpty else { throw bad("source must be a string") }
            source = s
        } else if k == "eq" {
            guard let d = v as? [String: Any] else { throw bad("eq must be an object") }
            eqPatch = eqPatch.map { ChainSettings.mergePatch($0, d) } ?? d
        } else {
            throw bad("unknown channel param \(k)")
        }
    }

    /// Later values win (two patches for the same channel in one command).
    public mutating func merge(_ o: RemoteChannelPatch) {
        floats.merge(o.floats) { $1 }
        bools.merge(o.bools) { $1 }
        if let n = o.name { name = n }
        if let s = o.source { source = s }
        if let e = o.eqPatch { eqPatch = eqPatch.map { ChainSettings.mergePatch($0, e) } ?? e }
    }

    /// Applies everything except the source to `mixer` / `routing` (channel `i`). The feedback
    /// suppressor / autotune limits (`MixerSettings.max…Channels`) are enforced: a refused switch is
    /// skipped and reported in the returned messages, every other value is still applied.
    @discardableResult
    public func apply(channel i: Int, mixer: inout MixerSettings, routing: inout [ChannelRouting]) throws -> [String] {
        guard (0..<MixerSettings.channelCount).contains(i), mixer.channels.indices.contains(i), routing.indices.contains(i) else {
            throw RemoteCommand.Invalid(description: "bad channel")
        }
        var refused: [String] = []
        var c = mixer.channels[i]
        if let n = name { c.name = n }
        for (k, v) in floats {
            switch k {
            case "gainDb": c.inputGainDb = v
            case "hpfHz": c.highPass.frequency = v
            case "gateDb": c.gate.thresholdDb = v
            case "compThresholdDb": c.compressor.thresholdDb = v
            case "compRatio": c.compressor.ratio = v
            case "compMakeupDb": c.compressor.makeupGainDb = v
            case "balance": c.balance = v
            case "monDb": c.sends.monDb = v
            case "subDb": c.sends.subDb = v
            case "revDb": c.sends.revDb = v
            case "echoDb": c.sends.echoDb = v
            case "faderDb": routing[i].faderDb = v
            default: break
            }
        }
        for (k, v) in bools {
            switch k {
            case "invert": c.invert = v
            case "hpfOn": c.highPass.enabled = v
            case "gateOn": c.gate.enabled = v
            case "eqOn": c.eq.enabled = v
            case "compOn": c.compressor.enabled = v
            case "tuneAuto": c.autotune.autoKey = v
            case "main": c.sends.main = v
            case "monPre": c.sends.monPre = v
            case "subPre": c.sends.subPre = v
            case "revPre": c.sends.revPre = v
            case "echoPre": c.sends.echoPre = v
            case "muted": routing[i].muted = v
            case "solo": routing[i].solo = v
            default: break
            }
        }
        if let e = eqPatch { c.eq = try c.eq.applying(patch: e) }
        c.compressor = c.compressor.normalizedForC()
        mixer.channels[i] = c
        if let on = bools["fbOn"], !mixer.setFeedback(on, channel: i) {
            refused.append(Self.limitMessage(feature: "Chống hú", max: MixerSettings.maxFeedbackChannels, using: mixer.feedbackChannels))
        }
        if let on = bools["tuneOn"], !mixer.setAutotune(on, channel: i) {
            refused.append(Self.limitMessage(feature: "Autotune", max: MixerSettings.maxTuneChannels, using: mixer.tuneChannels))
        }
        return refused
    }

    public static func limitMessage(feature: String, max: Int, using: [Int]) -> String {
        "\(feature) chỉ bật được trên tối đa \(max) kênh (đang bật: \(using.map { "CH \($0 + 1)" }.joined(separator: ", "))). Tắt ở kênh khác trước."
    }
}

extension ChainSettings {
    /// Deep merge of two partial JSON objects (for patches: every key of `b` wins, objects merge).
    static func mergePatch(_ a: [String: Any], _ b: [String: Any]) -> [String: Any] {
        var out = a
        for (k, v) in b {
            if let vb = v as? [String: Any], let va = out[k] as? [String: Any] { out[k] = mergePatch(va, vb) } else { out[k] = v }
        }
        return out
    }
}

// MARK: - Reverb and echo buses

extension ReverbSettings {
    /// Partial update from a remote: `preset` (a `ReverbPreset` raw value, unknown rejected) loads that
    /// preset first, the other keys then win; unknown keys and values of the wrong kind are ignored, a
    /// value that still does not decode is rejected; clamped.
    public func applying(patch: [String: Any]) throws -> ReverbSettings {
        var start = self
        var patch = patch
        if let v = patch.removeValue(forKey: "preset") {
            guard let key = v as? String, let p = ReverbPreset(rawValue: key) else {
                throw RemoteCommand.Invalid(description: "unknown reverb preset")
            }
            start.load(p)
        }
        return try RemoteBus.apply(patch, to: start).clamped()
    }
}

extension EchoSettings {
    /// Partial update from a remote (as `ReverbSettings.applying`), then clamped.
    public func applying(patch: [String: Any]) throws -> EchoSettings {
        try RemoteBus.apply(patch, to: self).clamped()
    }
}

enum RemoteBus {
    static func apply<T: Codable>(_ patch: [String: Any], to value: T) throws -> T {
        let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        let merged = ChainSettings.merge(base, patch)
        do {
            return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: merged))
        } catch {
            throw RemoteCommand.Invalid(description: "bad value type")
        }
    }
}

// MARK: - Backward compatibility (the single-channel protocol)

/// The old `settings` (a `ChainSettings`) view of the scene, for commands/pages of the single-channel
/// protocol: CH 1 = the mic chain, CH 2 = the app channel's trim + 3-band EQ, delay = the echo bus,
/// reverb = the reverb bus (its preset; Phòng nhỏ when edited, and a patch only reloads the preset when it
/// names one), the old mix % = CH 1's echo / reverb send.
public enum RemoteLegacy {
    public static func chain(from m: MixerSettings) -> ChainSettings {
        var c = ChainSettings()
        let ch = m.channels[0]
        c.inputGainDb = ch.inputGainDb
        c.highPass = ch.highPass
        c.gate = ch.gate
        c.preampComp = ch.preampComp
        c.feedback = ch.feedback
        c.notches = ch.notches
        c.autotune = ch.autotune
        c.eq = ch.eq
        c.compressor = ch.compressor
        c.delay = .init(enabled: m.echo.enabled, timeMs: m.echo.timeMs, feedbackPercent: m.echo.feedbackPercent,
                        lowPassCutoff: m.echo.lowPassCutoff, mixPercent: MixerSettings.legacyMixPercent(fromSendDb: ch.sends.echoDb))
        c.reverb = .init(enabled: m.reverb.enabled, preset: m.reverb.preset ?? .smallRoom,
                         mixPercent: MixerSettings.legacyMixPercent(fromSendDb: ch.sends.revDb))
        c.limiter = m.limiter
        c.appChannel = .init(trimDb: m.channels[1].inputGainDb, eq: threeBand(m.channels[1].eq))
        return c
    }

    /// CH 2's PEQ as the old 3-band EQ (shelves = LOW/HIGH, mid = HIGH-MID unless only LOW-MID has gain).
    static func threeBand(_ p: PEQ) -> ChainSettings.EQ {
        let mid = (p.lowMid.gainDb != 0 && p.highMid.gainDb == 0) ? p.lowMid : p.highMid
        return ChainSettings.EQ(enabled: p.enabled,
                                lowFrequency: p.low.frequency, lowGainDb: p.low.usesGain ? p.low.gainDb : 0,
                                midFrequency: mid.frequency, midGainDb: mid.gainDb,
                                midBandwidth: (PEQ.octaves(fromQ: mid.q) * 100).rounded() / 100,
                                highFrequency: p.high.frequency, highGainDb: p.high.usesGain ? p.high.gainDb : 0)
    }

    /// Applies an old `settings` patch: only the top-level groups present in the patch are written
    /// (so nothing round-trips through a lossy conversion). Returns refused FS/tune switches.
    @discardableResult
    public static func apply(patch: [String: Any], to m: inout MixerSettings) throws -> [String] {
        let old = chain(from: m)
        let new = try old.applying(patch: patch)
        let has = { (k: String) in patch[k] != nil }
        var refused: [String] = []
        var ch = m.channels[0]
        if has("inputGainDb") { ch.inputGainDb = new.inputGainDb }
        if has("highPass") { ch.highPass = new.highPass }
        if has("gate") { ch.gate = new.gate }
        if has("preampComp") { ch.preampComp = new.preampComp }
        if has("eq") { ch.eq = new.eq }
        if has("compressor") { ch.compressor = new.compressor.normalizedForC() }
        if has("feedback") { var f = new.feedback; f.enabled = ch.feedback.enabled; ch.feedback = f }
        if has("autotune") { var a = new.autotune; a.enabled = ch.autotune.enabled; ch.autotune = a }
        m.channels[0] = ch
        if has("feedback"), new.feedback.enabled != old.feedback.enabled, !m.setFeedback(new.feedback.enabled, channel: 0) {
            refused.append(RemoteChannelPatch.limitMessage(feature: "Chống hú", max: MixerSettings.maxFeedbackChannels, using: m.feedbackChannels))
        }
        if has("autotune"), new.autotune.enabled != old.autotune.enabled, !m.setAutotune(new.autotune.enabled, channel: 0) {
            refused.append(RemoteChannelPatch.limitMessage(feature: "Autotune", max: MixerSettings.maxTuneChannels, using: m.tuneChannels))
        }
        let delayPatch = patch["delay"] as? [String: Any], reverbPatch = patch["reverb"] as? [String: Any]
        if has("delay") {
            m.echo.enabled = new.delay.enabled
            m.echo.timeMs = new.delay.timeMs
            m.echo.feedbackPercent = new.delay.feedbackPercent
            m.echo.lowPassCutoff = new.delay.lowPassCutoff
            m.echo = m.echo.clamped()
        }
        if has("reverb") {
            m.reverb.enabled = new.reverb.enabled
            if reverbPatch?["preset"] != nil { m.reverb.load(new.reverb.preset) }
        }
        if delayPatch?["mixPercent"] != nil { m.channels[0].sends.echoDb = MixerSettings.sendDb(mixPercent: new.delay.mixPercent) }
        if reverbPatch?["mixPercent"] != nil { m.channels[0].sends.revDb = MixerSettings.sendDb(mixPercent: new.reverb.mixPercent) }
        if has("limiter") { m.limiter = new.limiter }
        if let app = patch["appChannel"] as? [String: Any] {
            if app["trimDb"] != nil { m.channels[1].inputGainDb = new.appChannel.trimDb }
            if app["eq"] != nil { m.channels[1].eq = applyThreeBand(new.appChannel.eq, old: old.appChannel.eq, to: m.channels[1].eq) }
        }
        return refused
    }

    /// Writes only the 3-band fields that changed onto CH 2's PEQ (LOW/HIGH shelves, mid → the band
    /// `threeBand` shows).
    static func applyThreeBand(_ n: ChainSettings.EQ, old o: ChainSettings.EQ, to p: PEQ) -> PEQ {
        var p = p
        if n.enabled != o.enabled { p.enabled = n.enabled }
        if n.lowFrequency != o.lowFrequency { p.low.frequency = n.lowFrequency }
        if n.lowGainDb != o.lowGainDb { p.low.type = .lowShelf; p.low.gainDb = n.lowGainDb }
        if n.highFrequency != o.highFrequency { p.high.frequency = n.highFrequency }
        if n.highGainDb != o.highGainDb { p.high.type = .highShelf; p.high.gainDb = n.highGainDb }
        let midKey: WritableKeyPath<PEQ, PEQ.Band> = (p.lowMid.gainDb != 0 && p.highMid.gainDb == 0) ? \.lowMid : \.highMid
        if n.midFrequency != o.midFrequency { p[keyPath: midKey].frequency = n.midFrequency }
        if n.midGainDb != o.midGainDb { p[keyPath: midKey].gainDb = n.midGainDb }
        if n.midBandwidth != o.midBandwidth { p[keyPath: midKey].q = PEQ.q(fromOctaves: n.midBandwidth) }
        return p.clamped()
    }
}

// MARK: - Meters

public enum RemoteMeters {
    public static let legacyCount = 22
    public static let perChannel = 6
    /// Index of channel `i`'s first value in the frame.
    public static func channelBase(_ i: Int) -> Int { legacyCount + i * perChannel }
    public static let busBase = legacyCount + MixerSettings.channelCount * perChannel

    /// Per channel [inPk, inRms, outPk, outRms, compGR, flags], then MAIN, MON, SUB, REVERB, REVERB
    /// return, ECHO, ECHO return, monitor out as [pk, rms].
    public static func mixerValues(_ live: LiveMeters) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(MixerSettings.channelCount * perChannel + 16)
        for i in 0..<MixerSettings.channelCount {
            let s = i < live.channels.count ? live.channels[i] : StripMeters()
            let flags: Float = (s.input.clipped ? 1 : 0) + (s.output.clipped ? 2 : 0) + (s.gateOpen ? 4 : 0)
            out += [s.input.peakDb, s.input.rmsDb, s.output.peakDb, s.output.rmsDb, s.compressorReductionDb, flags]
        }
        let b = live.buses
        for r in [b.main, b.mon, b.sub, b.reverb, b.reverbReturn, b.echo, b.echoReturn, b.monitor] { out += [r.peakDb, r.rmsDb] }
        return out
    }

    /// JSON array, one decimal, "-120" for non-finite values, trailing ".0" dropped.
    public static func encode(_ values: [Float]) -> String {
        "[" + values.map { v -> String in
            let r = v.isFinite ? (v * 10).rounded() / 10 : -120
            return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
        }.joined(separator: ",") + "]"
    }
}
