import Foundation

/// One-time copy of the saved settings (UserDefaults) from the pre-rename bundle identifier.
/// The app is not sandboxed, so the old preferences domain is readable by the new bundle.
public enum DefaultsMigration {
    /// The bundle identifier before the rename to MuzicBox.
    public static let oldBundleID = "local.livemic.LiveMic"
    /// Set in the target defaults once a migration has run.
    public static let markerKey = "migration.fromLiveMic.done"

    /// Copies every key of `oldDomain` that is absent in `defaults`, then sets `markerKey`.
    /// - Existing values are never overwritten.
    /// - Does nothing once the marker is set.
    /// - Does nothing (and sets no marker) when `oldDomain` is nil or empty, so a later launch can still migrate.
    /// - Returns the number of keys copied.
    @discardableResult
    public static func migrate(oldDomain: [String: Any]?, into defaults: UserDefaults, markerKey: String = DefaultsMigration.markerKey) -> Int {
        guard !defaults.bool(forKey: markerKey) else { return 0 }
        guard let oldDomain, !oldDomain.isEmpty else { return 0 }
        var copied = 0
        for (key, value) in oldDomain where key != markerKey && defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
            copied += 1
        }
        defaults.set(true, forKey: markerKey)
        return copied
    }

    /// Reads the old app's preferences domain and migrates it into the standard defaults.
    /// Call once at launch, before anything reads a default.
    @discardableResult
    public static func migrateFromOldBundle(into defaults: UserDefaults = .standard) -> Int {
        migrate(oldDomain: defaults.persistentDomain(forName: oldBundleID), into: defaults)
    }
}
