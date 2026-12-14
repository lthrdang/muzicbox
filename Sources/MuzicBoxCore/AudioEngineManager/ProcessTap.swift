import AppKit
import CoreAudio
import Foundation

/// What the app channel (CH 2) listens to.
public enum AppInputSource: Equatable, Sendable, Codable {
    case off
    /// Every app except MuzicBox itself.
    case allApps
    /// One app, by bundle ID (survives the app quitting and relaunching).
    case app(bundleID: String, name: String)

    public var key: String {
        switch self {
        case .off: return "off"
        case .allApps: return "all"
        case .app(let id, _): return "bundle:" + id
        }
    }

    public var label: String {
        switch self {
        case .off: return "Tắt"
        case .allApps: return "Tất cả app"
        case .app(_, let name): return name
        }
    }

    /// Parses `key` (names are looked up among running apps, falling back to the bundle ID).
    public static func from(key: String, apps: [AudioApp]) -> AppInputSource? {
        switch key {
        case "off": return .off
        case "all": return .allApps
        default:
            guard key.hasPrefix("bundle:") else { return nil }
            let id = String(key.dropFirst(7))
            guard !id.isEmpty else { return nil }
            return .app(bundleID: id, name: apps.first { $0.bundleID == id }?.name ?? id)
        }
    }
}

/// A process Core Audio knows about (it has opened audio output at some point).
public struct AudioApp: Equatable, Identifiable, Sendable {
    public var bundleID: String
    public var name: String
    public var isPlaying: Bool
    public var id: String { bundleID }
}

/// A Core Audio process tap (macOS 14.2+): captures the output of other apps as an input stream,
/// with no virtual driver. It is added to MuzicBox's private aggregate device, so its channels arrive
/// in the same IO cycle as the mic, on the same clock (drift-compensated).
public final class ProcessTap {
    public let id: AudioObjectID
    public let uid: String
    public let source: AppInputSource
    /// Bundle IDs left out of an all-apps tap.
    public let excluded: Set<String>

    public struct Failure: LocalizedError {
        public let errorDescription: String?
    }

    private init(id: AudioObjectID, uid: String, source: AppInputSource, excluded: Set<String>) {
        self.id = id
        self.uid = uid
        self.source = source
        self.excluded = excluded
    }

    /// Creates a private stereo tap. The tapped app's own output is muted for as long as the tap exists
    /// (not only while it is read), so the app never bursts out of the default output while the engine
    /// restarts (device change, source change, MIC ON/OFF) — the tap is kept across those restarts.
    /// `excludingBundleIDs` (all-apps tap only): apps another channel taps on its own, so they are not
    /// heard twice (once on their channel, once in "all apps").
    public static func create(_ source: AppInputSource, excludingBundleIDs: Set<String> = []) throws -> ProcessTap {
        let desc = CATapDescription()
        desc.name = "MuzicBox app input"
        desc.isPrivate = true
        desc.isMixdown = true
        desc.isMono = false
        desc.muteBehavior = .muted
        switch source {
        case .off:
            throw Failure(errorDescription: "Không có nguồn app.")
        case .allApps:
            desc.isExclusive = true
            // Leave out MuzicBox itself (and any other MuzicBox instance) so it never taps its own output.
            let own = Bundle.main.bundleIdentifier
            var excluded = Set(processObjects().filter { obj in
                guard let bid = bundleIDOf(obj) else { return false }
                return bid == own || excludingBundleIDs.contains(bid)
            })
            if let me = processObject(pid: getpid()) { excluded.insert(me) }
            desc.__processes = excluded.map { NSNumber(value: $0) }
        case .app(let bundleID, _):
            desc.isExclusive = false
            if #available(macOS 26.0, *) {
                // By bundle ID: the tap follows the app across quit/relaunch.
                desc.bundleIDs = [bundleID]
                desc.isProcessRestoreEnabled = true
                desc.__processes = []
            } else {
                let objs = processObjects().filter { bundleIDOf($0) == bundleID }
                guard !objs.isEmpty else { throw Failure(errorDescription: "App \(bundleID) chưa chạy.") }
                desc.__processes = objs.map { NSNumber(value: $0) }
            }
        }
        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(desc, &tapID)
        guard status == noErr, tapID != kAudioObjectUnknown else {
            throw Failure(errorDescription: "Không tạo được tap âm thanh app (OSStatus \(status) '\(CA.fourCC(UInt32(bitPattern: status)))').")
        }
        return ProcessTap(id: tapID, uid: desc.uuid.uuidString, source: source, excluded: source == .allApps ? excludingBundleIDs : [])
    }

    public func destroy() {
        AudioHardwareDestroyProcessTap(id)
    }

    /// Channels the tap delivers (kAudioTapPropertyFormat), nil if unreadable.
    public var channelCount: Int? {
        CA.get(id, CA.address(kAudioTapPropertyFormat), as: AudioStreamBasicDescription.self).map { Int($0.mChannelsPerFrame) }
    }

    // MARK: - Processes

    static func processObject(pid: pid_t) -> AudioObjectID? {
        var address = CA.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var p = pid
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &p, &size, &obj)
        return status == noErr && obj != kAudioObjectUnknown ? obj : nil
    }

    static func processObjects() -> [AudioObjectID] {
        CA.getArray(AudioObjectID(kAudioObjectSystemObject), CA.address(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID.self)
    }

    /// Taps that exist right now (private ones only show up in the process that made them).
    public static func ownTapCount() -> Int {
        CA.getArray(AudioObjectID(kAudioObjectSystemObject), CA.address(kAudioHardwarePropertyTapList), of: AudioObjectID.self).count
    }

    /// kAudioProcessPropertyIsRunningInput of THIS process: whether MuzicBox itself does input IO on any
    /// device. Unlike the device's IsRunningSomewhere it ignores other apps using the mic (MIC OFF check).
    public static func ownProcessIsRunningInput() -> Bool? {
        guard let obj = processObject(pid: getpid()) else { return nil }
        return CA.get(obj, CA.address(kAudioProcessPropertyIsRunningInput), as: UInt32.self).map { $0 != 0 }
    }

    /// Processes doing input IO right now (bundle ID, or pid when there is none) — for the debug log.
    public static func processesRunningInput() -> [String] {
        processObjects().compactMap { obj in
            guard (CA.get(obj, CA.address(kAudioProcessPropertyIsRunningInput), as: UInt32.self) ?? 0) != 0 else { return nil }
            return bundleIDOf(obj) ?? "pid \(CA.get(obj, CA.address(kAudioProcessPropertyPID), as: pid_t.self) ?? 0)"
        }
    }

    static func bundleIDOf(_ obj: AudioObjectID) -> String? {
        let s = CA.getString(obj, CA.address(kAudioProcessPropertyBundleID))
        return (s?.isEmpty ?? true) ? nil : s
    }

    /// Apps Core Audio knows about, playing ones first. MuzicBox itself is left out.
    public static func audioApps() -> [AudioApp] {
        let own = Bundle.main.bundleIdentifier
        var byID: [String: AudioApp] = [:]
        for obj in processObjects() {
            guard let bid = bundleIDOf(obj), bid != own else { continue }
            let pid = CA.get(obj, CA.address(kAudioProcessPropertyPID), as: pid_t.self) ?? 0
            let playing = (CA.get(obj, CA.address(kAudioProcessPropertyIsRunningOutput), as: UInt32.self) ?? 0) != 0
            // Hide system daemons: keep apps with a Dock icon, known browser helpers, or anything playing now.
            let regular = pid > 0 && NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
            guard playing || regular || knownNames[bid] != nil else { continue }
            let name = displayName(bundleID: bid, pid: pid)
            if var existing = byID[bid] {
                existing.isPlaying = existing.isPlaying || playing
                byID[bid] = existing
            } else {
                byID[bid] = AudioApp(bundleID: bid, name: name, isPlaying: playing)
            }
        }
        return byID.values.sorted {
            $0.isPlaying != $1.isPlaying ? $0.isPlaying : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Browsers play audio from helper processes; name them after the browser.
    static let knownNames: [String: String] = [
            "com.apple.WebKit.GPU": "Safari / WebKit",
            "com.apple.WebKit.WebContent": "Safari / WebKit",
            "com.google.Chrome.helper": "Google Chrome",
            "com.google.Chrome.helper.renderer": "Google Chrome",
            "com.microsoft.edgemac.helper": "Microsoft Edge",
            "org.mozilla.firefox": "Firefox",
            "com.spotify.client": "Spotify",
            "com.apple.Music": "Nhạc (Apple Music)",
    ]

    static func displayName(bundleID: String, pid: pid_t) -> String {
        if let n = knownNames[bundleID] { return n }
        if pid > 0, let app = NSRunningApplication(processIdentifier: pid), let n = app.localizedName { return n }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }
}
