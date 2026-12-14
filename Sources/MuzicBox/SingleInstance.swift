import AppKit

/// Two copies would both open the mic, tap apps, listen to the volume keys and serve the remote.
/// The later copy hands over to the one already running and quits.
enum SingleInstance {
    struct Copy: Equatable {
        let pid: pid_t
        let launched: Date?
    }

    static func earlierCopy(me: Copy, others: [Copy]) -> Copy? {
        others.filter { $0.pid != me.pid && startedBefore($0, me) }
            .min { startedBefore($0, $1) }
    }

    private static func startedBefore(_ a: Copy, _ b: Copy) -> Bool {
        switch (a.launched, b.launched) {
        case let (x?, y?) where x != y: return x < y
        default: return a.pid < b.pid
        }
    }

    static func handOverIfAlreadyRunning() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let me = NSRunningApplication.current
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        let copies = others.map { Copy(pid: $0.processIdentifier, launched: $0.launchDate) }
        guard let earlier = earlierCopy(me: Copy(pid: me.processIdentifier, launched: me.launchDate), others: copies),
              let app = others.first(where: { $0.processIdentifier == earlier.pid }) else { return }
        print("MuzicBox is already running (pid \(earlier.pid)) — handing over and quitting")
        if let url = app.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in exit(0) }
            RunLoop.main.run(until: Date().addingTimeInterval(3))
        } else {
            app.activate()
        }
        exit(0)
    }
}
