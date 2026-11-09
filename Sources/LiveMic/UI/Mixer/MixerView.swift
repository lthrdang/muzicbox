import AppKit
import LiveMicCore
import SwiftUI

/// Pages of the console's screen. Channel pages edit the selected channel (`AppModel.selectedChannel`).
enum MixerPage: String, CaseIterable, Identifiable {
    case setup, input, preamp, feedback, tune, eq, comp, fx, monitor, sub, mainEQ, main, presets, debug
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
        case .fx: return "FX"
        case .monitor: return "MON"
        case .sub: return "SUB"
        case .mainEQ: return "MAIN EQ"
        case .main: return "MAIN"
        case .presets: return "PRESET"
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
        case .fx: return Console.fx
        case .monitor: return Console.mon
        case .sub: return Console.sub
        case .mainEQ: return Console.main
        case .main: return Console.main
        case .presets: return Color.white
        case .debug: return Color.gray
        }
    }
}

/// The whole window: top bar, the screen (pages for the selected channel and the buses), a draggable
/// divider, then the console row (8 channel strips, scrollable when the window is narrow, + FX return,
/// MON, SUB, MAIN pinned right). Sizes come from `MixerLayout` (see Layout.swift).
struct MixerView: View {
    @Environment(AppModel.self) private var model
    @Environment(DeviceManager.self) private var devices
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        GeometryReader { outer in
            VStack(spacing: 8) {
                TopBar(tier: TopBarTier(width: outer.size.width))
                if model.permission != .granted && engine.micEnabled && engine.channelRouting.contains(where: { $0.source.usesInterface }) {
                    PermissionBanner()
                }
                GeometryReader { geo in
                    MixerBody(size: geo.size)
                }
            }
        }
        .padding(10)
        .background(Console.background)
        .environment(\.colorScheme, .dark)
        .onChange(of: devices.selectedInputUID) { Task { await engine.applyRouting() } }
        .onChange(of: devices.selectedOutputUID) { Task { await engine.applyRouting() } }
        .onChange(of: engine.bufferSize) { Task { await engine.applyRouting() } }
        .onChange(of: devices.selectedSubOutputUID) { Task { await engine.applyRouting() } }
    }
}

/// Screen, divider and console row for the area under the top bar.
private struct MixerBody: View {
    let size: CGSize
    @Environment(AppModel.self) private var model

    var body: some View {
        let layout = MixerLayout(size: size, consoleFraction: model.consoleFraction, screenCollapsed: model.screenCollapsed)
        VStack(spacing: 0) {
            if !layout.screenCollapsed {
                ScreenView(roomy: layout.screenHeight >= MixerLayout.screenRoomy)
                    .frame(height: layout.screenHeight, alignment: .top)
                    .clipped()
            }
            SplitHandle(layout: layout, area: size.height)
            ConsoleRow(layout: layout)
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
                        .font(.system(size: 8, weight: .bold))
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

private struct TopBar: View {
    let tier: TopBarTier
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(PresetStore.self) private var store
    @Environment(RemoteControl.self) private var remote

    var body: some View {
        let nameWidth: CGFloat = tier == .wide ? 130 : 110
        HStack(spacing: tier == .narrow ? 8 : 10) {
            Text("MUZICBOX").font(.system(size: 16, weight: .black)).foregroundStyle(Console.main).fixedSize()
            Button {
                Task { await engine.toggleRunning() }
            } label: {
                Label(engine.isRunning || engine.isBusy ? "STOP" : "START",
                      systemImage: engine.isRunning || engine.isBusy ? "stop.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 84, height: 26)
                    .foregroundStyle(engine.isRunning ? Color.white : Color.black)
                    .background(RoundedRectangle(cornerRadius: 5).fill(engine.isRunning || engine.isBusy ? Color.gray.opacity(0.5) : Color.green))
            }
            .buttonStyle(.plain).focusable(false)
            statusPill
            MicSwitch()

            Divider().frame(height: 20)
            if tier >= .regular {
                Indicator("IN", engine.micEnabled ? devices.selectedInput?.name ?? "—" : "MIC OFF",
                          color: engine.micEnabled ? Console.value : .orange, maxWidth: nameWidth)
                Indicator("OUT", devices.selectedOutput?.name ?? "—", maxWidth: nameWidth)
            }
            if tier == .wide {
                OutputsMenu(maxWidth: nameWidth)
            }
            if let s = engine.session {
                Indicator("TRỄ", String(format: "%.1f ms", s.estimatedLatencyMs), color: s.estimatedLatencyMs < 15 ? .green : .orange)
                    .fixedSize()
                if tier == .wide {
                    Indicator("SR/BUF", String(format: "%.0fk / %d", s.sampleRate / 1000, s.bufferFrames)).fixedSize()
                }
            }
            Live { CPUMeter(load: engine.stats.cpuLoad, live: { (engine.live.cpuLoad, engine.live.cpuPeak) }) }
            Live {
                let drops = engine.stats.discontinuities + engine.stats.overloads
                Indicator("DROP", "\(drops)", color: drops > 0 ? .red : Console.value).fixedSize()
            }
            if remote.isEnabled {
                Indicator("REMOTE", remote.clients == 0 ? "chờ" : "\(remote.clients) máy",
                          color: remote.clients > 0 ? .green : Console.value)
                    .fixedSize()
                    .onTapGesture { model.page = .setup }
            }

            Spacer(minLength: 4)

            // Scene / preset
            if tier == .wide {
                Text("SCENE").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label).fixedSize()
            }
            Picker("Preset", selection: Binding(get: { model.currentPresetName }, set: { model.loadPreset($0) })) {
                Section("Có sẵn") { ForEach(PresetStore.builtIns) { Text($0.name).tag($0.name) } }
                if !store.userPresets.isEmpty {
                    Section("Của tôi") { ForEach(store.userPresets) { Text($0.name).tag($0.name) } }
                }
            }
            .labelsHidden().frame(width: tier == .wide ? 170 : tier == .regular ? 150 : 130).controlSize(.small)
            .help("Scene / preset")
            if model.presetModified {
                if tier == .narrow {
                    Circle().fill(Color.orange).frame(width: 7, height: 7).help("Scene đã sửa (chưa lưu)")
                } else {
                    Text("đã sửa").font(.caption).foregroundStyle(.orange).fixedSize()
                }
            }
            if tier == .narrow {
                Button {
                    model.page = .presets
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .controlSize(.small).focusable(false)
                .help("Lưu scene…")
            } else {
                Button("Lưu…") { model.page = .presets }.controlSize(.small).focusable(false).fixedSize()
            }
            Button {
                model.minimizeToMenuBar()
            } label: {
                Image(systemName: "menubar.arrow.up.rectangle")
            }
            .controlSize(.small).focusable(false)
            .help("Thu nhỏ vào thanh menu — âm thanh vẫn chạy, điều chỉnh nhanh từ icon trên thanh menu")
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 6).fill(Console.strip))
        .overlay(alignment: .bottomLeading) {
            if case .failed(let message) = engine.runState {
                Text(message).font(.callout).foregroundStyle(.red).padding(.horizontal, 10)
                    .background(Console.background).offset(y: 18)
            }
        }
    }

    @ViewBuilder private var statusPill: some View {
        let (text, color): (String, Color) = {
            switch engine.runState {
            case .stopped: return ("ĐÃ DỪNG", .gray)
            case .starting: return ("ĐANG MỞ…", .orange)
            case .running: return (engine.isMuted ? "MUTED" : "ON AIR", engine.isMuted ? .orange : .red)
            case .failed: return ("LỖI", .red)
            }
        }()
        Text(text)
            .font(.system(size: 11, weight: .heavy))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(engine.isRunning && !engine.isMuted ? 0.9 : 0.2), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(engine.isRunning && !engine.isMuted ? Color.white : color)
    }
}

/// Small horizontal VU for the audio CPU load (render time / buffer period; 100% = dropouts).
private struct CPUMeter: View {
    /// For the number (≈10 Hz, observed).
    let load: Float
    /// For the bar (30 Hz, unobserved): load and recent peak.
    let live: () -> (Float, Float)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("CPU").font(.system(size: 8, weight: .bold)).foregroundStyle(Console.label)
                Text(String(format: load < 0.1 ? "%.1f%%" : "%.0f%%", load * 100))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(load > 0.7 ? .red : load > 0.5 ? .yellow : Console.value)
                    .frame(width: 36, alignment: .leading)
            }
            FastHBar(read: { let v = live(); return (CGFloat(v.0), CGFloat(v.1)) },
                     colors: [.green, .green, .yellow, .red], height: 6)
                .frame(width: 64, height: 6)
        }
        .frame(width: 64)
        .help("CPU âm thanh: thời gian xử lý so với thời gian một buffer. 100% = rớt tiếng. Vạch trắng = đỉnh gần đây.")
    }
}

/// MIC ON/OFF ("mic eject"). OFF = MuzicBox does not open the mic device at all (no orange indicator);
/// app audio, sub and main keep working. Switching while running restarts the audio (~1 s).
struct MicSwitch: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    var height: CGFloat = 26

    var body: some View {
        let on = engine.micEnabled
        Button {
            model.setMicEnabled(!on)
        } label: {
            Label(on ? "MIC ON" : "MIC OFF", systemImage: on ? "mic.fill" : "mic.slash.fill")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 84, height: height)
                .foregroundStyle(on ? Color.black : Color.white)
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? Console.input : Color.gray.opacity(0.5)))
        }
        .buttonStyle(.plain).focusable(false)
        .help(on ? "Tắt mic: MuzicBox sẽ không mở thiết bị micro (đèn mic cam tắt). App, sub và loa vẫn chạy."
                 : "Bật mic: mở lại interface cho các kênh dùng ngõ vào (âm thanh khởi động lại ~1 s)")
    }
}

private struct Indicator: View {
    let title: String
    let value: String
    var color: Color = Console.value
    var maxWidth: CGFloat = 130
    init(_ title: String, _ value: String, color: Color = Console.value, maxWidth: CGFloat = 130) {
        self.title = title
        self.value = value
        self.color = color
        self.maxWidth = maxWidth
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 8, weight: .bold)).foregroundStyle(Console.label)
            Text(value).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(color).lineLimit(1)
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
        .help("\(title): \(value)")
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
                content().padding(.bottom, MixerLayout.scrollerInset)
            }
        }
    }
}

/// Top-bar menu for the extra outputs: MONITOR device, SUB device and what feeds the sub.
private struct OutputsMenu: View {
    var maxWidth: CGFloat = 130
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                deviceItems(selected: devices.selectedMonitorOutputUID) { model.setMonitorDevice($0) }
            } label: {
                label("MON", devices.selectedMonitorOutput?.name ?? "không dùng", engine.monitorStatus == nil ? Console.mon : .orange)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help(engine.monitorStatus ?? "Thiết bị MONITOR (tai nghe / loa kiểm âm) cho bus MON")
            Menu {
                deviceItems(selected: devices.selectedSubOutputUID) { model.setSubDevice($0) }
                Section("Nguồn sub") {
                    ForEach(SubOutSettings.SubSource.allCases, id: \.self) { src in
                        Button((engine.sub.source == src ? "✓ " : "") + src.label) { engine.sub.source = src }
                    }
                }
            } label: {
                label("SUB", (devices.selectedSubOutput?.name ?? "không dùng") + (engine.sub.source == .aux ? " · AUX" : " · X-OVER"),
                      engine.subStatus == nil ? Console.sub : .orange)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help(engine.subStatus ?? "Thiết bị SUB và nguồn: crossover từ MAIN hoặc bus SUB (send của kênh)")
        }
    }

    private func label(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title + " ▾").font(.system(size: 8, weight: .bold)).foregroundStyle(Console.label)
            Text(value).font(.system(size: 11, weight: .medium)).foregroundStyle(color).lineLimit(1)
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
    }

    @ViewBuilder
    private func deviceItems(selected: String?, set: @escaping (String?) -> Void) -> some View {
        Button((selected == nil ? "✓ " : "") + "Không dùng") { set(nil) }
        ForEach(devices.outputDevices.filter { $0.uid != devices.selectedOutputUID && !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }) { d in
            Button((selected == d.uid ? "✓ " : "") + d.name) { set(d.uid) }
        }
    }
}

private struct PermissionBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("Quyền micro: \(model.permission.rawValue)")
            if model.permission == .notDetermined {
                Button("Xin quyền mic") { model.requestPermission() }
            } else {
                Button("Mở System Settings") { NSWorkspace.shared.open(MicPermission.settingsURL) }
            }
            Spacer()
        }
        .padding(8)
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
    }
}
