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

/// Quick mixer in the menu bar: transport, MIC/MUTE/PANIC, MAIN and a mini row per channel with a source.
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

            // MIC / MUTE ALL / PANIC
            HStack(spacing: 6) {
                MicSwitch(height: 28)
                LitButton(title: engine.isMuted ? "MUTED ALL" : "MUTE ALL", lit: engine.isMuted, color: .red, height: 28) {
                    engine.toggleMute()
                }
                LitButton(title: "PANIC", lit: false, color: .red, height: 28) { engine.panicMute() }
            }

            // MAIN master + one mini row per channel that has a source (+ SUB / MON when a device is set)
            VStack(spacing: 4) {
                MiniRow(title: "MAIN", color: Console.main, value: $engine.masterVolumeDb, taper: .master,
                        meter: { engine.live.output }, muted: engine.mainOutMuted, muteTitle: "OUT") { engine.mainOutMuted.toggle() }
                let active = engine.channelRouting.indices.filter { !engine.channelRouting[$0].source.isOff }
                if active.isEmpty {
                    Text("Chưa kênh nào có nguồn — mở mixer để chọn.").font(.system(size: 10)).foregroundStyle(Console.label)
                }
                ForEach(active, id: \.self) { i in
                    let src = engine.channelRouting[i].source
                    MiniRow(title: "\(i + 1) \(engine.mixer.channels[i].name)", color: StripStyle.color(src),
                            value: $engine.channelRouting[i].faderDb, taper: .channel,
                            meter: { engine.live.channels[i].output }, muted: engine.channelRouting[i].muted) {
                        engine.channelRouting[i].muted.toggle()
                    }
                    .opacity(src.usesInterface && !engine.micEnabled ? 0.5 : 1)
                }
                if devices.selectedSubOutputUID != nil {
                    MiniRow(title: "SUB", color: Console.sub, value: $engine.sub.levelDb, taper: .channel,
                            meter: { engine.live.sub }, muted: engine.sub.muted) { engine.sub.muted.toggle() }
                        .opacity(engine.sub.enabled && engine.subActive ? 1 : 0.5)
                }
                if devices.selectedMonitorOutputUID != nil {
                    MiniRow(title: "MON", color: Console.mon, value: $engine.monitorLevelDb, taper: .channel,
                            meter: { engine.live.buses.monitor }, muted: engine.monitorMuted) { engine.monitorMuted.toggle() }
                        .opacity(engine.monitorActive ? 1 : 0.5)
                }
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
}

/// One compact menu-bar row: name, horizontal level meter, fader as a slider (fader taper), dB, mute.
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
            Text(title).font(.system(size: 10, weight: .heavy)).foregroundStyle(.black).lineLimit(1)
                .frame(width: 74, height: 18, alignment: .leading).padding(.leading, 4)
                .background(RoundedRectangle(cornerRadius: 3).fill(color))
            VStack(spacing: 2) {
                Slider(value: Binding(get: { Double(taper.position(of: value)) },
                                      set: { value = (taper.value(at: CGFloat($0)) * 2).rounded() / 2 }), in: 0...1)
                    .controlSize(.mini)
                FastHBar(read: {
                    let m = meter()
                    return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
                }, colors: StripStyle.meterColors(), height: 3)
            }
            Text(Fmt.db(value)).font(.system(size: 9, weight: .semibold).monospacedDigit())
                .foregroundStyle(muted ? .red : Console.value).frame(width: 34, alignment: .trailing)
            LitButton(title: muteTitle, lit: muted, color: .red, width: 30, height: 18, action: toggleMute)
        }
    }
}
