import AppKit
import LiveMicCore

/// Entry point. `LiveMic --list-devices` prints the Core Audio device list and exits (no UI, no mic access).
@main
enum LiveMicMain {
    static func main() {
        if CommandLine.arguments.contains("--list-devices") {
            print(DeviceManager.describe(DeviceManager.fetchDevices()))
            return
        }
        LiveMicApp.main()
    }
}
