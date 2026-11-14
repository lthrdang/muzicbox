import Foundation

/// 4-band parametric EQ laid out like the channel/bus EQ of Yamaha's digital consoles (CL/QL/Rivage, TF):
/// LOW / LOW-MID / HIGH-MID / HIGH, defaults 125 Hz / 1 kHz / 4 kHz / 10 kHz, frequency 20 Hz–20 kHz on the
/// 1/12-octave grid (ISO R40 preferred numbers, as shown on those consoles), gain ±18 dB in 0.1 dB steps,
/// Q 0.10–16. LOW can be a low shelf, a peak or a high-pass; HIGH a high shelf, a peak or a low-pass.
public struct PEQ: Codable, Equatable, Sendable {
    public enum BandType: String, Codable, CaseIterable, Sendable {
        case lowShelf, peak, highShelf, highPass, lowPass

        public var label: String {
            switch self {
            case .lowShelf, .highShelf: return "SHELF"
            case .peak: return "PEAK"
            case .highPass: return "HPF"
            case .lowPass: return "LPF"
            }
        }
    }

    public struct Band: Codable, Equatable, Sendable {
        public var type: BandType
        public var frequency: Float
        public var gainDb: Float
        public var q: Float

        public init(type: BandType, frequency: Float, gainDb: Float = 0, q: Float = 0.7) {
            self.type = type
            self.frequency = frequency
            self.gainDb = gainDb
            self.q = q
        }

        /// Gain has no meaning for the pass filters.
        public var usesGain: Bool { type != .highPass && type != .lowPass }
        /// Shelves have a fixed slope.
        public var usesQ: Bool { type == .peak }
    }

    public var enabled = true
    public var low = Band(type: .lowShelf, frequency: 125)
    public var lowMid = Band(type: .peak, frequency: 1000)
    public var highMid = Band(type: .peak, frequency: 4000)
    public var high = Band(type: .highShelf, frequency: 10_000)

    public init() {}

    public static let gainRange: ClosedRange<Float> = -18...18
    public static let qRange: ClosedRange<Float> = 0.1...16
    public static let frequencyRange: ClosedRange<Float> = 20...20_000
    public static let bandNames = ["LOW", "LOW-MID", "HIGH-MID", "HIGH"]
    public static let bandKeys: [WritableKeyPath<PEQ, Band>] = [\.low, \.lowMid, \.highMid, \.high]
    /// Allowed types per band (index 0 = LOW … 3 = HIGH).
    public static func types(forBand i: Int) -> [BandType] {
        switch i {
        case 0: return [.lowShelf, .peak, .highPass]
        case 3: return [.highShelf, .peak, .lowPass]
        default: return [.peak]
        }
    }

    public var bands: [Band] { Self.bandKeys.map { self[keyPath: $0] } }
    public var isFlat: Bool { bands.allSatisfy { !$0.usesGain || $0.gainDb == 0 } && low.type != .highPass && high.type != .lowPass }

    // MARK: - 1/12-octave frequency grid

    /// ISO R40 preferred numbers (one decade, 1/12 octave apart to within 0.03 %).
    static let r40: [Float] = [1.00, 1.06, 1.12, 1.18, 1.25, 1.32, 1.40, 1.50, 1.60, 1.70, 1.80, 1.90,
                               2.00, 2.12, 2.24, 2.36, 2.50, 2.65, 2.80, 3.00, 3.15, 3.35, 3.55, 3.75,
                               4.00, 4.25, 4.50, 4.75, 5.00, 5.30, 5.60, 6.00, 6.30, 6.70, 7.10, 7.50,
                               8.00, 8.50, 9.00, 9.50]

    /// Every grid frequency from 20 Hz to 20 kHz.
    public static let gridFrequencies: [Float] = {
        var out: [Float] = []
        for decade in [10.0, 100.0, 1000.0, 10_000.0] as [Float] {
            for m in r40 {
                let f = (m * decade * 100).rounded() / 100
                if f >= 20 && f <= 20_000 { out.append(f) }
            }
        }
        if out.last != 20_000 { out.append(20_000) }
        return out
    }()

    /// Nearest grid frequency (in octaves).
    public static func snapFrequency(_ f: Float) -> Float {
        guard f.isFinite, f > 0 else { return 1000 }
        let target = log2(min(frequencyRange.upperBound, max(frequencyRange.lowerBound, f)))
        return gridFrequencies.min { abs(log2($0) - target) < abs(log2($1) - target) } ?? f
    }

    /// Next/previous grid step (for fine ±1 nudges).
    public static func stepFrequency(_ f: Float, by steps: Int) -> Float {
        let s = snapFrequency(f)
        guard let i = gridFrequencies.firstIndex(of: s) else { return s }
        return gridFrequencies[min(gridFrequencies.count - 1, max(0, i + steps))]
    }

    // MARK: - Validation

    public func clamped() -> PEQ {
        var e = self
        for (i, k) in Self.bandKeys.enumerated() {
            var b = e[keyPath: k]
            if !Self.types(forBand: i).contains(b.type) { b.type = Self.types(forBand: i)[0] }
            b.frequency = Self.snapFrequency(b.frequency)
            b.gainDb = b.gainDb.isFinite ? (min(Self.gainRange.upperBound, max(Self.gainRange.lowerBound, b.gainDb)) * 10).rounded() / 10 : 0
            b.q = b.q.isFinite ? min(Self.qRange.upperBound, max(Self.qRange.lowerBound, b.q)) : 0.7
            e[keyPath: k] = b
        }
        return e
    }

    // MARK: - Conversions

    /// Q → bandwidth in octaves (for AVAudioUnitEQ's parametric bands).
    public static func octaves(fromQ q: Float) -> Float {
        let q = max(0.05, q)
        return 2 * asinh(1 / (2 * q)) / log(2)
    }

    public static func q(fromOctaves bw: Float) -> Float {
        let p = pow(2, max(0.01, bw))
        return sqrt(p) / (p - 1)
    }

    /// Converts the 3-band EQ of the old app ≤ this version (low shelf, mid peak with bandwidth in octaves,
    /// high shelf) — used when an old preset is loaded.
    public static func migrated(from old: ChainSettings.EQ) -> PEQ {
        var e = PEQ()
        e.enabled = old.enabled
        e.low = Band(type: .lowShelf, frequency: snapFrequency(old.lowFrequency), gainDb: old.lowGainDb)
        let mid = Band(type: .peak, frequency: snapFrequency(old.midFrequency), gainDb: old.midGainDb,
                       q: (q(fromOctaves: old.midBandwidth) * 100).rounded() / 100)
        if old.midFrequency < 1500 { e.lowMid = mid } else { e.highMid = mid }
        e.high = Band(type: .highShelf, frequency: snapFrequency(old.highFrequency), gainDb: old.highGainDb)
        return e.clamped()
    }

    /// Old-format JSON object → new-format JSON object (nil if `obj` isn't the old format).
    static func migrateJSON(_ obj: Any) -> Any? {
        guard let d = obj as? [String: Any], d["lowFrequency"] != nil || d["midBandwidth"] != nil,
              let data = try? JSONSerialization.data(withJSONObject: ChainSettings.merge(
                  (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(ChainSettings.EQ()))) ?? [:], d)),
              let old = try? JSONDecoder().decode(ChainSettings.EQ.self, from: data),
              let new = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(migrated(from: old))) else { return nil }
        return new
    }

    /// Partial update (unknown keys and wrong types ignored), then clamped.
    public func applying(patch: [String: Any]) throws -> PEQ {
        let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))
        let merged = ChainSettings.merge(base, patch)
        return try JSONDecoder().decode(PEQ.self, from: JSONSerialization.data(withJSONObject: merged)).clamped()
    }

    public static func decodeLenient(_ data: Data) -> PEQ? {
        guard let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return try? PEQ().applying(patch: stored)
    }
}
