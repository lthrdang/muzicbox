import AppKit
import LiveMicCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(DeviceManager.self) private var devices
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HeaderView()
            if model.permission != .granted { PermissionBanner() }
            RoutingView()
            TransportView()
            LevelsView()
            SessionInfoView()
            TabView(selection: $model.selectedTab) {
                EffectsView()
                    .tabItem { Text("Hiệu ứng") }
                    .tag("effects")
                FeedbackView()
                    .tabItem { Text("Phổ & chống hú") }
                    .tag("feedback")
                DebugView()
                    .padding(8)
                    .tabItem { Text("Debug") }
                    .tag("debug")
            }
        }
        .padding(18)
        // Device / buffer changes restart a running engine.
        .onChange(of: devices.selectedInputUID) { Task { await engine.applyRouting() } }
        .onChange(of: devices.selectedOutputUID) { Task { await engine.applyRouting() } }
        .onChange(of: engine.bufferSize) { Task { await engine.applyRouting() } }
    }
}

// MARK: - Header & permission

private struct HeaderView: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("LiveMic").font(.largeTitle.bold())
            Text("Phase 3 — phổ & chống hú").foregroundStyle(.secondary)
            Text("Space: mute • Esc: mute ngay").font(.caption).foregroundStyle(.secondary).padding(.leading, 8)
            Spacer()
            statusPill
        }
    }

    @ViewBuilder private var statusPill: some View {
        let (text, color): (String, Color) = {
            switch engine.runState {
            case .stopped: return ("Đã dừng", .secondary)
            case .starting: return ("Đang khởi động…", .orange)
            case .running: return (engine.isMuted ? "Đang chạy • MUTED" : "Đang phát", engine.isMuted ? .orange : .green)
            case .failed: return ("Lỗi", .red)
            }
        }()
        Text(text)
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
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
        }
        .padding(8)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Routing

private struct RoutingView: View {
    @Environment(DeviceManager.self) private var devices
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var devices = devices
        @Bindable var engine = engine
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Label("Input", systemImage: "mic").frame(width: 80, alignment: .leading)
                Picker("Input", selection: $devices.selectedInputUID) {
                    ForEach(devices.inputDevices) { Text($0.name).tag(Optional($0.uid)) }
                }
                .labelsHidden()
                Picker("Kênh", selection: $engine.inputChannelMode) {
                    ForEach(InputChannelMode.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(width: 130)
                .help("Kênh mic dùng để xử lý (tín hiệu ra loa luôn là mono ở cả 2 bên)")
                Text(summary(devices.selectedInput, input: true)).font(.caption).foregroundStyle(.secondary)
            }
            GridRow {
                Label("Output", systemImage: "hifispeaker").frame(width: 80, alignment: .leading)
                Picker("Output", selection: $devices.selectedOutputUID) {
                    ForEach(devices.outputDevices) { Text($0.name).tag(Optional($0.uid)) }
                }
                .labelsHidden()
                Picker("Buffer", selection: $engine.bufferSize) {
                    ForEach(AudioEngineManager.bufferSizes, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
                .help("Buffer (frames). Nhỏ hơn = trễ thấp hơn nhưng dễ lách tách hơn.")
                Text(summary(devices.selectedOutput, input: false)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func summary(_ d: AudioDevice?, input: Bool) -> String {
        guard let d else { return "—" }
        return "\(d.transport.rawValue) • \(input ? d.inputChannels : d.outputChannels) ch • \(AudioDevice.khzLabel(d.nominalSampleRate))"
    }
}

// MARK: - Transport

private struct TransportView: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        HStack(spacing: 14) {
            Button {
                Task { await engine.toggleRunning() }
            } label: {
                Label(engine.isRunning || engine.isBusy ? "STOP" : "START",
                      systemImage: engine.isRunning || engine.isBusy ? "stop.fill" : "play.fill")
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(.borderedProminent)
            .tint(engine.isRunning || engine.isBusy ? .gray : .green)
            .focusable(false)

            Button {
                engine.toggleMute()
            } label: {
                Label(engine.isMuted ? "MUTED" : "MUTE",
                      systemImage: engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(.borderedProminent)
            .tint(engine.isMuted ? .red : .blue)
            .focusable(false)
            .help("Space để bật/tắt, Esc để mute ngay")
        }
        .overlay(alignment: .bottomLeading) {
            if case .failed(let message) = engine.runState {
                Text(message).font(.callout).foregroundStyle(.red).offset(y: 22)
            }
        }
        .padding(.bottom, 8)
    }
}

// MARK: - Levels

private struct LevelsView: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text("Vào").frame(width: 80, alignment: .leading)
                MeterBar(reading: engine.inputMeter)
                Text(dbText(engine.inputMeter.peakDb)).monospacedDigit().frame(width: 64, alignment: .trailing)
            }
            GridRow {
                Text("Input gain").foregroundStyle(.secondary)
                Slider(value: $engine.settings.inputGainDb, in: -12...24, step: 0.5)
                Text(String(format: "%+.1f dB", engine.settings.inputGainDb)).monospacedDigit().frame(width: 64, alignment: .trailing)
            }
            GridRow {
                Text("Ra").frame(width: 80, alignment: .leading)
                MeterBar(reading: engine.outputMeter)
                Text(dbText(engine.outputMeter.peakDb)).monospacedDigit().frame(width: 64, alignment: .trailing)
            }
            GridRow {
                Text("Master").foregroundStyle(.secondary)
                Slider(value: $engine.masterVolumeDb, in: -60...0, step: 0.5)
                Text(String(format: "%.1f dB", engine.masterVolumeDb)).monospacedDigit().frame(width: 64, alignment: .trailing)
            }
        }
    }

    private func dbText(_ db: Float) -> String {
        db <= MeterReading.floorDb + 0.1 ? "−∞" : String(format: "%.1f", db)
    }
}

/// Horizontal level meter, −60…0 dBFS. Bar = RMS, tick = peak.
struct MeterBar: View {
    let reading: MeterReading
    private let minDb: Float = -60

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08))
                LinearGradient(stops: [
                    .init(color: .green, location: 0),
                    .init(color: .green, location: 0.65),
                    .init(color: .yellow, location: 0.8),
                    .init(color: .red, location: 0.95),
                ], startPoint: .leading, endPoint: .trailing)
                .mask(alignment: .leading) {
                    Rectangle().frame(width: w * fraction(reading.rmsDb))
                }
                Rectangle()
                    .fill(reading.peakDb > -1 ? Color.red : Color.primary.opacity(0.8))
                    .frame(width: 2)
                    .offset(x: max(0, w * fraction(reading.peakDb) - 2))
                    .opacity(reading.peakDb > minDb ? 1 : 0)
            }
        }
        .frame(height: 14)
    }

    private func fraction(_ db: Float) -> CGFloat {
        CGFloat(min(1, max(0, (db - minDb) / -minDb)))
    }
}

// MARK: - Session info

private struct SessionInfoView: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        GroupBox {
            if let s = engine.session {
                HStack(spacing: 24) {
                    info("Sample rate", String(format: "%.0f Hz", s.sampleRate))
                    info("Buffer", "\(s.bufferFrames) frames (\(String(format: "%.2f", s.ms(s.bufferFrames))) ms)")
                    info("Độ trễ ước tính", String(format: "%.1f ms", s.estimatedLatencyMs),
                         highlight: s.estimatedLatencyMs < 15 ? .green : .orange)
                    info("Chi tiết", String(format: "2×buffer %.1f + mic %.1f + loa %.1f + DSP %.1f ms",
                                            s.ms(2 * s.bufferFrames), s.ms(s.inputHardwareFrames), s.ms(s.outputHardwareFrames),
                                            s.ms(s.dspLatencyFrames)))
                    info("Đồng hồ", s.usesAggregate
                         ? "Aggregate, drift comp: \(s.driftCompensation.map { $0 ? "bật" : "tắt" } ?? "?")"
                         : "Cùng thiết bị")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("Bấm START để mở đường âm thanh. Thông số thực tế (sample rate, buffer, độ trễ) hiện ở đây.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func info(_ title: String, _ value: String, highlight: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(highlight ?? .primary)
        }
    }
}

// MARK: - Debug overlay

private struct DebugView: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        let s = engine.stats
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 20) {
                stat("CPU chain", String(format: "%.1f%% (đỉnh %.1f%%)", s.cpuLoad * 100, s.cpuPeak * 100))
                stat("Dropout (timeline)", "\(s.discontinuities)", bad: s.discontinuities > 0)
                stat("HAL overload", "\(s.overloads)", bad: s.overloads > 0)
                stat("Quá hạn render", "\(s.overBudget)", bad: s.overBudget > 0)
                stat("Clip mic / ra", "\(s.inputClips) / \(s.outputClips)", bad: s.inputClips + s.outputClips > 0)
                stat("Đổi cấu hình / restart", "\(s.configChanges) / \(s.restarts)")
                if let since = engine.runningSince {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        stat("Thời gian chạy", Self.duration(ctx.date.timeIntervalSince(since)))
                    }
                }
                Spacer()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(engine.log.enumerated()), id: \.offset) { i, line in
                            Text(line).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).id(i)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 120, maxHeight: .infinity)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: engine.log.count) { proxy.scrollTo(engine.log.count - 1, anchor: .bottom) }
            }
            HStack {
                Button("Copy debug info") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(engine.debugReport(), forType: .string)
                }
                Button("Reset bộ đếm") { engine.resetStats() }
            }
            .focusable(false)
        }
    }

    private func stat(_ title: String, _ value: String, bad: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.monospacedDigit()).foregroundStyle(bad ? .red : .primary)
        }
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension AudioDevice {
    static func khzLabel(_ hz: Double) -> String {
        hz == (hz / 1000).rounded() * 1000 ? "\(Int(hz / 1000)) kHz" : String(format: "%.1f kHz", hz / 1000)
    }
}
