import AppKit
import MuzicBoxCore
import Observation
import SwiftUI

// NOTE: only the Command Line Tools are installed on the build machine (no Xcode). In this SDK
// SwiftUI's `@State` is a macro whose plugin ships only with Xcode, so the UI must not use `@State`.
// App-wide state lives in `AppModel` (@Observable works, its plugin ships with the toolchain).

struct MuzicBoxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("MuzicBox", id: AppModel.mixerWindowID) {
            MixerView()
                .environment(appDelegate.model)
                .environment(appDelegate.model.devices)
                .environment(appDelegate.model.engine)
                .environment(appDelegate.model.presets)
                .environment(appDelegate.model.remote)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1440, height: 860)
        .windowResizability(.contentMinSize)
        // The top bar is the title bar: traffic lights sit inside it (see `TitleAreaView`).
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .help) {
                Button("Hướng dẫn nhanh") {
                    appDelegate.model.showMainWindow()
                    appDelegate.model.tour.start()
                }
            }
        }

        // Menu-bar icon with a quick mixer. Closing the main window keeps MuzicBox running here.
        MenuBarExtra {
            QuickMixerView()
                .environment(appDelegate.model)
                .environment(appDelegate.model.devices)
                .environment(appDelegate.model.engine)
                .environment(appDelegate.model.presets)
                .environment(appDelegate.model.remote)
                .onAppear { appDelegate.model.remote.refreshAddresses() }
        } label: {
            MenuBarIcon().environment(appDelegate.model).environment(appDelegate.model.engine)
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
    let tour = TourGuide()
    let edgeBadge = EdgeBadgeControl()
    var permission = MicPermission.current
    var page: MixerPage = .eq {
        didSet {
            if page.isChannelPage { lastChannelPage = page }
            if page.context != .system { lastMixerPage = page }
        }
    }
    /// The channel page used last: where the KÊNH context opens.
    @ObservationIgnored private(set) var lastChannelPage: MixerPage = .eq
    /// The mixer (non-system) page used last: where `Về mixer` returns.
    @ObservationIgnored private(set) var lastMixerPage: MixerPage = .eq
    /// The channel the screen's channel pages (HPF/GATE … COMP) edit. Clicking a strip selects it.
    /// A picked channel that lost its source gives way to the nearest one that has one.
    var selectedChannel: Int {
        get { Self.shownChannel(picked: pickedChannel, routing: engine.channelRouting) }
        set { pickedChannel = newValue }
    }
    private var pickedChannel = 0
    /// Strip whose name is being edited (double-click on the name), nil = none.
    var renamingChannel: Int?
    /// Channel waiting for the "Xoá kênh" confirmation, nil = none.
    var channelPendingRemoval: Int?
    /// Window split: share of the area under the top bar given to the console row (divider drag).
    var consoleFraction = MixerLayout.defaultConsoleFraction
    /// Screen hidden: the console row takes the whole window (double-click the divider).
    var screenCollapsed = false
    /// Channel the menu-bar EFFECT row (TUNE / AUTO / CHỐNG HÚ) acts on when several channels use an
    /// interface input; -1 = none chosen (the first one is used). Remembered across launches.
    var quickEffectChannel: Int = UserDefaults.standard.object(forKey: "quick.effectChannel") as? Int ?? -1 {
        didSet { UserDefaults.standard.set(quickEffectChannel, forKey: "quick.effectChannel") }
    }
    /// The mixer window is in full screen: no traffic lights to leave room for in the top bar.
    var fullScreen = false

    var uiMode = UIMode.load() {
        didSet {
            guard uiMode != oldValue else { return }
            uiMode.save()
            adaptSubToMode()
            engine.record("UI mode: \(uiMode.rawValue)")
        }
    }
    /// Output whose wireless latency banner (Simple mode) was dismissed; another device shows it again.
    var dismissedLatencyWarningUID: String?
    var isSimple: Bool { uiMode == .simple }
    @ObservationIgnored private var subOverride: SimpleSubOverride?
    @ObservationIgnored private(set) var startsEngineAtLaunch = false
    var hiddenEffectsActive: Bool {
        engine.mixer.advancedEffectsActive(routing: engine.channelRouting) || (engine.mainEQ.enabled && !engine.mainEQ.isFlat)
    }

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
    private static let micEnabledKey = "mic.enabled"
    private static let routingKey = "mixer.routing"
    private static let monitorDeviceKey = "monitor.deviceUID"
    private static let inputDeviceKey = "input.deviceUID"
    private static let outputDeviceKey = "output.deviceUID"
    private static let sessionSaveDelay: Duration = .seconds(1)
    private static let monitorKey = "monitor.master"
    private static let consoleFractionKey = "layout.consoleFraction"
    private static let screenCollapsedKey = "layout.screenCollapsed"

    /// Monitor master (level/mute), persisted like the sub settings.
    private struct MonitorMaster: Codable {
        var levelDb: Float = 0
        var muted = false
    }

    @ObservationIgnored private var savedSession: SessionState?

    init(resumesSession: Bool = true) {
        devices = DeviceManager()
        engine = AudioEngineManager(devices: devices)
        engine.recording.updateSettings(recordingStore.load())
        if let p = presets.preset(named: currentPresetName) { engine.mixer = p.mixer }
        remote.attach(self)
        mediaKeys.engine = engine
        remote.onClientsChange = { [weak self] in self?.updateMeterDemand() }
        // Sub out: venue tuning + device, remembered across launches.
        if let d = UserDefaults.standard.data(forKey: Self.subKey), let s = SubOutSettings.decodeLenient(d) { engine.sub = s }
        devices.selectedSubOutputUID = UserDefaults.standard.string(forKey: Self.subDeviceKey)
        devices.selectedMonitorOutputUID = UserDefaults.standard.string(forKey: Self.monitorDeviceKey)
        if let d = UserDefaults.standard.data(forKey: Self.monitorKey), let m = try? JSONDecoder().decode(MonitorMaster.self, from: d) {
            engine.monitorLevelDb = min(10, max(-90, m.levelDb.isFinite ? m.levelDb : 0))
        }
        if let d = UserDefaults.standard.data(forKey: Self.mainEQKey), let e = PEQ.decodeLenient(d) { engine.mainEQ = e }
        // MIC ON/OFF survives relaunch (absent = ON, the behaviour before the switch existed).
        if UserDefaults.standard.object(forKey: Self.micEnabledKey) != nil {
            engine.micEnabled = UserDefaults.standard.bool(forKey: Self.micEnabledKey)
        }
        let fraction = UserDefaults.standard.double(forKey: Self.consoleFractionKey)
        if fraction.isFinite, (0.1...0.95).contains(fraction) { consoleFraction = fraction }
        screenCollapsed = UserDefaults.standard.bool(forKey: Self.screenCollapsedKey)
        if resumesSession { restoreMainDevices() }
        refreshAudioApps()
        engine.channelRouting = loadRouting()
        // Without a saved session. Advanced: safe start, every channel and every output begins muted
        // (MUTE ALL is already on by default). Simple: unity start with only the app channel open.
        // Applied before the persistence callbacks, so the launch itself saves nothing (the next change
        // saves the live state).
        let safeStart = launchState.starting(in: uiMode, genres: GenreEQ.loadChoices())
        let fallback = SessionState(launch: safeStart, bufferSize: engine.bufferSize)
        if resumesSession, var session = SessionState.load(fallback: fallback) {
            if presets.preset(named: session.presetName) == nil { session.presetName = PresetStore.defaultPresetName }
            engine.bufferSize = session.bufferSize
            applyLaunchState(launchState.resuming(session, in: uiMode))
            engine.record("Resumed the last session")
        } else {
            applyLaunchState(safeStart)
        }
        engine.onSystemChange = { [weak engine] in
            guard let engine, let d = try? JSONEncoder().encode(engine.mainEQ) else { return }
            UserDefaults.standard.set(d, forKey: AppModel.mainEQKey)
        }
        engine.onSubChange = { [weak self] s in
            guard let self else { return }
            if s.source == .aux { subOverride = nil }
            if let d = try? JSONEncoder().encode(subOverride?.settingsToSave(live: s) ?? s) { UserDefaults.standard.set(d, forKey: AppModel.subKey) }
        }
        engine.onRoutingChange = { routing in
            if let d = try? JSONEncoder().encode(routing) { UserDefaults.standard.set(d, forKey: AppModel.routingKey) }
        }
        engine.onMonitorChange = { [weak engine] in
            guard let engine, let d = try? JSONEncoder().encode(MonitorMaster(levelDb: engine.monitorLevelDb, muted: engine.monitorMuted)) else { return }
            UserDefaults.standard.set(d, forKey: AppModel.monitorKey)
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

    private var launchState: LaunchState {
        LaunchState(mixer: engine.mixer, presetName: currentPresetName, routing: engine.channelRouting,
                    masterVolumeDb: engine.masterVolumeDb, muteAll: engine.isMuted, mainOutMuted: engine.mainOutMuted,
                    sub: engine.sub, monitorMuted: engine.monitorMuted, micEnabled: engine.micEnabled)
    }

    private func applyLaunchState(_ s: LaunchState) {
        if s.mixer != engine.mixer { engine.mixer = s.mixer }
        currentPresetName = s.presetName
        engine.channelRouting = s.routing
        engine.masterVolumeDb = s.masterVolumeDb
        engine.isMuted = s.muteAll
        engine.mainOutMuted = s.mainOutMuted
        subOverride = SimpleSubOverride(original: engine.sub, live: s.sub)
        engine.sub = s.sub
        engine.monitorMuted = s.monitorMuted
        engine.micEnabled = s.micEnabled
        startsEngineAtLaunch = s.startsEngine
        engine.record("Launch: \(uiMode.rawValue) mode" + (s.startsEngine ? ", engine starts by itself" : ", safe start"))
    }

    private var session: SessionState { SessionState(launch: launchState, bufferSize: engine.bufferSize) }

    /// Saves the session at most once per `sessionSaveDelay` while it changes; the launch itself saves nothing.
    func startSavingSession() {
        savedSession = session
        watchSession()
    }

    private func watchSession() {
        withObservationTracking { _ = session } onChange: { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: Self.sessionSaveDelay)
                self?.saveSession()
                self?.watchSession()
            }
        }
    }

    func saveSession() {
        let current = session
        guard let savedSession, current != savedSession, current.save() else { return }
        self.savedSession = current
    }

    /// Only devices the user picked are stored, so that an unpicked one keeps following the macOS default.
    /// A picked output that is absent now stays stored, and this run uses the default instead.
    private func restoreMainDevices() {
        if let uid = UserDefaults.standard.string(forKey: Self.inputDeviceKey) { devices.selectedInputUID = uid }
        if let uid = UserDefaults.standard.string(forKey: Self.outputDeviceKey), devices.device(uid: uid)?.hasOutput == true {
            devices.selectedOutputUID = uid
        }
    }

    func setInputDevice(_ uid: String) {
        UserDefaults.standard.set(uid, forKey: Self.inputDeviceKey)
        devices.selectedInputUID = uid
    }

    func setOutputDevice(_ uid: String) {
        UserDefaults.standard.set(uid, forKey: Self.outputDeviceKey)
        devices.selectedOutputUID = uid
    }

    /// Switching mode never changes what is heard: an aux-fed sub is only swapped while its bus is silent.
    private func adaptSubToMode() {
        let auxSilent = engine.mixer.subSendsSilent(routing: engine.channelRouting)
        switch uiMode {
        case .simple:
            guard engine.sub.source == .aux, auxSilent else { return }
            let applied = engine.sub.simpleFeed
            subOverride = SimpleSubOverride(original: engine.sub, applied: applied)
            engine.sub = applied
        case .advanced:
            if let s = subOverride?.settingsForAdvanced(live: engine.sub, auxSilent: auxSilent) { engine.sub = s }
        }
    }

    func applyGenre(_ genre: GenreEQ, channel: Int) {
        guard engine.mixer.channels.indices.contains(channel) else { return }
        engine.mixer.channels[channel].eq = genre.eq
        GenreEQ.saveChoice(genre, channel: channel)
    }

    /// Opens a page of the screen; ignored in simple mode, where the screen is hidden.
    func show(_ page: MixerPage) {
        guard !isSimple else { return }
        self.page = page
    }

    /// Remembers the screen / console split (called when a divider drag ends).
    func saveLayout() {
        UserDefaults.standard.set(consoleFraction, forKey: Self.consoleFractionKey)
        UserDefaults.standard.set(screenCollapsed, forKey: Self.screenCollapsedKey)
    }

    /// Hides / shows the screen above the console row.
    func toggleScreen() {
        screenCollapsed.toggle()
        saveLayout()
    }

    /// Selects a strip; with `page`, opens that page of the screen for it.
    func select(_ channel: Int, page: MixerPage? = nil) {
        guard (0..<MixerSettings.channelCount).contains(channel) else { return }
        if pickedChannel != channel { pickedChannel = channel }
        if let page, self.page != page { self.page = page }
    }

    /// Opens a context of the editor at its default page (the channel context: the channel page used last).
    func open(_ context: MixerContext) {
        let target: MixerPage
        switch context {
        case .channel: target = lastChannelPage
        case .fx: target = .reverb
        case .monitor: target = .monitor
        case .sub: target = .sub
        case .main: target = .mainEQ
        case .system: target = .setup
        }
        if page != target { page = target }
    }

    /// Leaves a system page (THIẾT LẬP, SCENE) for the mixer page used last.
    func backToMixer() {
        if page != lastMixerPage { page = lastMixerPage }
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
        engine.record("SUB: device → \(uid.flatMap { devices.device(uid: $0)?.name } ?? "none")")
        // MixerView's onChange(selectedSubOutputUID) restarts a running engine.
    }

    /// Per-channel source/fader/solo (not in presets). First launch of the mixer version: migrated once
    /// from the old keys — CH 2's app source (`app.source` + name); CH 1 = interface input 1 (mono).
    /// The single-channel app never persisted faders, mutes or the L/R/mix input mode, so those start
    /// at their defaults (0 dB, input 1).
    private func loadRouting() -> [ChannelRouting] {
        let ud = UserDefaults.standard
        if let d = ud.data(forKey: Self.routingKey), let r = try? JSONDecoder().decode([ChannelRouting].self, from: d) {
            return ChannelRouting.normalized(r)
        }
        var app = AppInputSource.off
        if let key = ud.string(forKey: Self.appSourceKey) {
            var src = AppInputSource.from(key: key, apps: audioApps)
            if case .app(let id, _)? = src, let name = ud.string(forKey: Self.appSourceNameKey) {
                src = .app(bundleID: id, name: name)
            }
            app = src ?? .off
        }
        let routing = ChannelRouting.defaults(appSource: app)
        if let d = try? JSONEncoder().encode(routing) { ud.set(d, forKey: Self.routingKey) }
        engine.record("Routing: migrated from the single-channel version — CH 1 = In 1, CH 2 = \(app.label)")
        return routing
    }

    func setAppSource(_ src: AppInputSource) {
        // Old keys kept current too, so a downgrade still finds CH 2's source.
        UserDefaults.standard.set(src.key, forKey: Self.appSourceKey)
        UserDefaults.standard.set(src.label, forKey: Self.appSourceNameKey)
        Task { await engine.setSource(src == .off ? .off : .app(src), channel: 1) }
    }

    /// One channel's source (Phase 4 UI). A running engine restarts.
    func setSource(_ src: ChannelSource, channel: Int) {
        storeAppSource(src, channel: channel)
        if !src.isOff, engine.channelRouting[channel].source.isOff { select(channel) }
        Task { await engine.setSource(src, channel: channel) }
    }

    private func storeAppSource(_ src: ChannelSource, channel: Int) {
        guard channel == 1 else { return }
        let app = src.appSource ?? .off
        UserDefaults.standard.set(app.key, forKey: Self.appSourceKey)
        UserDefaults.standard.set(app.label, forKey: Self.appSourceNameKey)
    }

    func canRemoveChannel(_ channel: Int) -> Bool {
        engine.channelRouting.indices.contains(channel) && !engine.channelRouting[channel].source.isOff && !recordingBusy
    }

    func removeChannel(_ channel: Int) {
        guard canRemoveChannel(channel) else { return }
        storeAppSource(.off, channel: channel)
        GenreEQ.saveChoice(nil, channel: channel)
        if recordingSettings.contains(.channel(channel)) { setRecordingSource(.channel(channel), enabled: false) }
        if quickEffectChannel == channel { quickEffectChannel = -1 }
        if renamingChannel == channel { renamingChannel = nil }
        if selectedChannel == channel, let next = Self.channelToSelect(afterRemoving: channel, routing: engine.channelRouting) {
            select(next)
        }
        Task { await engine.removeChannel(channel) }
    }

    /// The nearest channel that still has a source (the lower one on a tie), nil when none is left.
    nonisolated static func channelToSelect(afterRemoving channel: Int, routing: [ChannelRouting]) -> Int? {
        routing.indices.filter { $0 != channel && !routing[$0].source.isOff }
            .min { (abs($0 - channel), $0) < (abs($1 - channel), $1) }
    }

    nonisolated static func shownChannel(picked: Int, routing: [ChannelRouting]) -> Int {
        guard routing.indices.contains(picked), routing[picked].source.isOff else { return picked }
        return channelToSelect(afterRemoving: picked, routing: routing) ?? picked
    }

    /// nil = no monitor device. A running engine restarts (the device joins/leaves the aggregate).
    func setMonitorDevice(_ uid: String?) {
        guard uid != devices.selectedMonitorOutputUID else { return }
        devices.selectedMonitorOutputUID = uid
        UserDefaults.standard.set(uid, forKey: Self.monitorDeviceKey)
        engine.record("MONITOR: device → \(uid.flatMap { devices.device(uid: $0)?.name } ?? "none")")
        Task { await engine.applyRouting() }
    }

    /// MIC ON/OFF. OFF = the mic device is never opened (orange indicator off); a running engine restarts.
    func setMicEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.micEnabledKey)
        Task { await engine.setMicEnabled(on) }
    }

    var currentPreset: Preset? { presets.preset(named: currentPresetName) }
    /// The live settings differ from the selected preset.
    var presetModified: Bool { currentPreset.map { !engine.mixer.matchesIgnoringDetectedKey($0.mixer) } ?? true }

    func loadPreset(_ name: String) {
        guard let p = presets.preset(named: name) else { return }
        currentPresetName = name
        engine.mixer = p.mixer
        presetMessage = nil
        engine.record("Loaded preset “\(name)”")
    }

    func savePreset(as name: String) {
        do {
            let p = try presets.save(name: name, mixer: engine.mixer)
            currentPresetName = p.name
            newPresetName = ""
            presetMessage = "Đã lưu “\(p.name)”"
            engine.record("Saved preset “\(p.name)”")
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

    // MARK: - Recording

    private let recordingStore = RecordingSettingsStore()

    var recording: RecordingController { engine.recording }
    var recordingState: RecordingState { recording.state }
    var isRecording: Bool { recording.isRecording }
    /// A take runs, is being finalized, or waits for the engine to restart.
    var recordingBusy: Bool { recording.isLocked }
    /// REC never starts the engine: false while it is stopped.
    var canStartRecording: Bool { recording.canStart }
    var recordingElapsed: TimeInterval { recording.elapsed }
    var recordingBytesWritten: Int64 { recording.bytesWritten }
    var recordingRemainingSeconds: Double? { recording.remainingSeconds }
    var recordingDroppedFrames: UInt64 { recording.droppedFrames }
    var recordingDroppedMilliseconds: Double { recording.droppedMilliseconds }
    var recordingError: RecordingError? { recording.lastError }
    /// Vietnamese text for the UI, nil without an error.
    var recordingErrorMessage: String? { recording.lastError?.userMessage }
    var lastTakes: [RecordingTake] { recording.lastTakes }
    var lastTakeFiles: [URL] { recording.lastTakes.first?.files ?? [] }
    var recordableSources: [RecordableSource] {
        RecordingController.recordableSources(routing: engine.channelRouting, names: engine.mixer.channels.map(\.name))
    }

    /// Changes are ignored while `recordingBusy`; saved to UserDefaults otherwise.
    var recordingSettings: RecordingSettings {
        get { recording.settings }
        set {
            guard recording.updateSettings(newValue) else { return }
            recordingStore.save(newValue)
        }
    }

    func setRecordingSource(_ source: RecordingSource, enabled: Bool) {
        var s = recordingSettings
        s.set(source, enabled: enabled)
        recordingSettings = s
    }

    func setRecordingTap(_ tap: RecordingTapMode) { recordingSettings.tap = tap }
    func setRecordingFormat(_ format: RecordingFormat) { recordingSettings.format = format }
    func setRecordingDestination(_ url: URL) { recordingSettings.destination = url }

    @discardableResult
    func startRecording() -> RecordingError? { recording.start() }
    func stopRecording() { recording.stop() }
    func toggleRecording() { if recording.wantsRecording || recordingBusy { stopRecording() } else { startRecording() } }
    func clearRecordingError() { recording.clearError() }

    // MARK: - Main window / menu bar

    nonisolated static let mixerWindowID = "mixer"
    @ObservationIgnored var openWindow: OpenWindowAction?

    /// Fast meters only while someone can see them: an on-screen MuzicBox window (mixer or the menu-bar
    /// panel) or a connected web client. Otherwise the engine polls meters at 2 Hz.
    /// (Window state, not onAppear/onDisappear: a MenuBarExtra panel doesn't report being closed.)
    func updateMeterDemand() {
        let shown = NSApp.windows.filter(Self.isOnScreen)
        let demand = !shown.isEmpty || remote.clients > 0
        if !shown.isEmpty { MeterTicker.shared.wake() }
        if engine.fastMeters != demand {
            engine.fastMeters = demand
            engine.record("Showing: " + (shown.isEmpty ? "no window" : shown.map { String(describing: type(of: $0)) }.joined(separator: ", "))
                          + ", web \(remote.clients) máy")
        }
    }

    /// A window the user can actually see (not the menu-bar icon's own window).
    static func isOnScreen(_ w: NSWindow) -> Bool {
        w.isVisible && w.occlusionState.contains(.visible) && w.alphaValue > 0
            && !String(describing: type(of: w)).contains("StatusBar") && canShowMeters(w)
    }

    static func canShowMeters(_ w: NSWindow) -> Bool {
        (w as? EdgeBadgePanel)?.showsMeters ?? true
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
    func showMainWindow(_ openWindow: OpenWindowAction? = nil) {
        NSApp.setActivationPolicy(.regular)
        if let w = mixerWindows.first {
            w.makeKeyAndOrderFront(nil)
        } else {
            (openWindow ?? self.openWindow)?.callAsFunction(id: Self.mixerWindowID)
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
        // Ask for the mic up front so the prompt doesn't interrupt the first START (not with MIC OFF:
        // app-audio-only use never needs it; MIC ON later asks through the banner).
        if model.permission == .notDetermined && model.engine.micEnabled { model.requestPermission() }
        installKeyMonitor()
        watchWindowClose()
        watchVisibility()
        watchFullScreen()
        watchSleep()
        model.startSavingSession()
        model.remote.startIfEnabled()
        model.edgeBadge.attach(model)
        if model.startsEngineAtLaunch { Task { await model.engine.start() } }
        if model.tour.showsAtLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                MainActor.assumeIsolated { self?.model.tour.start() }
            }
        }
    }

    private func watchSleep() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.engine.prepareForSleep() }
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let engine = self?.model.engine else { return }
                Task { await engine.resumeAfterWake() }
            }
        }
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
                if self.model.tour.step != nil {
                    switch keyCode {
                    case 53: self.model.tour.finish()
                    case 36, 76, 124: self.model.tour.next()
                    case 123: self.model.tour.back()
                    default: break
                    }
                    return true
                }
                if keyCode == 53, self.model.channelPendingRemoval != nil { return false }  // Esc cancels the alert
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
        // Stops the engine and destroys the private aggregate device; the teardown finalizes a take.
        model.saveSession()
        model.engine.stop()
    }

    /// Closing the mixer window doesn't quit: MuzicBox keeps playing from the menu bar (Thoát there, or ⌘Q).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.showMainWindow()
        return false
    }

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

    /// Full screen has no title bar: the top bar drops the traffic-light gap, and the (empty) toolbar
    /// that makes the title bar 52 pt tall is hidden so it does not cover the top bar.
    private func watchFullScreen() {
        let nc = NotificationCenter.default
        for (name, entering) in [(NSWindow.willEnterFullScreenNotification, true), (NSWindow.willExitFullScreenNotification, false)] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let w = note.object as? NSWindow, w.identifier?.rawValue.hasPrefix(AppModel.mixerWindowID) == true else { return }
                    w.toolbar?.isVisible = !entering
                    self?.model.fullScreen = entering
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
                    if !open {
                        NSApp.setActivationPolicy(.accessory)
                        (NSApp.delegate as? AppDelegate)?.model.tour.finish()
                    }
                    (NSApp.delegate as? AppDelegate)?.model.updateMeterDemand()
                }
            }
        }
    }
}
