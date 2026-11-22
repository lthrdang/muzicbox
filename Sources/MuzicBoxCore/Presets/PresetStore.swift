import Foundation
import Observation

public struct Preset: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    /// 1 = old single-channel body (`ChainSettings`), 2 = mixer scene. Informational: the body's shape
    /// decides how it is read (`MixerSettings.decodeLenient`).
    public var version: Int = MixerSettings.currentVersion
    /// The scene. Stored under the JSON key "settings", like the old single-channel body.
    public var mixer: MixerSettings
    public var isBuiltIn: Bool { PresetStore.builtInNames.contains(name) }
    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, version
        case mixer = "settings"
    }

    public init(name: String, mixer: MixerSettings) {
        self.name = name
        self.mixer = mixer
    }

    /// An old single-channel preset, migrated (`MixerSettings.init(migrating:)`).
    public init(name: String, legacy: ChainSettings) {
        self.init(name: name, mixer: MixerSettings(migrating: legacy))
    }
}

/// Built-in presets (read-only, in code) + user presets as JSON files in
/// ~/Library/Application Support/MuzicBox/Presets/<name>.json
@Observable
public final class PresetStore {
    public private(set) var userPresets: [Preset] = []
    public private(set) var lastError: String?
    public let directory: URL

    public var all: [Preset] { Self.builtIns + userPresets }

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            Self.migrateLegacyFolder(in: support)
            self.directory = support.appendingPathComponent("MuzicBox/Presets", isDirectory: true)
        }
        reload()
    }

    /// One-time migration from the pre-rename "LiveMic" folder. Runs synchronously (never on the audio
    /// thread). Only acts when the old folder exists and the new one does not; never deletes data
    /// when both exist.
    static func migrateLegacyFolder(in support: URL) {
        let fm = FileManager.default
        let old = support.appendingPathComponent("LiveMic", isDirectory: true)
        let new = support.appendingPathComponent("MuzicBox", isDirectory: true)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return }
        do {
            try fm.moveItem(at: old, to: new)
        } catch {
            // Fallback: copy (leaves the old folder untouched).
            try? fm.copyItem(at: old, to: new)
        }
    }

    public func preset(named name: String) -> Preset? { all.first { $0.name == name } }

    public func reload() {
        lastError = nil
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var loaded: [Preset] = []
        for url in files where url.pathExtension.lowercased() == "json" {
            do {
                loaded.append(try Self.read(url))
            } catch {
                lastError = "Không đọc được \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
        userPresets = loaded
            .filter { !Self.builtInNames.contains($0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Saves (or overwrites) a user preset. Built-in names are reserved.
    @discardableResult
    public func save(name rawName: String, mixer: MixerSettings) throws -> Preset {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError("Tên preset trống.") }
        guard !Self.builtInNames.contains(name) else {
            throw StoreError("“\(name)” là preset có sẵn — hãy đặt tên khác.")
        }
        let preset = Preset(name: name, mixer: mixer)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(preset).write(to: url(for: name), options: .atomic)
        reload()
        return preset
    }

    public func delete(name: String) throws {
        guard !Self.builtInNames.contains(name) else { throw StoreError("Không xoá được preset có sẵn.") }
        try FileManager.default.removeItem(at: url(for: name))
        reload()
    }

    /// Imports a preset JSON from anywhere (copied into the presets folder).
    @discardableResult
    public func importFile(_ source: URL) throws -> Preset {
        var p = try Self.read(source)
        if Self.builtInNames.contains(p.name) { p.name += " (nhập)" }
        return try save(name: p.name, mixer: p.mixer)
    }

    public func url(for name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return directory.appendingPathComponent(safe).appendingPathExtension("json")
    }

    static func read(_ url: URL) throws -> Preset {
        let data = try Data(contentsOf: url)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StoreError("Không phải JSON object.")
        }
        let name = (obj["name"] as? String) ?? url.deletingPathExtension().lastPathComponent
        let settingsObj = obj["settings"] ?? [String: Any]()
        // Old files hold a single-channel body: decodeLenient detects and migrates it.
        let mixer = try MixerSettings.decodeLenient(from: JSONSerialization.data(withJSONObject: settingsObj))
        var p = Preset(name: name, mixer: mixer)
        p.version = (obj["version"] as? Int) ?? 1
        return p
    }

    public struct StoreError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    // MARK: - Built-ins
    //
    // Defined as the old single-channel chains and migrated like any old preset, so a built-in sounds
    // the same as the version the user knew (CH 1 chain, FX bus + CH 1 FX send from the old mixes).

    public static let defaultPresetName = "Nói"
    public static var builtInNames: Set<String> { Set(builtIns.map(\.name)) }

    public static let builtIns: [Preset] = [simple, speech, karaoke, ballad]

    public static let simplePresetName = "Phổ thông"

    static var simple: Preset { Preset(name: simplePresetName, mixer: simpleScene) }

    /// Every processor and effect off, flat EQ on, no aux sends, reverb and echo returns muted.
    public static var simpleScene: MixerSettings {
        var m = MixerSettings()
        m.channels = m.channels.map { old in
            var ch = ChannelSettings()
            ch.name = old.name
            return ch
        }
        m.echo.enabled = false
        m.reverb.enabled = false
        m.echo.returnMuted = true
        m.reverb.returnMuted = true
        return m
    }

    static var speech: Preset { Preset(name: "Nói", legacy: speechChain) }

    /// The single-channel chain this built-in was defined as.
    static var speechChain: ChainSettings {
        var s = ChainSettings()
        s.highPass = .init(enabled: true, frequency: 110)
        s.gate = .init(enabled: true, thresholdDb: -55, rangeDb: -25, releaseMs: 250)
        s.eq = PEQ.migrated(from: .init(enabled: true, lowFrequency: 180, lowGainDb: -2, midFrequency: 3000, midGainDb: 2,
                                        midBandwidth: 1.2, highFrequency: 9000, highGainDb: 1.5))
        s.compressor = .init(enabled: true, type: .muzicBox, thresholdDb: -26, ratio: 3.5, kneeDb: 6, headroomDb: 8, attackMs: 8, releaseMs: 150, makeupGainDb: 4)
        s.delay.enabled = false
        s.reverb = .init(enabled: true, preset: .smallRoom, mixPercent: 6)
        return s
    }

    static var karaoke: Preset { Preset(name: "Karaoke", legacy: karaokeChain) }

    /// The single-channel chain this built-in was defined as.
    static var karaokeChain: ChainSettings {
        var s = ChainSettings()
        s.highPass = .init(enabled: true, frequency: 90)
        s.gate.enabled = false
        s.eq = PEQ.migrated(from: .init(enabled: true, lowFrequency: 150, lowGainDb: 0, midFrequency: 2500, midGainDb: 1.5,
                                        midBandwidth: 1.0, highFrequency: 10000, highGainDb: 3))
        s.compressor = .init(enabled: true, type: .muzicBox, thresholdDb: -20, ratio: 3, kneeDb: 8, headroomDb: 8, attackMs: 10, releaseMs: 200, makeupGainDb: 3)
        s.delay = .init(enabled: true, timeMs: 180, feedbackPercent: 20, lowPassCutoff: 6000, mixPercent: 10)
        s.reverb = .init(enabled: true, preset: .mediumHall, mixPercent: 20)
        return s
    }

    static var ballad: Preset { Preset(name: "Ballad nhiều reverb", legacy: balladChain) }

    /// The single-channel chain this built-in was defined as.
    static var balladChain: ChainSettings {
        var s = ChainSettings()
        s.highPass = .init(enabled: true, frequency: 90)
        s.gate.enabled = false
        s.eq = PEQ.migrated(from: .init(enabled: true, lowFrequency: 120, lowGainDb: 1, midFrequency: 3000, midGainDb: 1,
                                        midBandwidth: 1.2, highFrequency: 10000, highGainDb: 4))
        s.compressor = .init(enabled: true, type: .muzicBox, thresholdDb: -22, ratio: 2.5, kneeDb: 10, headroomDb: 6, attackMs: 12, releaseMs: 250, makeupGainDb: 3)
        s.delay = .init(enabled: true, timeMs: 320, feedbackPercent: 28, lowPassCutoff: 5000, mixPercent: 14)
        s.reverb = .init(enabled: true, preset: .largeHall2, mixPercent: 35)
        return s
    }
}
