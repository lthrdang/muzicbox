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
        WindowGroup("MuzicBox", id: AppModel.mixerWindowID) {
            MixerView()
                .environment(appDelegate.model)
                .environment(appDelegate.model.devices)
                .environment(appDelegate.model.engine)
                .environment(appDelegate.model.presets)
                .environment(appDelegate.model.remote)
                .frame(minWidth: 1440, minHeight: 800)
        }
        .windowResizability(.contentMinSize)

        // Menu-bar icon with a quick mixer. Closing the main window keeps LiveMic running here.
        MenuBarExtra {
            QuickMixerView()
                .environment(appDelegate.model)
                .environment(appDelegate.model.devices)
                .environment(appDelegate.model.engine)
                .environment(appDelegate.model.presets)
                .environment(appDelegate.model.remote)
                .onAppear { appDelegate.model.remote.refreshAddresses() }
        } label: {
            MenuBarIcon().environment(appDelegate.model.engine)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
@Observable
final class AppModel {
    let devices: DeviceManager
    let engine: AudioEngineManager
    let presets = PresetStore()
    let remote = RemoteControl()
    /// Volume keys → MAIN (off at every launch).
    let mediaKeys = MediaKeyControl()
    var permission = MicPermission.current
    var page: MixerPage = .eq

    // Presets
    var currentPresetName = PresetStore.defaultPresetName
    var newPresetName = ""
    var presetMessage: String?

    // CH 2 (app audio)
    var audioApps: [AudioApp] = []
    @ObservationIgnored private var appsTimer: Timer?
    private static let appSourceKey = "app.source"
    private static let appSourceNameKey = "app.sourceName"
    private static let subKey = "sub.settings"
    private static let subDeviceKey = "sub.deviceUID"
    private static let mainEQKey = "main.eq"

    init() {
        devices = DeviceManager()
        engine = AudioEngineManager(devices: devices)
        if let p = presets.preset(named: currentPresetName) { engine.settings = p.settings }
        remote.attach(self)
        mediaKeys.engine = engine
        remote.onClientsChange = { [weak self] in self?.updateMeterDemand() }
        // Sub out: venue tuning + device, remembered across launches.
        if let d = UserDefaults.standard.data(forKey: Self.subKey), let s = SubOutSettings.decodeLenient(d) { engine.sub = s }
        devices.selectedSubOutputUID = UserDefaults.standard.string(forKey: Self.subDeviceKey)
        if let d = UserDefaults.standard.data(forKey: Self.mainEQKey), let e = PEQ.decodeLenient(d) { engine.mainEQ = e }
        engine.onSystemChange = { [weak engine] in
            guard let engine, let d = try? JSONEncoder().encode(engine.mainEQ) else { return }
            UserDefaults.standard.set(d, forKey: AppModel.mainEQKey)
        }
        engine.onSubChange = { s in
            if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: AppModel.subKey) }
        }
        // Safe start: every channel and every output begins muted (MUTE ALL is already on by default).
        // Unmute deliberately, one by one, once the levels are set.
        engine.channelMuted = true
        engine.appMuted = true
        engine.mainOutMuted = true
        engine.sub.muted = true
        refreshAudioApps()
        if let key = UserDefaults.standard.string(forKey: Self.appSourceKey) {
            var src = AppInputSource.from(key: key, apps: audioApps)
            if case .app(let id, _)? = src, let name = UserDefaults.standard.string(forKey: Self.appSourceNameKey) {
                src = .app(bundleID: id, name: name)
            }
            if let src { engine.appSource = src }
        }
        // The list of apps that play audio changes as apps start/stop playing.
        appsTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateMeterDemand()   // fallback, in case a visibility notification was missed
                // The app list is only shown in the UI/web: don't query Core Audio when nobody looks.
                if self.engine.fastMeters { self.refreshAudioApps() }
            }
        }
    }

    func refreshAudioApps() {
        let apps = ProcessTap.audioApps()
        if apps != audioApps { audioApps = apps }
    }

    /// nil = no sub device. A running engine restarts (the device joins/leaves the aggregate).
    func setSubDevice(_ uid: String?) {
        guard uid != devices.selectedSubOutputUID else { return }
        devices.selectedSubOutputUID = uid
        UserDefaults.standard.set(uid, forKey: Self.subDeviceKey)
        engine.record("SUB: thiết bị → \(uid.flatMap { devices.device(uid: $0)?.name } ?? "không dùng")")
        // MixerView's onChange(selectedSubOutputUID) restarts a running engine.
    }

    func setAppSource(_ src: AppInputSource) {
        UserDefaults.standard.set(src.key, forKey: Self.appSourceKey)
        UserDefaults.standard.set(src.label, forKey: Self.appSourceNameKey)
        Task { await engine.setAppSource(src) }
    }

    var currentPreset: Preset? { presets.preset(named: currentPresetName) }
    /// The live settings differ from the selected preset.
    var presetModified: Bool { currentPreset.map { $0.settings != engine.settings } ?? true }

    func loadPreset(_ name: String) {
        guard let p = presets.preset(named: name) else { return }
        currentPresetName = name
        engine.settings = p.settings
        presetMessage = nil
        engine.record("Nạp preset “\(name)”")
    }

    func savePreset(as name: String) {
        do {
            let p = try presets.save(name: name, settings: engine.settings)
            currentPresetName = p.name
            newPresetName = ""
            presetMessage = "Đã lưu “\(p.name)”"
            engine.record("Lưu preset “\(p.name)”")
        } catch {
            presetMessage = error.localizedDescription
        }
    }

    func deleteCurrentPreset() {
        do {
            let deleted = currentPresetName
            try presets.delete(name: deleted)
            loadPreset(PresetStore.defaultPresetName)
            presetMessage = "Đã xoá “\(deleted)”"
        } catch {
            presetMessage = error.localizedDescription
        }
    }

    func importPreset(from url: URL) {
        do {
            let p = try presets.importFile(url)
            loadPreset(p.name)
            presetMessage = "Đã nhập “\(p.name)”"
        } catch {
            presetMessage = "Không nhập được: \(error.localizedDescription)"
        }
    }

    func refreshPermission() { permission = MicPermission.current }

    // MARK: - Main window / menu bar

    static let mixerWindowID = "mixer"

    /// Fast meters only while someone can see them: an on-screen LiveMic window (mixer or the menu-bar
    /// panel) or a connected web client. Otherwise the engine polls meters at 2 Hz.
    /// (Window state, not onAppear/onDisappear: a MenuBarExtra panel doesn't report being closed.)
    func updateMeterDemand() {
        let shown = NSApp.windows.filter(Self.isOnScreen)
        let demand = !shown.isEmpty || remote.clients > 0
        if !shown.isEmpty { MeterTicker.shared.wake() }
        if engine.fastMeters != demand {
            engine.fastMeters = demand
            engine.record("Hiển thị: " + (shown.isEmpty ? "không có cửa sổ" : shown.map { String(describing: type(of: $0)) }.joined(separator: ", "))
                          + ", web \(remote.clients) máy")
        }
    }

    /// A window the user can actually see (not the menu-bar icon's own window).
    static func isOnScreen(_ w: NSWindow) -> Bool {
        w.isVisible && w.occlusionState.contains(.visible) && w.alphaValue > 0
            && !String(describing: type(of: w)).contains("StatusBar")
    }

    private var mixerWindows: [NSWindow] {
        NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix(Self.mixerWindowID) == true }
    }

    /// Hides the mixer window and the Dock icon; audio keeps running, control stays in the menu bar.
    func minimizeToMenuBar() {
        mixerWindows.forEach { $0.close() }
        NSApp.setActivationPolicy(.accessory)
    }

    /// Brings the mixer window back (re-creating it if it was closed) with the Dock icon.
    func showMainWindow(_ openWindow: OpenWindowAction) {
        NSApp.setActivationPolicy(.regular)
        if let w = mixerWindows.first {
            w.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: Self.mixerWindowID)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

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
        watchWindowClose()
        watchVisibility()
        model.remote.startIfEnabled()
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

    /// Closing the mixer window doesn't quit: LiveMic keeps playing from the menu bar (Thoát there, or ⌘Q).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func watchVisibility() {
        let nc = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
                     NSWindow.didDeminiaturizeNotification, NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // Re-check once the window has finished appearing/closing.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    MainActor.assumeIsolated { self?.model.updateMeterDemand() }
                }
            }
        }
    }

    private func watchWindowClose() {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let w = note.object as? NSWindow, w.identifier?.rawValue.hasPrefix(AppModel.mixerWindowID) == true else { return }
            // Last mixer window gone → no Dock icon; the menu-bar icon remains.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let open = NSApp.windows.contains { $0 !== w && $0.isVisible && $0.identifier?.rawValue.hasPrefix(AppModel.mixerWindowID) == true }
                    if !open { NSApp.setActivationPolicy(.accessory) }
                    (NSApp.delegate as? AppDelegate)?.model.updateMeterDemand()
                }
            }
        }
    }
}
