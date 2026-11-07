import AppKit
import LiveMicCore
import SwiftUI

/// Menu-bar icon: muted / running / stopped at a glance.
struct MenuBarIcon: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        Image(systemName: engine.isMuted ? "speaker.slash.fill" : (engine.isRunning ? "slider.vertical.3" : "slider.horizontal.below.rectangle"))
    }
}

/// Quick mixer in the menu bar: transport, the four faders with meters and mutes, panic.
struct QuickMixerView: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(RemoteControl.self) private var remote
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var engine = engine
        VStack(spacing: 10) {
            // Header: name, state, CPU, START/STOP
            HStack(spacing: 8) {
                Text("MUZICBOX").font(.system(size: 13, weight: .black)).foregroundStyle(Console.main)
                Circle().fill(engine.isRunning ? Color.green : (engine.isBusy ? .yellow : .gray)).frame(width: 8, height: 8)
                Text(stateText).font(.system(size: 10, weight: .semibold)).foregroundStyle(Console.label).lineLimit(1)
                Spacer()
                Live {
                    Text(String(format: "CPU %.1f%%", engine.stats.cpuLoad * 100))
                        .font(.system(size: 9).monospacedDigit()).foregroundStyle(Console.label)
                }
                Button {
                    Task { await engine.toggleRunning() }
                } label: {
                    Text(engine.isRunning || engine.isBusy ? "STOP" : "START")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 58, height: 22)
                        .foregroundStyle(engine.isRunning ? Color.white : Color.black)
                        .background(RoundedRectangle(cornerRadius: 4).fill(engine.isRunning || engine.isBusy ? Color.gray.opacity(0.5) : Color.green))
                }
                .buttonStyle(.plain).focusable(false)
            }

            // Strips
            HStack(alignment: .top, spacing: 8) {
                strip("CH 1", "MIC", Console.input, value: $engine.channelFaderDb, taper: .channel, def: 0,
                      meter: { engine.live.input }, muted: engine.channelMuted) { engine.channelMuted.toggle() }
                strip("CH 2", engine.appSource.label, Console.app, value: $engine.appFaderDb, taper: .channel, def: 0,
                      meter: { engine.live.app }, muted: engine.appMuted) { engine.appMuted.toggle() }
                    .opacity(engine.appSource == .off ? 0.5 : 1)
                strip("SUB", devices.selectedSubOutput?.name ?? "—", Console.sub, value: $engine.sub.levelDb, taper: .channel, def: 0,
                      meter: { engine.live.sub }, muted: engine.sub.muted) { engine.sub.muted.toggle() }
                    .opacity(engine.sub.enabled && engine.subActive ? 1 : 0.5)
                strip("MAIN", "OUT", Console.main, value: $engine.masterVolumeDb, taper: .master, def: nil,
                      meter: { engine.live.output }, muted: engine.mainOutMuted, muteTitle: "OUT") { engine.mainOutMuted.toggle() }
            }
            .frame(height: 250)

            HStack(spacing: 6) {
                LitButton(title: engine.isMuted ? "MUTED ALL" : "MUTE ALL", lit: engine.isMuted, color: .red, height: 30) {
                    engine.toggleMute()
                }
                LitButton(title: "PANIC", lit: false, color: .red, height: 30) { engine.panicMute() }
            }

            Divider()
            // Browser remote on/off (LAN)
            HStack(alignment: .center, spacing: 8) {
                Toggle(isOn: Binding(get: { remote.isEnabled }, set: { on in Task { await remote.setEnabled(on) } })) {
                    Text("Điều khiển web").font(.system(size: 11, weight: .semibold))
                }
                .toggleStyle(.switch).controlSize(.small)
                Spacer()
                if remote.isEnabled {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(remote.urls.first ?? "chưa có mạng LAN")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                        Text("PIN \(remote.pin) · " + (remote.clients == 0 ? "chưa có máy" : "\(remote.clients) máy"))
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(remote.clients > 0 ? .green : Console.label)
                    }
                } else {
                    Text("tắt").font(.system(size: 10)).foregroundStyle(Console.label)
                }
            }
            if let err = remote.lastError {
                Text(err).font(.system(size: 9)).foregroundStyle(.orange)
            }
            // Volume keys (F10/F11/F12) → MAIN master / MAIN OUT mute
            HStack(alignment: .center, spacing: 8) {
                Toggle(isOn: Binding(get: { model.mediaKeys.isEnabled }, set: { model.mediaKeys.setEnabled($0) })) {
                    Text("Phím âm lượng → MAIN").font(.system(size: 11, weight: .semibold))
                }
                .toggleStyle(.switch).controlSize(.small)
                Spacer()
                Text(mediaKeyText).font(.system(size: 9)).foregroundStyle(mediaKeyColor)
                    .multilineTextAlignment(.trailing)
            }
            Divider()
            HStack {
                Button("Mở mixer") { model.showMainWindow(openWindow) }
                Spacer()
                Picker("Scene", selection: Binding(get: { model.currentPresetName }, set: { model.loadPreset($0) })) {
                    ForEach(model.presets.all) { Text($0.name).tag($0.name) }
                }
                .labelsHidden().frame(width: 130).controlSize(.small)
                Spacer()
                Button("Thoát") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: 360)
        .background(Console.background)
        .environment(\.colorScheme, .dark)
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
        case .active: return engine.isRunning ? .green : Console.label
        case .waitingForPermission, .failed: return .orange
        case .off: return Console.label
        }
    }

    private var stateText: String {
        switch engine.runState {
        case .running: return engine.isMuted ? "ĐANG CHẠY · MUTED" : "ĐANG CHẠY"
        case .starting: return "ĐANG KHỞI ĐỘNG"
        case .stopped: return "ĐÃ DỪNG"
        case .failed: return "LỖI"
        }
    }

    private func strip(_ title: String, _ subtitle: String, _ color: Color, value: Binding<Float>, taper: FaderTaper, def: Float?,
                       meter: @escaping () -> MeterReading, muted: Bool, muteTitle: String = "MUTE",
                       toggleMute: @escaping () -> Void) -> some View {
        VStack(spacing: 5) {
            VStack(spacing: 0) {
                Text(title).font(.system(size: 11, weight: .heavy)).foregroundStyle(.black)
                Text(subtitle).font(.system(size: 8, weight: .semibold)).foregroundStyle(.black.opacity(0.7)).lineLimit(1)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 4).fill(color))
            HStack(alignment: .bottom, spacing: 2) {
                Fader(id: "quick." + title, value: value, taper: taper, defaultValue: def, color: color)
                FastVMeter(read: meter, width: 8)
            }
            .frame(maxHeight: .infinity)
            Text(Fmt.db(value.wrappedValue)).font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(muted ? .red : Console.value)
            LitButton(title: muteTitle, lit: muted, color: .red, height: 22, action: toggleMute)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Console.strip))
        .frame(maxWidth: .infinity)
    }
}
