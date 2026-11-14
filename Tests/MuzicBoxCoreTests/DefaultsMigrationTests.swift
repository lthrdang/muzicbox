import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct DefaultsMigrationTests {
    /// A throwaway defaults suite, removed again when `body` returns.
    private func withDefaults(_ body: (UserDefaults) -> Void) {
        let name = "muzicbox-test-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }

    private let marker = "migration.fromLiveMic.done"

    @Test func markerKeyIsStable() {
        #expect(DefaultsMigration.markerKey == "migration.fromLiveMic.done")
        #expect(DefaultsMigration.oldBundleID == "local.livemic.LiveMic")
    }

    @Test func copiesAbsentKeysAndSetsMarker() {
        withDefaults { d in
            let old: [String: Any] = ["app.source": "all", "layout.consoleFraction": 0.6, "mic.enabled": false]
            let n = DefaultsMigration.migrate(oldDomain: old, into: d, markerKey: marker)
            #expect(n == 3)
            #expect(d.string(forKey: "app.source") == "all")
            #expect(d.double(forKey: "layout.consoleFraction") == 0.6)
            #expect(d.object(forKey: "mic.enabled") != nil && d.bool(forKey: "mic.enabled") == false)
            #expect(d.bool(forKey: marker))
        }
    }

    @Test func neverOverwritesExistingKeys() {
        withDefaults { d in
            d.set("mine", forKey: "app.source")
            let n = DefaultsMigration.migrate(oldDomain: ["app.source": "old", "sub.deviceUID": "uid"], into: d, markerKey: marker)
            #expect(n == 1)
            #expect(d.string(forKey: "app.source") == "mine")
            #expect(d.string(forKey: "sub.deviceUID") == "uid")
        }
    }

    @Test func runsOnlyOnce() {
        withDefaults { d in
            DefaultsMigration.migrate(oldDomain: ["a": 1], into: d, markerKey: marker)
            d.removeObject(forKey: "a")
            let n = DefaultsMigration.migrate(oldDomain: ["a": 1, "b": 2], into: d, markerKey: marker)
            #expect(n == 0)
            #expect(d.object(forKey: "a") == nil)
            #expect(d.object(forKey: "b") == nil)
        }
    }

    @Test func nilOrEmptyOldDomainIsNoOp() {
        withDefaults { d in
            #expect(DefaultsMigration.migrate(oldDomain: nil, into: d, markerKey: marker) == 0)
            #expect(DefaultsMigration.migrate(oldDomain: [:], into: d, markerKey: marker) == 0)
            #expect(d.object(forKey: marker) == nil, "no marker, so a later launch can still migrate")
            // The old domain showing up later is still migrated.
            #expect(DefaultsMigration.migrate(oldDomain: ["a": 1], into: d, markerKey: marker) == 1)
            #expect(d.bool(forKey: marker))
        }
    }
}
