import Foundation

/// Every user-facing processing parameter of the chain, in the order of the signal path.
/// This is exactly what a preset stores. Master volume and mute are deliberately NOT part of it:
/// loading a preset must never make the speakers louder.
public struct ChainSettings: Codable, Equatable, Sendable {
    public var inputGainDb: Float = 0
    public var highPass = HighPass()
    public var gate = Gate()
    public var preampComp = PreampComp()
    public var feedback = Feedback()
    /// Fixed notches learned by "Ring out". Stored with the preset.
    public var notches: [FixedNotch] = []
    public var autotune = AutoTune()
    /// Mic channel EQ: 4-band PEQ (Yamaha-style).
    public var eq = PEQ()
    public var compressor = Compressor()
    public var delay = Delay()
    public var reverb = Reverb()
    public var limiter = Limiter()
    /// CH 2 (audio of other apps): trim + its own 3-band EQ. Its fader/mute and source are not in presets.
    public var appChannel = AppChannel()

    public init() {}

    public struct HighPass: Codable, Equatable, Sendable {
        public var enabled = true
        public var frequency: Float = 100         // 60…200 Hz
    }

    public struct Gate: Codable, Equatable, Sendable {
        public var enabled = false
        public var thresholdDb: Float = -55       // opens above this level
        public var rangeDb: Float = -30           // attenuation when closed
        public var releaseMs: Float = 200
    }

    /// One-knob compressor of the mic preamp (after HPF and gate, before everything else).
    public struct PreampComp: Codable, Equatable, Sendable {
        public var enabled = false
        /// 0…100 %: sets threshold, ratio and automatic make-up together.
        public var amountPercent: Float = 40
        /// false = opto (smooth, program-dependent release), true = fast (catches plosives/shouts).
        public var fast = false
        /// Trim after the automatic make-up, −12…+12 dB.
        public var outputDb: Float = 0
    }

    public struct AppChannel: Codable, Equatable, Sendable {
        public var trimDb: Float = 0                 // −20…+12
        public var eq = EQ()
    }

    public struct FixedNotch: Codable, Equatable, Sendable {
        public var frequency: Float
        public var depthDb: Float
        public var q: Float

        public init(frequency: Float, depthDb: Float, q: Float) {
            self.frequency = frequency
            self.depthDb = depthDb
            self.q = q
        }
    }

    /// Feedback suppressor detection + notch parameters.
    public struct Feedback: Codable, Equatable, Sendable {
        public var enabled = true
        /// Peak must stand this far above the surrounding spectrum.
        public var paprDb: Float = 15
        /// …continuously for this long.
        public var persistenceMs: Float = 300
        /// …with its frequency moving less than this (voice vibrato moves more).
        public var stabilityHz: Float = 4
        /// Reject peaks that sit in a harmonic series (singing/speech).
        public var rejectHarmonics = true
        /// Ignore peaks quieter than this (dBFS).
        public var minLevelDb: Float = -60
        public var q: Float = 30
        public var stepDb: Float = 3
        public var maxDepthDb: Float = 18
        /// Live notches start releasing after this long without feedback.
        public var liveReleaseSeconds: Float = 15
        /// Ring out may create at most this many fixed notches; the remaining slots (of 12) stay
        /// available for live suppression during use.
        public var maxFixedNotches: Int = 8

        public init() {}
    }

    public struct AutoTune: Codable, Equatable, Sendable {
        public var enabled = false
        /// 0 = C … 11 = B
        public var key = 0
        public var scale: TuneScale = .chromatic
        /// 0 = instant ("robot" effect); 20–80 = noticeable but natural; 100+ = gentle.
        public var retuneMs: Float = 40
        /// Percentage of the correction applied.
        public var amountPercent: Float = 100
        /// Dry/wet blend of the time-aligned dry voice and the tuned voice: 100 = only the tuned voice
        /// (default), 0 = only the dry voice (still delayed by the tuner's latency while TUNE is on).
        /// The dry voice is delayed to match the tuner, so there is no comb filtering; values between
        /// 0 and 100 naturally sound doubled/chorus-like because two slightly different pitches overlap.
        public var mixPercent: Float = 100
        /// Hard tune for rap/speech: catches rougher voicing, holds the correction through consonants,
        /// and forces instant retune. May also tune breaths/noise, so it is off by default.
        public var hardTune = false
        /// Key and scale follow the detected key of the music (app-source channels). The engine writes
        /// `key` / `scale` on each new lock (`AutoKey.applying`); a pentatonic scale stays pentatonic.
        public var autoKey = false
    }

    /// Simple 3-band EQ (low shelf, mid peak, high shelf). Used by CH 2 (app audio); also the format of
    /// the mic EQ in presets saved before the 4-band PEQ.
    public struct EQ: Codable, Equatable, Sendable {
        public var enabled = true
        public var lowFrequency: Float = 150
        public var lowGainDb: Float = 0
        public var midFrequency: Float = 2500
        public var midGainDb: Float = 0
        public var midBandwidth: Float = 1.0      // octaves
        public var highFrequency: Float = 8000
        public var highGainDb: Float = 0
    }

    public struct Compressor: Codable, Equatable, Sendable {
        public var enabled = true
        /// `.muzicBox` = our zero-latency compressor (default); `.apple` = AU DynamicsProcessor (~5 ms look-ahead).
        public var type: CompressorType = .muzicBox
        public var thresholdDb: Float = -24       // −40…0
        public var ratio: Float = 3               // MuzicBox only, 1…20
        public var kneeDb: Float = 6              // MuzicBox only
        /// DynamicsProcessor "headroom" (Apple only): smaller = harder compression. 0.1…40 dB.
        public var headroomDb: Float = 10
        public var attackMs: Float = 10
        public var releaseMs: Float = 150
        public var makeupGainDb: Float = 3
    }

    public enum CompressorType: String, Codable, CaseIterable, Identifiable, Sendable {
        // The raw value stays "liveMic": it is stored in saved presets and sent by the web remote.
        case muzicBox = "liveMic", apple
        public var id: String { rawValue }
        public var label: String { self == .muzicBox ? "MuzicBox (0 ms)" : "Apple DynamicsProcessor" }
    }

    public struct Delay: Codable, Equatable, Sendable {
        public var enabled = false
        public var timeMs: Float = 180
        public var feedbackPercent: Float = 20    // 0…90
        public var lowPassCutoff: Float = 6000
        public var mixPercent: Float = 12
    }

    public struct Reverb: Codable, Equatable, Sendable {
        public var enabled = true
        public var preset: ReverbPreset = .smallRoom
        public var mixPercent: Float = 10
    }

    public struct Limiter: Codable, Equatable, Sendable {
        /// The limiter itself is always on (protects the speakers); only its timing is adjustable.
        /// Attack is also the limiter's look-ahead latency.
        public var attackMs: Float = 1
        public var releaseMs: Float = 25
    }
}

/// Mirrors AVAudioUnitReverbPreset with stable names for JSON.
public enum ReverbPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case smallRoom, mediumRoom, largeRoom, largeRoom2
    case mediumHall, mediumHall2, mediumHall3, largeHall, largeHall2
    case plate, mediumChamber, largeChamber, cathedral

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .smallRoom: return "Phòng nhỏ"
        case .mediumRoom: return "Phòng vừa"
        case .largeRoom: return "Phòng lớn"
        case .largeRoom2: return "Phòng lớn 2"
        case .mediumHall: return "Hội trường vừa"
        case .mediumHall2: return "Hội trường vừa 2"
        case .mediumHall3: return "Hội trường vừa 3"
        case .largeHall: return "Hội trường lớn"
        case .largeHall2: return "Hội trường lớn 2"
        case .plate: return "Plate"
        case .mediumChamber: return "Chamber vừa"
        case .largeChamber: return "Chamber lớn"
        case .cathedral: return "Nhà thờ"
        }
    }
}

// MARK: - Lenient JSON

extension ChainSettings {
    /// Decodes a preset written by any version of the app: keys missing from the JSON keep their
    /// defaults, unknown keys are ignored. (Plain `Codable` would reject a preset missing a field.)
    public static func decodeLenient(from data: Data) throws -> ChainSettings {
        let defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ChainSettings()))
        var stored = try JSONSerialization.jsonObject(with: data)
        // Presets from before the 4-band PEQ store the mic EQ as 3 bands: convert it.
        if var d = stored as? [String: Any], let old = d["eq"], let new = PEQ.migrateJSON(old) {
            d["eq"] = new
            stored = d
        }
        let merged = merge(defaults, stored)
        return try JSONDecoder().decode(ChainSettings.self, from: JSONSerialization.data(withJSONObject: merged))
    }

    /// Overlays `stored` onto `base` recursively, keeping only keys that exist in `base`.
    static func merge(_ base: Any, _ stored: Any) -> Any {
        guard let b = base as? [String: Any], let s = stored as? [String: Any] else {
            // Leaf or array: take the stored value if it has a compatible shape.
            if base is [Any] { return stored is [Any] ? stored : base }
            if base is [String: Any] { return base }
            if (base is NSNumber) != (stored is NSNumber) { return base }
            if (base is String) != (stored is String) { return base }
            return stored
        }
        var out = b
        for (key, value) in b {
            if let sv = s[key] { out[key] = merge(value, sv) }
        }
        return out
    }
}

public enum TuneScale: String, Codable, CaseIterable, Identifiable, Sendable {
    case chromatic, major, minor, majorPentatonic, minorPentatonic

    public var id: String { rawValue }

    /// Bit i = semitone i above the key is allowed.
    public var mask: Int32 {
        let steps: [Int]
        switch self {
        case .chromatic: steps = Array(0..<12)
        case .major: steps = [0, 2, 4, 5, 7, 9, 11]
        case .minor: steps = [0, 2, 3, 5, 7, 8, 10]
        case .majorPentatonic: steps = [0, 2, 4, 7, 9]
        case .minorPentatonic: steps = [0, 3, 5, 7, 10]
        }
        return steps.reduce(0) { $0 | (1 << $1) }
    }

    public var label: String {
        switch self {
        case .chromatic: return "Chromatic (mọi nốt)"
        case .major: return "Trưởng (major)"
        case .minor: return "Thứ (minor)"
        case .majorPentatonic: return "Ngũ cung trưởng"
        case .minorPentatonic: return "Ngũ cung thứ"
        }
    }

    public static let noteNames = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    public static func name(ofMidi m: Float) -> String {
        guard m >= 0 else { return "—" }
        let n = Int(m.rounded())
        return noteNames[((n % 12) + 12) % 12] + String(n / 12 - 1)
    }
}

/// Sub-out tuning. Belongs to the venue/system (not to a voice preset), so it is stored on its own.
public struct SubOutSettings: Codable, Equatable, Sendable {
    public var enabled = false
    /// What feeds the sub: the crossover from MAIN (default, the original behaviour) or the mixer's SUB
    /// aux bus (each channel's SUB send; the mains then stay full range).
    public var source: SubSource = .crossover
    /// Crossover: the sub gets everything below, the mains (optionally) everything above. 40…200 Hz.
    public var crossoverHz: Float = 90
    /// High-pass the main pair at the crossover (Linkwitz-Riley 24 dB/oct).
    public var mainHighPass = true
    /// Subsonic high-pass protecting the sub (24 dB/oct). 15…60 Hz.
    public var subsonicOn = true
    public var subsonicHz: Float = 30
    /// Polarity (0°/180°).
    public var invert = false
    /// Delay for time alignment with the mains, 0…20 ms.
    public var delayMs: Float = 0
    public var eq1 = Band(frequency: 50, gainDb: 0, q: 1.4)
    public var eq2 = Band(frequency: 80, gainDb: 0, q: 1.4)
    public var levelDb: Float = 0          // −90 (−∞)…+10
    public var muted = false

    public struct Band: Codable, Equatable, Sendable {
        public var frequency: Float          // 20…200 Hz
        public var gainDb: Float             // −12…+12
        public var q: Float                  // 0.5…8
    }

    public enum SubSource: String, Codable, CaseIterable, Sendable {
        case crossover, aux
        public var label: String { self == .crossover ? "Crossover từ MAIN" : "Aux (SUB send)" }
    }

    public init() {}

    public func clamped() -> SubOutSettings {
        func c(_ v: Float, _ r: ClosedRange<Float>) -> Float { v.isFinite ? min(r.upperBound, max(r.lowerBound, v)) : r.lowerBound }
        var s = self
        s.crossoverHz = c(s.crossoverHz, 40...200)
        s.subsonicHz = c(s.subsonicHz, 15...60)
        s.delayMs = c(s.delayMs, 0...20)
        s.levelDb = c(s.levelDb, -90...10)
        for k in [\SubOutSettings.eq1, \SubOutSettings.eq2] {
            s[keyPath: k].frequency = c(s[keyPath: k].frequency, 20...200)
            s[keyPath: k].gainDb = c(s[keyPath: k].gainDb, -12...12)
            s[keyPath: k].q = c(s[keyPath: k].q, 0.5...8)
        }
        return s
    }

    /// Decodes with defaults for missing keys (lenient, like presets).
    public static func decodeLenient(_ data: Data) -> SubOutSettings? {
        guard let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(SubOutSettings())),
              let stored = try? JSONSerialization.jsonObject(with: data),
              let merged = try? JSONSerialization.data(withJSONObject: ChainSettings.merge(base, stored)) else { return nil }
        return (try? JSONDecoder().decode(SubOutSettings.self, from: merged))?.clamped()
    }
}
