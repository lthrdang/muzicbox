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
                .environment(appDelegate.model.engine)
                .frame(minWidth: 860, minHeight: 640)
        }
        .windowResizability(.contentMinSize)
    }
}

@MainActor
@Observable
final class AppModel {
    let devices: DeviceManager
    let engine: AudioEngineManager
    var permission = MicPermission.current
    var showDebug = true

    init() {
        devices = DeviceManager()
        engine = AudioEngineManager(devices: devices)
    }

    func refreshPermission() { permission = MicPermission.current }

    func requestPermission() {
        MicPermission.request { [weak self] p in
            MainActor.assumeIsolated { self?.permission = p }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare binary (`swift run`) instead of from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Ask for the mic up front so the prompt doesn't interrupt the first START.
        if model.permission == .notDetermined { model.requestPermission() }
        installKeyMonitor()
    }

    /// Space = toggle mute, Esc = mute now. Handled before any control sees the key,
    /// so Space never "presses" whichever button has focus.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            let handled: Bool = MainActor.assumeIsolated {
                guard let self, plain else { return false }
                if NSApp.keyWindow?.firstResponder is NSText { return false }  // typing in a text field
                switch keyCode {
                case 49: self.model.engine.toggleMute(); return true   // Space
                case 53: self.model.engine.panicMute(); return true    // Esc
                default: return false
                }
            }
            return handled ? nil : event
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshPermission()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Stops the engine and destroys the private aggregate device.
        model.engine.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
