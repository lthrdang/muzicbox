import AppKit
import MuzicBoxCore
import SwiftUI

/// Menu-bar icon: muted / running / stopped at a glance.
struct MenuBarIcon: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        Image(systemName: engine.isMuted ? "speaker.slash.fill" : (engine.isRunning ? "slider.vertical.3" : "slider.horizontal.below.rectangle"))
    }
}

/// Quick mixer in the menu bar: transport, MIC · MUTE ALL · PANIC (same order as the top bar), MAIN
/// and a mini row per channel with a source, the remote and volume-key switches, scene and footer keys.
struct QuickMixerView: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(RemoteControl.self) private var remote
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var engine = engine
        VStack(spacing: 10) {
            // Header: wordmark, state light, CPU, START/STOP
            HStack(spacing: 8) {
                (Text("MUZIC").foregroundStyle(Console.value) + Text("BOX").foregroundStyle(Console.lcd))
                    .font(Console.labelFont(16, weight: .bold)).tracking(1.8).fixedSize()
                stateLight
                Spacer(minLength: 0)
                Live {
                    Text(String(format: "CPU %.1f%%", engine.stats.cpuLoad * 100))
                        .font(Console.monoFont(10)).foregroundStyle(Console.label).fixedSize()
                }
                startKey
            }

            // MIC · MUTE ALL · PANIC
            HStack(spacing: 6) {
                MicSwitch(height: 28, width: 104)
                LitButton(title: engine.isMuted ? "MUTED ALL" : "MUTE ALL", lit: engine.isMuted, color: Console.mute, height: 28) {
                    engine.toggleMute()
                }
                .help("Tắt tất cả: loa chính, sub và monitor (Space)")
                LitButton(title: "PANIC", lit: false, color: Console.mute, height: 28) { engine.panicMute() }
                    .help("Mute ngay mọi đường ra (Esc)")
            }

            // MAIN master + one mini row per channel that has a source (+ SUB / MON when a device is set)
            VStack(spacing: 4) {
                MiniRow(title: "MAIN", color: Console.main, value: $engine.masterVolumeDb, taper: .master,
                        meter: { engine.live.output }, muted: engine.mainOutMuted, muteTitle: "OUT") { engine.mainOutMuted.toggle() }
                let active = engine.channelRouting.indices.filter { !engine.channelRouting[$0].source.isOff }
                if active.isEmpty {
                    Hint("Chưa kênh nào có nguồn — mở mixer để chọn.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(active, id: \.self) { i in
                    let src = engine.channelRouting[i].source
                    MiniRow(title: "\(i + 1) \(engine.mixer.channels[i].name)", color: StripStyle.color(src),
                            value: $engine.channelRouting[i].faderDb, taper: .channel,
                            meter: { engine.live.channels[i].output }, muted: engine.channelRouting[i].muted) {
                        engine.channelRouting[i].muted.toggle()
                    }
                    .opacity(src.usesInterface && !engine.micEnabled ? 0.45 : 1)
                }
                if devices.selectedSubOutputUID != nil {
                    MiniRow(title: "SUB", color: Console.sub, value: $engine.sub.levelDb, taper: .channel,
                            meter: { engine.live.sub }, muted: engine.sub.muted) { engine.sub.muted.toggle() }
                        .opacity(engine.sub.enabled && engine.subActive ? 1 : 0.45)
                }
                if devices.selectedMonitorOutputUID != nil {
                    MiniRow(title: "MON", color: Console.mon, value: $engine.monitorLevelDb, taper: .channel,
                            meter: { engine.live.buses.monitor }, muted: engine.monitorMuted) { engine.monitorMuted.toggle() }
                        .opacity(engine.monitorActive ? 1 : 0.45)
                }
            }

            rule
            // Browser remote on/off (LAN)
            HStack(alignment: .center, spacing: 8) {
                SlideSwitch(isOn: Binding(get: { remote.isEnabled }, set: { on in Task { await remote.setEnabled(on) } }))
                switchLabel("Điều khiển web")
                Spacer(minLength: 0)
                if remote.isEnabled {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(remote.urls.first ?? "chưa có mạng LAN")
                            .font(Console.monoFont(10)).foregroundStyle(Console.value).textSelection(.enabled)
                        Text("PIN \(remote.pin) · " + (remote.clients == 0 ? "chưa có máy" : "\(remote.clients) máy"))
                            .font(Console.monoFont(10)).foregroundStyle(remote.clients > 0 ? Console.ok : Console.label)
                    }
                } else {
                    Text("tắt").font(.system(size: 11)).foregroundStyle(Console.label)
                }
            }
            if let err = remote.lastError {
                Hint(err, color: Console.warn).frame(maxWidth: .infinity, alignment: .leading)
            }
            // Volume keys (F10/F11/F12) → MAIN master / MAIN OUT mute
            HStack(alignment: .center, spacing: 8) {
                SlideSwitch(isOn: Binding(get: { model.mediaKeys.isEnabled }, set: { model.mediaKeys.setEnabled($0) }))
                switchLabel("Phím âm lượng → MAIN")
                Spacer(minLength: 0)
                Text(mediaKeyText).font(.system(size: 11)).foregroundStyle(mediaKeyColor)
                    .multilineTextAlignment(.trailing)
            }
            rule
            HStack(spacing: 8) {
                ConsoleKey("Mở mixer") { model.showMainWindow(openWindow) }
                ConsoleMenu {
                    ForEach(model.presets.all) { p in
                        Button((p.name == model.currentPresetName ? "✓ " : "") + p.name) { model.loadPreset(p.name) }
                    }
                } label: {
                    ConsoleMenuLabel(text: model.currentPresetName)
                }
                .frame(maxWidth: .infinity)
                .help("Scene / preset")
                ConsoleKey("Thoát") { NSApp.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 360)
        .background(Console.background)
        .environment(\.colorScheme, .dark)
    }

    private var rule: some View {
        Rectangle().fill(Console.edge).frame(height: 1)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1).offset(y: 1) }
    }

    private func switchLabel(_ text: String) -> some View {
        Text(text).font(Console.labelFont(12, weight: .bold)).tracking(0.6).foregroundStyle(Console.text2).lineLimit(1).fixedSize()
    }

    /// START = solid green key; STOP (running or starting) = flat outlined key, as in the top bar.
    private var startKey: some View {
        let active = engine.isRunning || engine.isBusy
        return Button {
            Task { await engine.toggleRunning() }
        } label: {
            Text(active ? "STOP" : "START").font(Console.labelFont(12, weight: .bold)).tracking(1)
                .foregroundStyle(active ? Console.text2 : Console.keyText)
                .frame(width: 62, height: 24)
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

    @ViewBuilder private var stateLight: some View {
        switch engine.runState {
        case .stopped: StateLight(text: "ĐÃ DỪNG", color: Console.label, compact: true)
        case .starting: StateLight(text: "ĐANG MỞ…", color: Console.warn, compact: true)
        case .running:
            if engine.isMuted {
                StateLight(text: "MUTED", color: Console.mute, compact: true)
            } else {
                StateLight(text: "ON AIR", color: Console.ok, compact: true)
            }
        case .failed: StateLight(text: "LỖI", color: Console.mute, solid: true, compact: true)
        }
    }

    private var mediaKeyText: String {
        switch model.mediaKeys.status {
        case .off: return "tắt"
        case .waitingForPermission: return "chờ quyền Trợ năng…"
        case .failed: return "không bắt được phím"
        case .active: return engine.isRunning ? "±2 dB · ⌥⇧ ±0.5 dB" : "chờ START"
        }
    }

    private var mediaKeyColor: Color {
        switch model.mediaKeys.status {
        case .active: return engine.isRunning ? Console.ok : Console.label
        case .waitingForPermission, .failed: return Console.warn
        case .off: return Console.label
        }
    }
}

/// One compact menu-bar row: scribble-style name, console slider (fader taper) over a level meter,
/// level in an LCD window (red when muted), mute key.
private struct MiniRow: View {
    let title: String
    let color: Color
    @Binding var value: Float
    let taper: FaderTaper
    let meter: () -> MeterReading
    let muted: Bool
    var muteTitle = "M"
    let toggleMute: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(Console.labelFont(12, weight: .bold)).tracking(0.6).textCase(.uppercase)
                .foregroundStyle(Console.keyText).lineLimit(1)
                .padding(.horizontal, 5)
                .frame(width: 84, height: 20, alignment: .leading)
                .background(ScribbleFace(color: color))
            VStack(spacing: 2) {
                ConsoleSlider(position: Binding(get: { Float(taper.position(of: value)) },
                                                set: { value = (taper.value(at: CGFloat($0)) * 2).rounded() / 2 }),
                              color: color)
                FastHBar(read: {
                    let m = meter()
                    return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
                }, colors: StripStyle.meterColors(), height: 3)
            }
            LCDReadout(text: Fmt.db(value), muted: muted, size: 10, fill: true)
                .frame(width: 48)
            LitButton(title: muteTitle, lit: muted, color: Console.mute, width: 34, height: 20, action: toggleMute)
        }
    }
}
