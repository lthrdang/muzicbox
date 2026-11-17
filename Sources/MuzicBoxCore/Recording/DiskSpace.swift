import Foundation

/// Free space on the recording destination and how long a take can still run.
public enum DiskSpace {
    /// Below this many free bytes a take should be finalized. Nothing here polls it; the recording
    /// session is meant to check it before start and every ~5 s.
    public static let minimumFreeBytes: Int64 = 500_000_000

    /// Default destination: `~/Music/MuzicBox/` (not created here).
    public static var defaultDestination: URL {
        let fm = FileManager.default
        let music = fm.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Music", isDirectory: true)
        return music.appendingPathComponent("MuzicBox", isDirectory: true)
    }

    /// Free bytes on the volume holding `url`, as `volumeAvailableCapacityForImportantUsage`
    /// (falls back to `volumeAvailableCapacity`). A path that does not exist yet is resolved
    /// through its nearest existing parent. `nil` when the volume cannot be queried.
    public static func availableBytes(at url: URL) -> Int64? {
        let fm = FileManager.default
        var probe = url.standardizedFileURL
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { return nil }
            probe = parent
        }
        guard let values = try? probe.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ]) else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let plain = values.volumeAvailableCapacity { return Int64(plain) }
        return values.volumeAvailableCapacityForImportantUsage
    }

    /// Seconds of recording left with `freeBytes` free, writing `bytesPerSecond` in total (all
    /// files of the take), keeping `reserveBytes` untouched. `nil` when nothing is being written.
    public static func remainingSeconds(freeBytes: Int64, bytesPerSecond: Double,
                                        reserveBytes: Int64 = minimumFreeBytes) -> Double? {
        guard bytesPerSecond > 0, bytesPerSecond.isFinite else { return nil }
        return Double(max(0, freeBytes - reserveBytes)) / bytesPerSecond
    }
}
