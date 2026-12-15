import AppKit
import MuzicBoxCore

/// Entry point.
/// - `MuzicBox --list-devices` prints the Core Audio device list and exits (no UI, no mic access).
/// - `MuzicBox --selftest [s]` runs the engine headless and muted (see SelfTest.swift).
@main
enum MuzicBoxMain {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--list-devices") {
            print(DeviceManager.describe(DeviceManager.fetchDevices()))
            return
        }
        if !args.contains("--snapshot") && !args.contains("--selftest") {
            SingleInstance.handOverIfAlreadyRunning()
        }
        // Before anything reads a saved setting: bring over the settings of the pre-rename bundle ID (once).
        DefaultsMigration.migrateFromOldBundle()
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            MainActor.assumeIsolated { Snapshot.run(directory: args[i + 1]) }
            return
        }
        if args.contains("--selftest") {
            MainActor.assumeIsolated { SelfTest.run(arguments: args) }
        }
        MuzicBoxApp.main()
    }
}
