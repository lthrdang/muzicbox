import AppKit
import LiveMicCore
import SwiftUI

/// Pages of the console's screen.
enum MixerPage: String, CaseIterable, Identifiable {
    case setup, input, preamp, feedback, tune, eq, comp, insert, delay, reverb, sub, mainEQ, main, presets, debug
    var id: String { rawValue }

    var title: String {
        switch self {
        case .setup: return "SETUP"
        case .input: return "HPF/GATE"
        case .preamp: return "PRE COMP"
        case .feedback: return "CHỐNG HÚ"
        case .tune: return "TUNE"
        case .eq: return "EQ"
        case .comp: return "COMP"
        case .insert: return "INSERT"
        case .delay: return "DELAY"
        case .reverb: return "REVERB"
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
        case .insert: return Console.insert
        case .delay: return Console.delay
        case .reverb: return Console.reverb
        case .sub: return Console.sub
        case .mainEQ: return Console.main
        case .main: return Console.main
        case .presets: return Color.white
        case .debug: return Color.gray
        }
    }
}

/// The whole window: top bar + console (channel strip, FX returns, screen, main).
struct MixerView: View {
    @Environment(AppModel.self) private var model
    @Environment(DeviceManager.self) private var devices
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        VStack(spacing: 8) {
            TopBar()
            if model.permission != .granted { PermissionBanner() }
            HStack(spacing: 6) {
                ChannelStrip()
                AppStrip()
                DelayStrip()
                ReverbStrip()
                ScreenView()
                SubStrip()
                MainStrip()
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

// MARK: - Top bar

private struct TopBar: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(PresetStore.self) private var store
    @Environment(RemoteControl.self) private var remote

    var body: some View {
        HStack(spacing: 10) {
            Text("LIVEMIC").font(.system(size: 16, weight: .black)).foregroundStyle(Console.main)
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

            Divider().frame(height: 20)
            Indicator("IN", devices.selectedInput?.name ?? "—")
            Indicator("OUT", devices.selectedOutput?.name ?? "—")
            if let s = engine.session {
                Indicator("TRỄ", String(format: "%.1f ms", s.estimatedLatencyMs), color: s.estimatedLatencyMs < 15 ? .green : .orange)
                Indicator("SR/BUF", String(format: "%.0fk / %d", s.sampleRate / 1000, s.bufferFrames))
            }
            Live { CPUMeter(load: engine.stats.cpuLoad, peak: engine.stats.cpuPeak) }
            Live {
                let drops = engine.stats.discontinuities + engine.stats.overloads
                Indicator("DROP", "\(drops)", color: drops > 0 ? .red : Console.value)
            }
            if remote.isEnabled {
                Indicator("REMOTE", remote.clients == 0 ? "chờ" : "\(remote.clients) máy",
                          color: remote.clients > 0 ? .green : Console.value)
                    .onTapGesture { model.page = .setup }
            }

            Spacer()

            // Scene / preset
            Text("SCENE").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
            Picker("Preset", selection: Binding(get: { model.currentPresetName }, set: { model.loadPreset($0) })) {
                Section("Có sẵn") { ForEach(PresetStore.builtIns) { Text($0.name).tag($0.name) } }
                if !store.userPresets.isEmpty {
                    Section("Của tôi") { ForEach(store.userPresets) { Text($0.name).tag($0.name) } }
                }
            }
            .labelsHidden().frame(width: 170).controlSize(.small)
            if model.presetModified {
                Text("đã sửa").font(.caption).foregroundStyle(.orange)
            }
            Button("Lưu…") { model.page = .presets }.controlSize(.small).focusable(false)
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
    let load: Float
    let peak: Float

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("CPU").font(.system(size: 8, weight: .bold)).foregroundStyle(Console.label)
                Text(String(format: load < 0.1 ? "%.1f%%" : "%.0f%%", load * 100))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(load > 0.7 ? .red : load > 0.5 ? .yellow : Console.value)
            }
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.black)
                    LinearGradient(stops: [.init(color: .green, location: 0), .init(color: .green, location: 0.5),
                                           .init(color: .yellow, location: 0.7), .init(color: .red, location: 0.9)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: w)
                        .mask(alignment: .leading) { Rectangle().frame(width: w * CGFloat(min(1, max(0, load)))) }
                    Rectangle().fill(Color.white).frame(width: 2)
                        .offset(x: max(0, w * CGFloat(min(1, max(0, peak))) - 1))
                }
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(0.1)))
            }
            .frame(height: 6)
        }
        .frame(width: 64)
        .help("CPU âm thanh: thời gian xử lý so với thời gian một buffer. 100% = rớt tiếng. Vạch trắng = đỉnh gần đây.")
    }
}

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
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 8, weight: .bold)).foregroundStyle(Console.label)
            Text(value).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(color).lineLimit(1)
        }
        .frame(maxWidth: 160, alignment: .leading)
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

// MARK: - Channel strip

private struct ChannelStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices

    var body: some View {
        @Bindable var engine = engine
        @Bindable var model = model
        let s = engine.settings
        StripPanel(width: 222) {
            Scribble(title: "CH 1 · MIC", subtitle: devices.selectedInput?.name ?? "—", color: Console.input)
                .onTapGesture { model.page = .setup }

            HStack(alignment: .center, spacing: 8) {
                Knob(label: "GAIN", value: $engine.settings.inputGainDb, range: -12...24, defaultValue: 0,
                     unit: "dB", step: 0.5, color: Console.input, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Kênh", selection: $engine.inputChannelMode) {
                        ForEach(InputChannelMode.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().controlSize(.mini)
                    Live {
                        HStack(spacing: 4) {
                            Circle().fill(engine.inputMeter.clipped ? Color.red : Color.red.opacity(0.15)).frame(width: 8, height: 8)
                            Text("PEAK").font(.system(size: 8, weight: .bold)).foregroundStyle(Console.label)
                            Text(Fmt.db(engine.inputMeter.peakDb)).font(.system(size: 9).monospacedDigit()).foregroundStyle(Console.value)
                        }
                    }
                }
            }

            SectionCaption(text: "XỬ LÝ")
            VStack(spacing: 4) {
                row("HPF", s.highPass.enabled, Console.hpf, { (Fmt.hz(s.highPass.frequency), Console.value) }, page: .input) {
                    engine.settings.highPass.enabled.toggle()
                }
                row("GATE", s.gate.enabled, Console.gate, {
                    let open = engine.dynamics.gateOpen
                    return (s.gate.enabled ? (open ? "MỞ" : "ĐÓNG") : "—", open ? .green : .orange)
                }, page: .input) {
                    engine.settings.gate.enabled.toggle()
                }
                row("PRE COMP", s.preampComp.enabled, Console.preamp, {
                    (s.preampComp.enabled ? String(format: "GR %.1f", engine.dynamics.preampReductionDb) : "—", Console.value)
                }, page: .preamp) {
                    engine.settings.preampComp.enabled.toggle()
                }
                row("CHỐNG HÚ", s.feedback.enabled, Console.feedback, {
                    let fixed = engine.notches.filter(\.isFixed).count
                    return (engine.isLearning ? "ĐANG HỌC" : "\(fixed)+\(engine.notches.count - fixed) notch",
                            engine.isLearning ? .red : Console.value)
                }, page: .feedback) {
                    engine.settings.feedback.enabled.toggle()
                }
                row("TUNE", s.autotune.enabled, Console.tune, { (tuneReadout, Console.value) }, page: .tune) {
                    engine.settings.autotune.enabled.toggle()
                }
                row("EQ", s.eq.enabled, Console.eq, {
                    (s.eq.bands.map { $0.usesGain ? String(format: "%+.0f", $0.gainDb) : ($0.type == .highPass ? "HP" : "LP") }
                        .joined(separator: " "), Console.value)
                }, page: .eq) {
                    engine.settings.eq.enabled.toggle()
                }
                row("COMP", s.compressor.enabled, Console.comp, {
                    (s.compressor.enabled ? String(format: "GR %.1f", engine.dynamics.compressorReductionDb) : "—", Console.value)
                }, page: .comp) {
                    engine.settings.compressor.enabled.toggle()
                }
                Live { GRMeter(db: s.compressor.enabled ? engine.dynamics.compressorReductionDb : 0, maxDb: 20, color: Console.comp) }
                    .padding(.leading, 20)
                row("INSERT", false, Console.insert, { ("Phase 4", Console.value) }, page: .insert, locked: true) {}
            }

            SectionCaption(text: "FX SEND (MIX)")
            HStack(spacing: 4) {
                Knob(label: "FX1 DLY", value: $engine.settings.delay.mixPercent, range: 0...60, defaultValue: 12,
                     unit: "%", step: 1, color: s.delay.enabled ? Console.delay : .gray, size: 32)
                    .opacity(s.delay.enabled ? 1 : 0.5)
                Knob(label: "FX2 REV", value: $engine.settings.reverb.mixPercent, range: 0...80, defaultValue: 10,
                     unit: "%", step: 1, color: s.reverb.enabled ? Console.reverb : .gray, size: 32)
                    .opacity(s.reverb.enabled ? 1 : 0.5)
            }

            HStack(spacing: 4) {
                LitButton(title: "MUTE", lit: engine.channelMuted, color: .red) { engine.channelMuted.toggle() }
                LitButton(title: "SEL", lit: [.input, .preamp, .feedback, .tune, .eq, .comp].contains(model.page), color: Console.input) {
                    model.page = .eq
                }
            }

            HStack(alignment: .bottom, spacing: 2) {
                Fader(id: "ch1", value: $engine.channelFaderDb, taper: .channel, defaultValue: 0, color: Console.input)
                Live { VMeter(reading: engine.inputMeter, width: 9) }
            }
            .frame(maxHeight: .infinity)
            .frame(minHeight: 170)
            Text(Fmt.db(engine.channelFaderDb) + " dB").font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(engine.channelMuted ? .red : Console.value)
        }
    }

    private var tuneReadout: String {
        let d = engine.dynamics
        guard engine.settings.autotune.enabled else { return engine.settings.autotune.hardTune ? "HARD" : "—" }
        guard d.tuneHz > 0 else { return engine.settings.autotune.hardTune ? "HARD —" : "—" }
        return TuneScale.name(ofMidi: d.tuneTargetMidi) + String(format: " %+.0f¢", d.tuneCents)
    }

    private func row(_ name: String, _ on: Bool, _ color: Color, _ readout: @escaping () -> (String, Color), page: MixerPage,
                     locked: Bool = false, toggle: @escaping () -> Void) -> some View {
        SectionRow(name: name, enabled: on, color: color, readout: readout,
                   selected: model.page == page, locked: locked, toggle: toggle, select: { model.page = page })
    }
}

// MARK: - FX returns

/// CH 2: audio of other apps (process tap) — source, trim, 3-band EQ, mute, fader.
private struct AppStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let src = engine.appSource
        let eqOn = engine.settings.appChannel.eq.enabled
        StripPanel(width: 118) {
            Scribble(title: "CH 2 · APP", subtitle: src.label, color: Console.app)
            Menu {
                Button("Tắt") { model.setAppSource(.off) }
                Button("Tất cả app (trừ LiveMic)") { model.setAppSource(.allApps) }
                Divider()
                if model.audioApps.isEmpty { Text("Chưa có app nào phát âm thanh") }
                ForEach(model.audioApps) { a in
                    Button((a.isPlaying ? "▶︎ " : "") + a.name) { model.setAppSource(.app(bundleID: a.bundleID, name: a.name)) }
                }
            } label: {
                Text(src == .off ? "Chọn app…" : "Đổi nguồn…").font(.system(size: 10, weight: .semibold))
            }
            .menuStyle(.borderlessButton).controlSize(.small).fixedSize()
            .onTapGesture { model.refreshAudioApps() }
            if let status = engine.appStatus {
                Text(status).font(.system(size: 8)).foregroundStyle(.orange).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            } else if src != .off && !engine.appActive {
                Text(engine.isRunning ? "Đang chờ…" : "Bấm START").font(.system(size: 8)).foregroundStyle(Console.label)
            }
            Knob(label: "TRIM", value: $engine.settings.appChannel.trimDb, range: -20...12, defaultValue: 0,
                 unit: "dB", step: 0.5, color: Console.app, size: 36)
            SectionCaption(text: "EQ")
            LitButton(title: eqOn ? "EQ ON" : "EQ OFF", lit: eqOn, color: Console.eq) { engine.settings.appChannel.eq.enabled.toggle() }
            HStack(spacing: 2) {
                Knob(label: "LO", value: $engine.settings.appChannel.eq.lowGainDb, range: -12...12, defaultValue: 0,
                     unit: "dB ", step: 0.5, color: Console.eq, size: 28)
                Knob(label: "MI", value: $engine.settings.appChannel.eq.midGainDb, range: -12...12, defaultValue: 0,
                     unit: "dB ", step: 0.5, color: Console.eq, size: 28)
                Knob(label: "HI", value: $engine.settings.appChannel.eq.highGainDb, range: -12...12, defaultValue: 0,
                     unit: "dB ", step: 0.5, color: Console.eq, size: 28)
            }
            .opacity(eqOn ? 1 : 0.45)
            LitButton(title: "MUTE", lit: engine.appMuted, color: .red) { engine.appMuted.toggle() }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 2) {
                Fader(id: "ch2", value: $engine.appFaderDb, taper: .channel, defaultValue: 0, color: Console.app)
                Live { VMeter(reading: engine.appMeter, width: 9) }
            }
            .frame(maxHeight: .infinity)
            .frame(minHeight: 170)
            Text(Fmt.db(engine.appFaderDb) + " dB").font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(engine.appMuted ? .red : Console.value)
        }
        .opacity(src == .off ? 0.75 : 1)
    }
}

private struct DelayStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let on = engine.settings.delay.enabled
        StripPanel(width: 112) {
            Scribble(title: "FX 1", subtitle: "DELAY", color: Console.delay).onTapGesture { model.page = .delay }
            LitButton(title: on ? "ON" : "OFF", lit: on, color: Console.delay) { engine.settings.delay.enabled.toggle() }
            Group {
                Knob(label: "TIME", value: $engine.settings.delay.timeMs, range: 20...1000, defaultValue: 180,
                     unit: "ms", log: true, step: 1, color: Console.delay)
                Knob(label: "FEEDBACK", value: $engine.settings.delay.feedbackPercent, range: 0...90, defaultValue: 20,
                     unit: "%", step: 1, color: Console.delay)
                Knob(label: "LOW-PASS", value: $engine.settings.delay.lowPassCutoff, range: 1000...15000, defaultValue: 6000,
                     unit: "Hz", log: true, step: 50, color: Console.delay)
            }
            .opacity(on ? 1 : 0.45)
            LitButton(title: "EDIT", lit: model.page == .delay, color: Console.delay) { model.page = .delay }
            Spacer(minLength: 0)
            Fader(id: "fx1", value: $engine.settings.delay.mixPercent, taper: .linear(0...60, marks: [60, 50, 40, 30, 20, 10, 0]),
                  defaultValue: 12, color: Console.delay, step: 1)
                .frame(maxHeight: .infinity).frame(minHeight: 170)
            Text(String(format: "MIX %.0f%%", engine.settings.delay.mixPercent))
                .font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Console.value)
        }
    }
}

private struct ReverbStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let on = engine.settings.reverb.enabled
        StripPanel(width: 112) {
            Scribble(title: "FX 2", subtitle: "REVERB", color: Console.reverb).onTapGesture { model.page = .reverb }
            LitButton(title: on ? "ON" : "OFF", lit: on, color: Console.reverb) { engine.settings.reverb.enabled.toggle() }
            VStack(spacing: 2) {
                Text("KIỂU").font(.system(size: 9, weight: .semibold)).foregroundStyle(Console.label)
                Picker("Kiểu", selection: $engine.settings.reverb.preset) {
                    ForEach(ReverbPreset.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().controlSize(.mini)
            }
            .opacity(on ? 1 : 0.45)
            LitButton(title: "EDIT", lit: model.page == .reverb, color: Console.reverb) { model.page = .reverb }
            Spacer(minLength: 0)
            Fader(id: "fx2", value: $engine.settings.reverb.mixPercent, taper: .linear(0...80, marks: [80, 60, 40, 20, 0]),
                  defaultValue: 10, color: Console.reverb, step: 1)
                .frame(maxHeight: .infinity).frame(minHeight: 170)
            Text(String(format: "MIX %.0f%%", engine.settings.reverb.mixPercent))
                .font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Console.value)
        }
    }
}

// MARK: - Main

/// Sub out: device, ON, level fader + meter, mute. Tuning lives on the SUB page.
private struct SubStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices

    var body: some View {
        @Bindable var engine = engine
        let on = engine.sub.enabled
        StripPanel(width: 104) {
            Scribble(title: "SUB", subtitle: devices.selectedSubOutput?.name ?? "chưa chọn", color: Console.sub)
                .onTapGesture { model.page = .sub }
            Picker("Sub", selection: Binding(get: { devices.selectedSubOutputUID ?? "" },
                                            set: { model.setSubDevice($0.isEmpty ? nil : $0) })) {
                Text("Không dùng").tag("")
                ForEach(devices.outputDevices.filter { $0.uid != devices.selectedOutputUID && !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }) {
                    Text($0.name).tag($0.uid)
                }
            }
            .labelsHidden().controlSize(.mini)
            if let s = engine.subStatus {
                Text(s).font(.system(size: 8)).foregroundStyle(.orange).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            LitButton(title: on ? "ON" : "OFF", lit: on, color: Console.sub) { engine.sub.enabled.toggle() }
            Text(String(format: "X-OVER %.0f Hz", engine.sub.crossoverHz)).font(.system(size: 9, weight: .semibold).monospacedDigit())
                .foregroundStyle(Console.label)
            LitButton(title: engine.sub.invert ? "Ø 180°" : "Ø 0°", lit: engine.sub.invert, color: Console.sub) { engine.sub.invert.toggle() }
            LitButton(title: "MUTE", lit: engine.sub.muted, color: .red) { engine.sub.muted.toggle() }
            LitButton(title: "EDIT", lit: model.page == .sub, color: Console.sub) { model.page = .sub }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 2) {
                Fader(id: "sub", value: $engine.sub.levelDb, taper: .channel, defaultValue: 0, color: Console.sub)
                Live { VMeter(reading: engine.subMeter, width: 9) }
            }
            .frame(maxHeight: .infinity)
            .frame(minHeight: 170)
            Text(Fmt.db(engine.sub.levelDb) + " dB").font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(engine.sub.muted ? .red : Console.value)
        }
        .opacity(on && engine.subActive ? 1 : 0.75)
    }
}

private struct MainStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        StripPanel(width: 150) {
            Scribble(title: "MAIN", subtitle: "LOA", color: Console.main).onTapGesture { model.page = .main }
            SectionCaption(text: "LIMITER • LUÔN BẬT")
            HStack(spacing: 2) {
                Knob(label: "ATTACK", value: $engine.settings.limiter.attackMs, range: 1...30, defaultValue: 1,
                     unit: "ms", step: 0.5, color: Console.main, size: 32)
                Knob(label: "RELEASE", value: $engine.settings.limiter.releaseMs, range: 1...60, defaultValue: 25,
                     unit: "ms", step: 1, color: Console.main, size: 32)
            }
            LitButton(title: engine.isMuted ? "MUTED ALL (Space)" : "MUTE ALL (Space)", lit: engine.isMuted, color: .red, height: 36) {
                engine.toggleMute()
            }
            .help("Tắt tất cả: loa chính và sub")
            HStack(spacing: 4) {
                LitButton(title: "MAIN OUT", lit: engine.mainOutMuted, color: .red) { engine.mainOutMuted.toggle() }
                    .help("Mute riêng loa chính (sub vẫn chạy)")
                LitButton(title: "SUB OUT", lit: engine.sub.muted, color: .red) { engine.sub.muted.toggle() }
                    .help("Mute riêng sub (loa chính vẫn chạy)")
            }
            LitButton(title: "PANIC (Esc)", lit: false, color: .red) { engine.panicMute() }
                .help("Mute ngay lập tức")
            LitButton(title: "MAIN EQ", lit: model.page == .mainEQ, color: Console.main) { model.page = .mainEQ }
            HStack(alignment: .bottom, spacing: 3) {
                Fader(id: "main", value: $engine.masterVolumeDb, taper: .master, color: Console.main)
                Live { VMeter(reading: engine.outputMeter, width: 9) }
                Live { VMeter(reading: engine.outputMeter, width: 9) }
            }
            .frame(maxHeight: .infinity).frame(minHeight: 170)
            Text(String(format: "%.1f dB", engine.masterVolumeDb)).font(.system(size: 13, weight: .bold).monospacedDigit())
                .foregroundStyle(engine.isMuted ? .orange : Console.value)
        }
    }
}
