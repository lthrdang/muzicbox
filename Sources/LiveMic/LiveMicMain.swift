import AppKit
import LiveMicCore

/// Entry point.
/// - `LiveMic --list-devices` prints the Core Audio device list and exits (no UI, no mic access).
/// - `LiveMic --selftest [s]` runs the engine headless and muted (see SelfTest.swift).
@main
enum LiveMicMain {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--list-devices") {
            print(DeviceManager.describe(DeviceManager.fetchDevices()))
            return
        }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            MainActor.assumeIsolated { Snapshot.run(directory: args[i + 1]) }
            return
        }
        if args.contains("--selftest") {
            MainActor.assumeIsolated { SelfTest.run(arguments: args) }
        }
        LiveMicApp.main()
    }
}
