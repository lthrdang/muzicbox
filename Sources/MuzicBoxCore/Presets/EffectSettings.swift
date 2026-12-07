import CMuzicBoxDSP
import Foundation

/// The REVERB bus: every channel's reverb send → FDN reverb (100 % wet) → return level/mute → MAIN.
public struct ReverbSettings: Codable, Equatable, Sendable {
    private static let base = ReverbPreset.smallRoom.kernelParams

    public var enabled = true
    public var preDelayMs: Float = base.preDelayMs
    /// 0…1
    public var size: Float = base.size
    /// RT60, seconds
    public var decaySeconds: Float = base.decaySeconds
    /// 0…1
    public var damping: Float = base.damping
    public var lowCutHz: Float = base.lowCutHz
    public var highCutHz: Float = base.highCutHz
    /// 0 = mono … 1 = full stereo
    public var width: Float = base.width
    /// 0…1
    public var earlyLevel: Float = base.earlyLevel
    /// 0…1
    public var modDepth: Float = base.modDepth
    /// Return level into MAIN, −90 (−∞)…+10 dB.
    public var returnDb: Float = 0
    public var returnMuted = false

    public init() {}

    public init(preset: ReverbPreset) {
        load(preset)
    }

    public static let ranges: [WritableKeyPath<ReverbSettings, Float>: ClosedRange<Float>] = [
        \.preDelayMs: 0...200, \.size: 0...1, \.decaySeconds: 0.2...10, \.damping: 0...1,
        \.lowCutHz: 20...1000, \.highCutHz: 1000...20000, \.width: 0...1, \.earlyLevel: 0...1, \.modDepth: 0...1,
        \.returnDb: -90...10,
    ]

    static let parameterPaths: [WritableKeyPath<ReverbSettings, Float>] = [
        \.preDelayMs, \.size, \.decaySeconds, \.damping, \.lowCutHz, \.highCutHz, \.width, \.earlyLevel, \.modDepth,
    ]

    /// Sets the nine parameters of `preset`; enabled and the return stay as they are.
    public mutating func load(_ preset: ReverbPreset) {
        let p = preset.kernelParams
        preDelayMs = p.preDelayMs
        size = p.size
        decaySeconds = p.decaySeconds
        damping = p.damping
        lowCutHz = p.lowCutHz
        highCutHz = p.highCutHz
        width = p.width
        earlyLevel = p.earlyLevel
        modDepth = p.modDepth
    }

    /// The preset whose parameters these are, nil = edited.
    public var preset: ReverbPreset? {
        ReverbPreset.allCases.first { p in
            let other = ReverbSettings(preset: p)
            return Self.parameterPaths.allSatisfy { abs(self[keyPath: $0] - other[keyPath: $0]) <= 1e-4 * max(1, abs(other[keyPath: $0])) }
        }
    }

    public var returnsSilence: Bool { returnMuted || !enabled }

    public func clamped() -> ReverbSettings {
        var s = self
        for path in Self.parameterPaths + [\.returnDb] {
            guard let r = Self.ranges[path] else { continue }
            let v = s[keyPath: path]
            s[keyPath: path] = v.isFinite ? min(r.upperBound, max(r.lowerBound, v)) : r.lowerBound
        }
        return s
    }

    var kernelParams: MBReverbParams {
        MBReverbParams(preDelayMs: preDelayMs, size: size, decaySeconds: decaySeconds, damping: damping, lowCutHz: lowCutHz,
                       highCutHz: highCutHz, width: width, earlyLevel: earlyLevel, modDepth: modDepth)
    }
}

/// The ECHO bus: every channel's echo send → delay (100 % wet) → return level/mute → MAIN, and
/// optionally into the reverb ("Echo vào reverb").
public struct EchoSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var timeMs: Float = 180
    public var feedbackPercent: Float = 20
    public var lowPassCutoff: Float = 6000
    public var toReverb = false
    public var toReverbDb: Float = 0
    public var returnDb: Float = 0
    public var returnMuted = false

    public init() {}

    public init(enabled: Bool, timeMs: Float, feedbackPercent: Float, lowPassCutoff: Float) {
        self.enabled = enabled
        self.timeMs = timeMs
        self.feedbackPercent = feedbackPercent
        self.lowPassCutoff = lowPassCutoff
    }

    public var returnsSilence: Bool { returnMuted || !enabled }
    public var feedsReverb: Bool { enabled && toReverb }

    public func clamped() -> EchoSettings {
        func c(_ v: inout Float, _ r: ClosedRange<Float>) { v = v.isFinite ? min(r.upperBound, max(r.lowerBound, v)) : r.lowerBound }
        var s = self
        c(&s.timeMs, 20...1000)
        c(&s.feedbackPercent, 0...90)
        c(&s.lowPassCutoff, 1000...15000)
        c(&s.toReverbDb, -90...10)
        c(&s.returnDb, -90...10)
        return s
    }
}

extension ReverbPreset {
    var kernelParams: MBReverbParams {
        var p = mb_reverb_default_params()
        let index = Int32(Self.allCases.firstIndex(of: self) ?? 0)
        _ = mb_reverb_preset(index, &p)
        return p
    }
}

// MARK: - Migration of the single FX bus (delay → reverb → one return)

extension MixerSettings {
    /// Rewrites an old scene's top-level `fx` (delay → reverb in series, one return) and every channel's
    /// `sends.fxDb/fxPre` into `reverb`, `echo` and `revDb/revPre/echoDb/echoPre`, in the JSON object,
    /// keeping the old sound:
    /// - reverb only → the FX send goes to the reverb; delay only → to the echo;
    /// - both → to the echo, which feeds the reverb at 0 dB with its own return at −∞ (the old
    ///   reverb(delay(send)));
    /// - neither → to both (their returns are silent then; turning one on restores the old level).
    /// The old return level and mute go to the reverb return, and to the echo return unless both were on.
    static func migrateFXBus(_ top: inout [String: Any], channels: inout [Any]) {
        let fxValue = top.removeValue(forKey: "fx")
        let isNew = top["reverb"] != nil || top["echo"] != nil
        let hasOldSends = channels.contains { (($0 as? [String: Any])?["sends"] as? [String: Any])?["fxDb"] != nil }
        guard !isNew, fxValue != nil || hasOldSends else {
            channels = channels.map { stored in
                guard var ch = stored as? [String: Any], var sends = ch["sends"] as? [String: Any] else { return stored }
                sends.removeValue(forKey: "fxDb")
                sends.removeValue(forKey: "fxPre")
                ch["sends"] = sends
                return ch
            }
            return
        }
        let fx = fxValue as? [String: Any] ?? [:]
        let oldReverb = fx["reverb"] as? [String: Any] ?? [:]
        let oldDelay = fx["delay"] as? [String: Any] ?? [:]
        let reverbOn = (oldReverb["enabled"] as? Bool) ?? true
        let delayOn = (oldDelay["enabled"] as? Bool) ?? false
        let preset = (oldReverb["preset"] as? String).flatMap(ReverbPreset.init(rawValue:)) ?? .smallRoom

        var reverb = ReverbSettings(preset: preset)
        reverb.enabled = reverbOn
        var echo = EchoSettings()
        echo.enabled = delayOn
        if let v = Self.number(oldDelay["timeMs"]) { echo.timeMs = v }
        if let v = Self.number(oldDelay["feedbackPercent"]) { echo.feedbackPercent = v }
        if let v = Self.number(oldDelay["lowPassCutoff"]) { echo.lowPassCutoff = v }
        if let v = Self.number(fx["returnDb"]) { reverb.returnDb = v; echo.returnDb = v }
        if let v = fx["returnMuted"] as? Bool { reverb.returnMuted = v; echo.returnMuted = v }
        let serial = reverbOn && delayOn
        if serial {
            echo.toReverb = true
            echo.toReverbDb = 0
            echo.returnDb = -90
        }
        if let r = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(reverb.clamped())) { top["reverb"] = r }
        if let e = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(echo.clamped())) { top["echo"] = e }

        let toReverb = !serial && (reverbOn || !delayOn), toEcho = delayOn || !reverbOn
        channels = channels.map { stored in
            guard var ch = stored as? [String: Any], var sends = ch["sends"] as? [String: Any] else { return stored }
            let db = sends.removeValue(forKey: "fxDb")
            let pre = sends.removeValue(forKey: "fxPre")
            if db != nil {
                sends["revDb"] = toReverb ? db : Float(-90)
                sends["echoDb"] = toEcho ? db : Float(-90)
            }
            if let pre {
                sends["revPre"] = pre
                sends["echoPre"] = pre
            }
            ch["sends"] = sends
            return ch
        }
    }

    private static func number(_ v: Any?) -> Float? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.floatValue
    }
}
