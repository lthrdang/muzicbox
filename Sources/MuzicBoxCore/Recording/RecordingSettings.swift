import CMuzicBoxDSP
import Foundation

public enum RecordingSource: Hashable, Sendable, Comparable {
    case mix
    /// 0-based strip index.
    case channel(Int)

    public init?(key: String) {
        let k = key.trimmingCharacters(in: .whitespaces).lowercased()
        if k == "mix" { self = .mix; return }
        guard k.hasPrefix("ch"), let n = Int(k.dropFirst(2)), (1...MixerSettings.channelCount).contains(n) else { return nil }
        self = .channel(n - 1)
    }

    public var key: String {
        switch self {
        case .mix: return "mix"
        case .channel(let i): return "ch\(i + 1)"
        }
    }

    public static func < (a: RecordingSource, b: RecordingSource) -> Bool { a.order < b.order }

    private var order: Int {
        switch self {
        case .mix: return -1
        case .channel(let i): return i
        }
    }

    /// Parses a comma-separated list such as `mix,ch1,ch2`; nil when any item is unknown.
    public static func list(_ text: String) -> [RecordingSource]? {
        let items = text.split(separator: ",").map { RecordingSource(key: String($0)) }
        guard !items.isEmpty, !items.contains(where: { $0 == nil }) else { return nil }
        return Array(Set(items.compactMap { $0 })).sorted()
    }
}

public enum RecordingTapMode: String, CaseIterable, Sendable {
    /// After the compressor, before pan, fader and mute.
    case processed
    /// Right after trim and polarity.
    case raw

    var ringTap: Int32 {
        switch self {
        case .processed: return Int32(MBRecTapProcessed.rawValue)
        case .raw: return Int32(MBRecTapRaw.rawValue)
        }
    }

    public var label: String {
        switch self {
        case .processed: return "Đã xử lý"
        case .raw: return "Thô"
        }
    }
}

extension RecordingFormat {
    /// The self-test spelling: `wav24`, `wavf32`, `m4a`.
    public init?(cliName: String) {
        switch cliName.lowercased() {
        case "wav24": self = .wav24
        case "wavf32", "wavfloat32": self = .wavFloat32
        case "m4a": self = .m4a
        default: return nil
        }
    }
}

public struct RecordingSettings: Equatable, Sendable {
    public var sources: [RecordingSource]
    public var tap: RecordingTapMode
    public var format: RecordingFormat
    public var destination: URL

    public init(sources: [RecordingSource] = [.mix], tap: RecordingTapMode = .processed,
                format: RecordingFormat = .default, destination: URL = DiskSpace.defaultDestination) {
        self.sources = Array(Set(sources)).sorted()
        self.tap = tap
        self.format = format
        self.destination = destination
    }

    public func contains(_ source: RecordingSource) -> Bool { sources.contains(source) }

    public mutating func set(_ source: RecordingSource, enabled: Bool) {
        var all = Set(sources)
        if enabled { all.insert(source) } else { all.remove(source) }
        sources = all.sorted()
    }
}

/// Plain `UserDefaults` values (the app is not sandboxed, so the destination is a path string).
public struct RecordingSettingsStore {
    static let sourcesKey = "rec.sources"
    static let tapKey = "rec.tap"
    static let formatKey = "rec.format"
    static let destinationKey = "rec.destination"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> RecordingSettings {
        var s = RecordingSettings()
        if let keys = defaults.stringArray(forKey: Self.sourcesKey) {
            s.sources = Array(Set(keys.compactMap(RecordingSource.init(key:)))).sorted()
        }
        if let t = defaults.string(forKey: Self.tapKey).flatMap(RecordingTapMode.init(rawValue:)) { s.tap = t }
        if let f = defaults.string(forKey: Self.formatKey).flatMap(RecordingFormat.init(rawValue:)) { s.format = f }
        if let path = defaults.string(forKey: Self.destinationKey), path.hasPrefix("/") {
            s.destination = URL(fileURLWithPath: path, isDirectory: true)
        }
        return s
    }

    public func save(_ s: RecordingSettings) {
        defaults.set(s.sources.map(\.key), forKey: Self.sourcesKey)
        defaults.set(s.tap.rawValue, forKey: Self.tapKey)
        defaults.set(s.format.rawValue, forKey: Self.formatKey)
        defaults.set(s.destination.path, forKey: Self.destinationKey)
    }
}
