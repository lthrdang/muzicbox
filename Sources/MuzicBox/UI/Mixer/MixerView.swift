import AppKit
import MuzicBoxCore
import SwiftUI

/// Pages of the console's screen. Channel pages edit the selected channel (`AppModel.selectedChannel`).
enum MixerPage: String, CaseIterable, Identifiable {
    case setup, input, preamp, feedback, tune, eq, comp, reverb, echo, monitor, sub, mainEQ, main, presets, record, debug
    var id: String { rawValue }

    /// Edits one channel strip (the selected one).
    var isChannelPage: Bool { [.input, .preamp, .feedback, .tune, .eq, .comp].contains(self) }

    var title: String {
        switch self {
        case .setup: return "SETUP"
        case .input: return "HPF/GATE"
        case .preamp: return "PRE COMP"
        case .feedback: return "CHỐNG HÚ"
        case .tune: return "TUNE"
        case .eq: return "EQ"
        case .comp: return "COMP"
        case .reverb: return "REVERB"
        case .echo: return "ECHO"
        case .monitor: return "MON"
        case .sub: return "SUB"
        case .mainEQ: return "MAIN EQ"
        case .main: return "MAIN"
        case .presets: return "PRESET"
        case .record: return "GHI ÂM"
        case .debug: return "DEBUG"
        }
    }

    var color: Color {
        switch self {
        case .setup: return Console.input
        case .input: return Console.gate
        case .preamp: return Console.preamp
        case .feedback: return Console.feedback
        case .tune: return Console.tune
        case .eq: return Console.eq
        case .comp: return Console.comp
        case .reverb: return Console.reverb
        case .echo: return Console.delay
        case .monitor: return Console.mon
        case .sub: return Console.sub
        case .mainEQ: return Console.eq
        case .main: return Console.comp
        case .presets: return Console.lcd
        case .record: return Console.mute
        case .debug: return Console.label
        }
    }

    /// The editor context this page belongs to.
    var context: MixerContext {
        switch self {
        case .input, .preamp, .feedback, .tune, .eq, .comp: return .channel
        case .reverb, .echo: return .fx
        case .monitor: return .monitor
        case .sub: return .sub
        case .mainEQ, .main: return .main
        case .setup, .presets, .record, .debug: return .system
        }
    }
}

/// What the editor is editing, derived from `MixerPage`: the selected channel, one of the buses, or
/// a system page (THIẾT LẬP, SCENE). The mixer contexts have a signal-chain bar.
enum MixerContext: String, CaseIterable, Identifiable {
    case channel, fx, monitor, sub, main, system
    var id: String { rawValue }

    /// The contexts of the selector, in console order.
    static let mixer: [MixerContext] = [.channel, .fx, .monitor, .sub, .main]

    var title: String {
        switch self {
        case .channel: return "KÊNH"
        case .fx: return "FX"
        case .monitor: return "MON"
        case .sub: return "SUB"
        case .main: return "MAIN"
        case .system: return "THIẾT LẬP"
        }
    }
}

/// The whole window: the top bar (it is also the window's title-bar area), warning / error banners,
/// the screen (pages for the selected channel and the buses), a draggable divider, then the console
/// row (8 channel strips, scrollable when the window is narrow, + FX return, MON, SUB, MAIN pinned
/// right). Sizes come from `MixerLayout` (see Layout.swift).
struct MixerView: View {
    @Environment(AppModel.self) private var model
    @Environment(DeviceManager.self) private var devices
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        GeometryReader { outer in
            VStack(spacing: 0) {
                TopBar(width: outer.size.width)
                if case .failed(let message) = engine.runState {
                    Banner(tag: "LỖI", message: message, color: Console.mute) {
                        BannerKey(title: "THIẾT LẬP") {
                            model.uiMode = .advanced
                            model.page = .setup
                        }
                    }
                }
                if model.isSimple && model.hiddenEffectsActive {
                    Banner(tag: "NÂNG CAO", message: "Đang bật hiệu ứng ở chế độ Nâng cao", color: Console.fx) {
                        BannerKey(title: "Mở Nâng cao") { model.uiMode = .advanced }
                    }
                }
                // Simple mode has no THIẾT LẬP page, where Advanced mode shows this next to the device.
                if model.isSimple, let out = devices.selectedOutput, out.uid != model.dismissedLatencyWarningUID,
                   let warning = out.wirelessLatencyWarning {
                    Banner(tag: "ĐỘ TRỄ", message: warning, color: Console.warn) {
                        BannerKey(title: "Đã hiểu") { model.dismissedLatencyWarningUID = out.uid }
                    }
                }
                if model.permission != .granted && engine.micEnabled && engine.channelRouting.contains(where: { $0.source.usesInterface }) {
                    PermissionBanner()
                }
                GeometryReader { geo in
                    MixerBody(size: geo.size)
                }
                .padding(EdgeInsets(top: 6, leading: 10, bottom: 10, trailing: 10))
            }
        }
        .background(Console.background)
        .overlayPreferenceValue(TourAnchorKey.self) { anchors in
            TourOverlay(guide: model.tour, anchors: anchors)
        }
        // The top bar sits in the (hidden) title bar.
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.colorScheme, .dark)
        .modifier(RemoveChannelAlert())
        .onChange(of: devices.selectedInputUID) { Task { await engine.applyRouting() } }
        .onChange(of: devices.selectedOutputUID) { Task { await engine.applyRouting() } }
        .onChange(of: engine.bufferSize) { Task { await engine.applyRouting() } }
        .onChange(of: devices.selectedSubOutputUID) { Task { await engine.applyRouting() } }
    }
}

private struct RemoveChannelAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { model.channelPendingRemoval != nil },
                                                  set: { if !$0 { model.channelPendingRemoval = nil } }),
                      presenting: model.channelPendingRemoval) { channel in
            Button("Xoá", role: .destructive) { model.removeChannel(channel) }
            Button("Huỷ", role: .cancel) {}
        } message: { _ in
            Text("Nguồn, EQ, hiệu ứng và mức fader của kênh này sẽ bị xoá. Scene đã lưu không đổi."
                 + (engine.isRunning ? " Âm thanh ngắt khoảng 1 giây." : ""))
        }
    }

    private var title: String {
        guard let i = model.channelPendingRemoval else { return "" }
        return "Xoá CH \(i + 1) · \(engine.mixer.channels[i].name)?"
    }
}

/// Screen, divider and console row for the area under the top bar.
private struct MixerBody: View {
    let size: CGSize
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        let bank = ChannelBank(routing: engine.channelRouting, mode: model.uiMode)
        let layout = MixerLayout(size: size, consoleFraction: model.consoleFraction, screenCollapsed: model.screenCollapsed, bank: bank)
        VStack(spacing: 0) {
            if !layout.screenCollapsed {
                ScreenView()
                    .frame(height: layout.screenHeight, alignment: .top)
                    .clipped()
            }
            if layout.showsHandle { SplitHandle(layout: layout, area: size.height) }
            ConsoleRow(layout: layout, bank: bank)
                .frame(height: layout.consoleHeight, alignment: .top)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
    }
}

/// Divider between screen and console: drag to resize (remembered), double-click or the button to
/// hide / show the screen.
private struct SplitHandle: View {
    let layout: MixerLayout
    let area: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        let collapsed = layout.screenCollapsed
        ZStack {
            Capsule().fill(Color.white.opacity(collapsed ? 0.08 : 0.2)).frame(width: 48, height: 4)
            HStack {
                Spacer()
                Button {
                    model.toggleScreen()
                } label: {
                    Label(collapsed ? "HIỆN MÀN HÌNH" : "ẨN MÀN HÌNH", systemImage: collapsed ? "chevron.down" : "chevron.up")
                        .font(Console.labelFont(9, weight: .bold))
                        .foregroundStyle(Console.label)
                        .padding(.horizontal, 6)
                        .frame(height: MixerLayout.handleHeight - 2)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.06)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)
                .help(collapsed ? "Hiện lại màn hình (trang chỉnh)" : "Ẩn màn hình để fader dài hơn (nhấp đúp vạch chia cũng được)")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: MixerLayout.handleHeight)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    guard !collapsed else { return }
                    let key = "split"
                    let start = DragMemory.start[key] ?? Float(layout.consoleHeight)
                    if DragMemory.start[key] == nil { DragMemory.start[key] = start }
                    let r = MixerLayout.consoleRange(area: area)
                    let h = min(r.upperBound, max(r.lowerBound, CGFloat(start) - g.translation.height))
                    if area > 0 { model.consoleFraction = Double(h / area) }
                }
                .onEnded { _ in
                    DragMemory.start["split"] = nil
                    model.saveLayout()
                }
        )
        .onTapGesture(count: 2) { model.toggleScreen() }
        .onHover { inside in
            if inside { (collapsed ? NSCursor.arrow : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
        }
        .help(collapsed ? "Nhấp đúp để hiện màn hình" : "Kéo để chia màn hình / bàn mixer. Nhấp đúp = ẩn màn hình.")
    }
}

// MARK: - Top bar

/// Transport, safety, scene and health, in the window's title-bar area (52 pt, traffic lights inside).
/// Left: wordmark · START / STOP · MIC · state light · MUTE ALL · PANIC. Right: scene · health
/// (TRỄ, CPU, DROP → DEBUG page) · IN → OUT route (→ SETUP page) · remote · Thiết lập · minimise.
private struct TopBar: View {
    let width: CGFloat
    static let height: CGFloat = 52

    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(PresetStore.self) private var store
    @Environment(RemoteControl.self) private var remote

    private var tier: TopBarTier { TopBarTier(width: width) }

    var body: some View {
        let content = TopBarContent(width: width, remoteShown: remote.isEnabled, mode: model.uiMode)
        let narrow = tier == .narrow
        let advanced = content.mode == .advanced
        HStack(spacing: TopBarMetrics.spacing(tier)) {
            if content.wordmark { wordmark.padding(.trailing, 2) }
            startKey.tourAnchor(.start)
            MicSwitch(width: TopBarMetrics.micWidth(tier), showIcon: !narrow).tourAnchor(.mic)
            if content.separators { separator }
            stateLight
            safetyKey(engine.isMuted ? "MUTED ALL" : "MUTE ALL", cap: content.keyCaps ? "Space" : nil, lit: engine.isMuted) { engine.toggleMute() }
                .help("Tắt tất cả: loa chính, sub và monitor (Space)")
                .tourAnchor(.muteAll)
            if advanced {
                safetyKey("PANIC", cap: content.keyCaps ? "Esc" : nil, lit: false) { engine.panicMute() }
                    .help("Mute ngay lập tức (Esc)")
            }
            RecordKey(tier: tier, keyCap: content.keyCaps).tourAnchor(.record)

            Spacer(minLength: 0)

            if advanced { sceneControls(content) }
            if content.separators { separator }

            health
            if content.route { route }
            if content.remoteShown { remoteIndicator(label: content.remoteLabel) }
            ModeSwitch(label: content.modeLabel).tourAnchor(.modeSwitch)
            if advanced {
                BarKey(lit: model.page.context == .system && model.page != .presets, help: "Thiết lập: thiết bị, kết nối và chẩn đoán") { model.page = .setup } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .semibold))
                }
            }
            BarKey(lit: false, help: "Thu nhỏ vào thanh menu — âm thanh vẫn chạy, điều chỉnh nhanh từ icon trên thanh menu") {
                model.minimizeToMenuBar()
            } label: {
                Image(systemName: "menubar.arrow.up.rectangle").font(.system(size: 12, weight: .semibold))
            }
            .tourAnchor(.minimize)
        }
        .padding(.leading, model.fullScreen ? 12 : TopBarMetrics.trafficLights + (narrow ? 4 : 8))
        .padding(.trailing, narrow ? 8 : 12)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.165, green: 0.165, blue: 0.173), Color(red: 0.114, green: 0.114, blue: 0.118)],
                               startPoint: .top, endPoint: .bottom)
                // Title-bar behaviour for the whole bar: drag = move the window, double-click = zoom.
                if !Snapshot.isRendering { WindowTitleArea() }
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).allowsHitTesting(false) }
        .overlay(alignment: .bottom) { Rectangle().fill(Console.edge).frame(height: 1).allowsHitTesting(false) }
    }

    @ViewBuilder private func sceneControls(_ content: TopBarContent) -> some View {
        if content.sceneCaption { caption("SCENE") }
        scenePicker
        if model.presetModified {
            if content.modifiedTag {
                Text("đã sửa").font(Console.labelFont(10, weight: .bold)).tracking(0.8).textCase(.uppercase)
                    .foregroundStyle(Console.warn).fixedSize()
                    .padding(.horizontal, 4).frame(height: 15)
                    .background(RoundedRectangle(cornerRadius: 2).fill(Console.warn.opacity(0.14)))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.warn.opacity(0.5), lineWidth: 1))
                    .help("Scene đã sửa (chưa lưu)")
            } else {
                Circle().fill(Console.warn).frame(width: 7, height: 7).help("Scene đã sửa (chưa lưu)")
            }
        }
        if !content.saveLabel {
            BarKey(lit: model.page == .presets, help: "Lưu scene…") { model.page = .presets } label: {
                Image(systemName: "square.and.arrow.down").font(.system(size: 12, weight: .semibold))
            }
        } else {
            BarKey(lit: model.page == .presets, help: "Lưu scene…") { model.page = .presets } label: {
                Text("Lưu…").font(Console.labelFont(12, weight: .bold)).tracking(0.8).textCase(.uppercase).fixedSize()
                    .padding(.horizontal, 3)
            }
        }
    }

    private var wordmark: some View {
        (Text("MUZIC").foregroundStyle(Console.value) + Text("BOX").foregroundStyle(Console.lcd))
            .font(Console.labelFont(18, weight: .bold)).tracking(2.2)
            .fixedSize().allowsHitTesting(false)
    }

    private var separator: some View {
        Rectangle().fill(Console.edge).frame(width: 1, height: 28)
            .overlay(alignment: .trailing) { Rectangle().fill(Color.white.opacity(0.06)).frame(width: 1).offset(x: 1) }
            .padding(.horizontal, 2)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Console.labelFont(10)).tracking(0.9).foregroundStyle(Console.label).fixedSize()
    }

    /// START = solid green key; STOP (running or starting) = flat outlined key.
    private var startKey: some View {
        let active = engine.isRunning || engine.isBusy
        let narrow = tier == .narrow
        return Button {
            Task { await engine.toggleRunning() }
        } label: {
            HStack(spacing: 6) {
                if !narrow { Image(systemName: active ? "stop.fill" : "play.fill").font(.system(size: 9)) }
                Text(active ? "STOP" : "START").font(Console.labelFont(13, weight: .bold)).tracking(1.2)
            }
            .foregroundStyle(active ? Console.text2 : Console.keyText)
            .frame(width: TopBarMetrics.startKeyWidth(tier), height: 28)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 3).fill(Console.strip)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Console.s4, lineWidth: 1))
                } else {
                    KeyFace(lit: true, color: Console.ok)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .help(active ? "Dừng âm thanh" : "Bắt đầu chạy âm thanh")
    }

    private var stateLight: some View {
        let compact = tier == .narrow
        return Group {
            switch engine.runState {
            case .stopped: StateLight(text: "ĐÃ DỪNG", color: Console.label, compact: compact)
            case .starting: StateLight(text: "ĐANG MỞ…", color: Console.warn, compact: compact)
            case .running:
                if engine.isMuted {
                    StateLight(text: "MUTED", color: Console.mute, compact: compact)
                } else {
                    StateLight(text: "ON AIR", color: Console.ok, compact: compact)
                }
            case .failed: StateLight(text: "LỖI", color: Console.mute, solid: true, compact: compact)
            }
        }
        .fixedSize()
        .allowsHitTesting(false)
    }

    /// MUTE ALL / PANIC: a large key with its keyboard key-cap (the cap is dropped below `wide`).
    private func safetyKey(_ title: String, cap: String?, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title).font(Console.labelFont(13, weight: .bold)).tracking(tier == .narrow ? 0.6 : 1.2).fixedSize()
                if let cap { KeyCap(text: cap, lit: lit) }
            }
            .foregroundStyle(lit ? Console.keyText : Console.value)
            .padding(.horizontal, tier == .narrow ? 7 : 10)
            .frame(height: 28)
            .background(KeyFace(lit: lit, color: Console.mute))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
    }

    private var scenePicker: some View {
        ConsoleMenu {
            Section("Có sẵn") { ForEach(PresetStore.builtIns) { sceneItem($0.name) } }
            if !store.userPresets.isEmpty {
                Section("Của tôi") { ForEach(store.userPresets) { sceneItem($0.name) } }
            }
        } label: {
            ConsoleMenuLabel(text: model.currentPresetName, large: true)
        }
        .frame(minWidth: TopBarMetrics.sceneMin, idealWidth: 168, maxWidth: 168)
        .layoutPriority(-1)
        .help("Scene / preset")
    }

    private func sceneItem(_ name: String) -> some View {
        Button((name == model.currentPresetName ? "✓ " : "") + name) { model.loadPreset(name) }
    }

    /// TRỄ · CPU · DROP; a click opens the DEBUG page.
    private var health: some View {
        HStack(spacing: tier == .narrow ? 6 : 10) {
            Button { model.show(.debug) } label: {
                let ms = engine.session?.estimatedLatencyMs
                Indicator("TRỄ", ms.map { String(format: "%.1f ms", $0) } ?? "–",
                          color: ms.map { $0 < 15 ? Console.ok : Console.warn } ?? Console.label)
                    .fixedSize()
            }
            .buttonStyle(.plain).focusable(false)
            .help(devices.selectedOutput?.wirelessLatencyWarning ?? "Độ trễ ước tính của đường âm thanh")
            Button { model.show(.debug) } label: {
                Live { CPUMeter(load: engine.stats.cpuLoad, live: { (engine.live.cpuLoad, engine.live.cpuPeak) }, width: TopBarMetrics.cpuWidth(tier)) }
            }
            .buttonStyle(.plain).focusable(false)
            Button { model.show(.debug) } label: {
                Live {
                    let drops = engine.stats.discontinuities + engine.stats.overloads
                    Indicator("DROP", "\(drops)", color: drops > 0 ? Console.mute : Console.value).fixedSize()
                }
            }
            .buttonStyle(.plain).focusable(false)
        }
    }

    /// "<input> → <output>" ("MIC OFF" for the input while the mic is off); a click opens SETUP.
    /// Long device names are shortened; the text truncates further when the bar is tight.
    private var route: some View {
        let input = engine.micEnabled ? devices.selectedInput?.name ?? (devices.inputMissing ? "Đã rút" : "—") : "MIC OFF"
        let output = devices.selectedOutput?.name ?? (devices.outputMissing ? "Đã rút" : "—")
        return Button { model.show(.setup) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text("IN → OUT").font(Console.labelFont(10)).tracking(0.9).foregroundStyle(Console.label).fixedSize()
                (Text(Self.short(input)).foregroundStyle(engine.micEnabled ? Console.value : Console.warn)
                    + Text(" → " + Self.short(output)).foregroundStyle(Console.value))
                    .font(Console.monoFont(11)).lineLimit(1).truncationMode(.tail)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .layoutPriority(-2)
        .help("IN: \(input) · OUT: \(output)" + (model.isSimple ? "" : " — bấm để mở Thiết lập"))
    }

    /// A device name cut to `limit` characters for the route readout (the tooltip has the full names).
    static func short(_ name: String, limit: Int = 14) -> String {
        name.count > limit ? String(name.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…" : name
    }

    private func remoteIndicator(label: Bool) -> some View {
        let connected = remote.clients > 0
        return Button { model.page = .setup } label: {
            HStack(spacing: 5) {
                Image(systemName: "iphone").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(connected ? Console.ok : Console.text2)
                Text(connected ? (label ? "\(remote.clients) máy" : "\(remote.clients)") : (label ? "chờ" : "–"))
                    .font(Console.monoFont(10)).foregroundStyle(connected ? Console.value : Console.label).fixedSize()
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 3).fill(Console.well))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Console.edge, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .help("REMOTE: " + (connected ? "\(remote.clients) máy" : "chờ"))
    }
}

/// Square-ish key of the top bar (icon or short text), lit in the LCD accent when its page is open.
private struct BarKey<Label: View>: View {
    let lit: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(lit ? Console.keyText : Console.value)
                .frame(minWidth: 18)
                .padding(.horizontal, 5)
                .frame(height: 28)
                .background(KeyFace(lit: lit, color: Console.lcd))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .help(help)
    }
}

/// "Nâng cao" switch: simple ↔ advanced. Switching only changes what is shown, never the mix.
private struct ModeSwitch: View {
    let label: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let on = !model.isSimple
        let toggle = TopBarMetrics.modeToggle
        Button {
            model.uiMode = on ? .simple : .advanced
        } label: {
            HStack(spacing: 6) {
                if label {
                    Text("Nâng cao").font(Console.labelFont(12, weight: .bold)).tracking(0.8).textCase(.uppercase).fixedSize()
                }
                Capsule().fill(on ? Console.lcd : Console.s4)
                    .frame(width: toggle.width, height: toggle.height)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle().fill(on ? Console.keyText : Console.value).frame(width: toggle.height - 2, height: toggle.height - 2).padding(1)
                    }
            }
            .foregroundStyle(on ? Console.value : Console.text2)
            .frame(width: TopBarMetrics.modeSwitchWidth(label: label), height: 28)
            .background(RoundedRectangle(cornerRadius: 3).fill(Console.well))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Console.edge, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .help(on ? "Tắt Nâng cao: chỉ hiện các nút cơ bản, âm thanh đang phát giữ nguyên"
                 : "Bật Nâng cao: hiện đủ bàn mixer, hiệu ứng và trang chỉnh")
        .accessibilityLabel("Nâng cao")
        .accessibilityValue(on ? "Bật" : "Tắt")
    }
}

/// Small horizontal VU for the audio CPU load (render time / buffer period; 100% = dropouts).
private struct CPUMeter: View {
    /// For the number (≈10 Hz, observed).
    let load: Float
    /// For the bar (30 Hz, unobserved): load and recent peak.
    let live: () -> (Float, Float)
    var width: CGFloat = 58

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text("CPU").font(Console.labelFont(10)).tracking(0.9).foregroundStyle(Console.label)
                Text(String(format: load < 0.1 ? "%.1f%%" : "%.0f%%", load * 100))
                    .font(Console.monoFont(10))
                    .foregroundStyle(load > 0.7 ? Console.mute : load > 0.5 ? Console.warn : Console.value)
                    .lineLimit(1).fixedSize()
            }
            FastHBar(read: { let v = live(); return (CGFloat(v.0), CGFloat(v.1)) },
                     colors: [Console.ok, Console.ok, Console.meterMid, Console.mute], height: 5)
                .frame(width: width, height: 5)
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
        .help("CPU âm thanh: thời gian xử lý so với thời gian một buffer. 100% = rớt tiếng. Vạch trắng = đỉnh gần đây.")
    }
}

/// MIC ON/OFF ("mic eject"). OFF = MuzicBox does not open the mic device at all (no orange indicator);
/// app audio, sub and main keep working. Switching while running restarts the audio (~1 s).
/// ON = solid key in the input colour with dark text; OFF = neutral key.
struct MicSwitch: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    var height: CGFloat = 28
    var width: CGFloat = 84
    var showIcon = true

    var body: some View {
        let on = engine.micEnabled
        Button {
            model.setMicEnabled(!on)
        } label: {
            HStack(spacing: 5) {
                if showIcon { Image(systemName: on ? "mic.fill" : "mic.slash.fill").font(.system(size: 10)) }
                Text(on ? "MIC ON" : "MIC OFF").font(Console.labelFont(13, weight: .bold)).tracking(showIcon ? 1.2 : 0.6).fixedSize()
            }
            .foregroundStyle(on ? Console.keyText : Console.text2)
            .frame(width: width, height: height)
            .background(KeyFace(lit: on, color: Console.input))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .help(on ? "Tắt mic: MuzicBox sẽ không mở thiết bị micro (đèn mic cam tắt). App, sub và loa vẫn chạy."
                 : "Bật mic: mở lại interface cho các kênh dùng ngõ vào (âm thanh khởi động lại ~1 s)")
    }
}

/// Top-bar readout: silk-screen caption over a mono value.
private struct Indicator: View {
    let title: String
    let value: String
    var color: Color = Console.value
    init(_ title: String, _ value: String, color: Color = Console.value) {
        self.title = title
        self.value = value
        self.color = color
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(Console.labelFont(10)).tracking(0.9).foregroundStyle(Console.label)
            Text(value).font(Console.monoFont(11)).foregroundStyle(color).lineLimit(1)
        }
        .contentShape(Rectangle())
        .help("\(title): \(value)")
    }
}

/// Gives the top bar the behaviour of a title bar (drag = move the window, double-click = zoom or
/// minimise as set in System Settings) and configures its window once: hidden title, content under
/// the title bar, and an empty unified toolbar so the title-bar strip is as tall as the bar (52 pt)
/// with the traffic lights centred in it.
private struct WindowTitleArea: NSViewRepresentable {
    func makeNSView(context: Context) -> TitleAreaView { TitleAreaView() }
    func updateNSView(_ v: TitleAreaView, context: Context) { v.configureWindow() }
}

final class TitleAreaView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureWindow()
    }

    func configureWindow() {
        guard let w = window else { return }
        if w.titleVisibility != .hidden { w.titleVisibility = .hidden }
        if !w.titlebarAppearsTransparent { w.titlebarAppearsTransparent = true }
        if !w.styleMask.contains(.fullSizeContentView) { w.styleMask.insert(.fullSizeContentView) }
        // Only the bar moves the window, not the gaps between strips.
        if w.isMovableByWindowBackground { w.isMovableByWindowBackground = false }
        if w.toolbar == nil, !w.styleMask.contains(.fullScreen) {
            let bar = NSToolbar(identifier: "MuzicBoxTitleBar")
            bar.showsBaselineSeparator = false
            w.toolbar = bar
            w.toolbarStyle = .unified
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let w = window else { return }
        if event.clickCount == 2 {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": w.performMiniaturize(nil)
            case "None": break
            default: w.performZoom(nil)
            }
        } else {
            w.performDrag(with: event)
        }
    }
}

/// Horizontal scrolling for the channel strips. While rendering a snapshot (ImageRenderer cannot draw
/// an NSScrollView) the content is laid out unscrolled and clipped to the viewport, like the scroll
/// view at offset 0.
struct HScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        if Snapshot.isRendering {
            Color.clear
                .overlay(alignment: .topLeading) { content().fixedSize(horizontal: true, vertical: false) }
                .clipped()
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                content().frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            }
        }
    }
}

// MARK: - Banners

/// Full-width banner under the top bar: a status tag, the message, then action keys. Red for an
/// engine failure, orange for warnings.
private struct Banner<Actions: View>: View {
    let tag: String
    let message: String
    let color: Color
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 10) {
            ConsoleTag(text: tag, color: color)
            Text(message).font(.system(size: 12, weight: .medium)).foregroundStyle(Console.value)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .help(message)
            Spacer(minLength: 8)
            actions()
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 34)
        .background { ZStack { Console.well; color.opacity(0.16) } }
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
        .overlay(alignment: .bottom) { Rectangle().fill(Console.edge).frame(height: 1) }
    }
}

/// Small moulded key inside a banner.
private struct BannerKey: View {
    let title: String
    let action: () -> Void

    var body: some View {
        LitButton(title: title, lit: false, height: 22, action: action).fixedSize()
    }
}

/// Orange banner while a channel needs the mic and the app has no mic permission.
private struct PermissionBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Banner(tag: "QUYỀN MIC", message: "Quyền micro: \(model.permission.rawValue)", color: Console.warn) {
            if model.permission == .notDetermined {
                BannerKey(title: "Xin quyền mic") { model.requestPermission() }
            } else {
                BannerKey(title: "Mở System Settings") { NSWorkspace.shared.open(MicPermission.settingsURL) }
            }
        }
    }
}
