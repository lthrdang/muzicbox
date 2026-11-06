import AppKit
import LiveMicCore
import Observation
import SwiftUI

// NOTE: only the Command Line Tools are installed on the build machine (no Xcode). In this SDK
// SwiftUI's `@State` is a macro whose plugin ships only with Xcode, so the UI must not use `@State`.
// App-wide state lives in `AppModel` (@Observable works, its plugin ships with the toolchain).

struct LiveMicApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("LiveMic") {
            ContentView()
                .environment(appDelegate.model)
                .environment(appDelegate.model.devices)
                .frame(minWidth: 720, minHeight: 520)
        }
        .windowResizability(.contentMinSize)
    }
}

@Observable
final class AppModel {
    let devices = DeviceManager()
    var permission = MicPermission.current

    func refreshPermission() { permission = MicPermission.current }

    func requestPermission() {
        MicPermission.request { [weak self] in self?.permission = $0 }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare binary (`swift run`) instead of from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Ask for the mic up front so the prompt doesn't interrupt the first START.
        if model.permission == .notDetermined { model.requestPermission() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshPermission()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
