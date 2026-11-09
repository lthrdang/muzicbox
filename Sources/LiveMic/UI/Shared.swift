import AppKit
import LiveMicCore
import SwiftUI

// MARK: - Routing

struct RoutingView: View {
    @Environment(DeviceManager.self) private var devices
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var devices = devices
        @Bindable var engine = engine
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Label("Interface", systemImage: "mic").frame(width: 90, alignment: .leading)
                Picker("Interface", selection: $devices.selectedInputUID) {
                    ForEach(devices.inputDevices) { Text($0.name).tag(Optional($0.uid)) }
                }
                .labelsHidden()
                .help("Một interface (ngõ vào) cho cả 8 kênh: mỗi kênh chọn kênh vào mono hoặc cặp stereo trên strip")
                Text(engine.micEnabled ? "MIC ON" : "MIC OFF — interface không được mở")
                    .font(.caption.weight(.semibold)).foregroundStyle(engine.micEnabled ? Color.secondary : .orange)
                Text(summary(devices.selectedInput, input: true)).font(.caption).foregroundStyle(.secondary)
            }
            GridRow {
                Label("Loa (MAIN)", systemImage: "hifispeaker").frame(width: 90, alignment: .leading)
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
            GridRow {
                Label("Monitor", systemImage: "headphones").frame(width: 90, alignment: .leading)
                MonitorDevicePicker().labelsHidden()
                Text(engine.monitorStatus ?? "bus MON").font(.caption).foregroundStyle(engine.monitorStatus == nil ? Color.secondary : .orange)
                Text(summary(devices.selectedMonitorOutput, input: false)).font(.caption).foregroundStyle(.secondary)
            }
            GridRow {
                Label("Sub", systemImage: "speaker.wave.3").frame(width: 90, alignment: .leading)
                SubDevicePicker().labelsHidden()
                Picker("Nguồn sub", selection: $engine.sub.source) {
                    ForEach(SubOutSettings.SubSource.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().frame(width: 200)
                Text(engine.subStatus ?? summary(devices.selectedSubOutput, input: false)).font(.caption)
                    .foregroundStyle(engine.subStatus == nil ? Color.secondary : .orange)
            }
        }
    }

    private func summary(_ d: AudioDevice?, input: Bool) -> String {
        guard let d else { return "—" }
        return "\(d.transport.rawValue) • \(input ? d.inputChannels : d.outputChannels) ch • \(AudioDevice.khzLabel(d.nominalSampleRate))"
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

struct SessionInfoView: View {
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

struct DebugView: View {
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
