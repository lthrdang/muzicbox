import AppKit
import MuzicBoxCore
import SwiftUI

// MARK: - Routing

/// Devices of the THIẾT LẬP page: interface, main output + buffer, monitor, sub (+ its source).
struct RoutingView: View {
    @Environment(AppModel.self) private var model
    @Environment(DeviceManager.self) private var devices
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        VStack(alignment: .leading, spacing: 6) {
            row("Interface") {
                deviceMenu(devices.inputDevices, selected: devices.selectedInputUID) { devices.selectedInputUID = $0 }
                    .help("Một interface (ngõ vào) cho cả 8 kênh: mỗi kênh chọn kênh vào mono hoặc cặp stereo trên strip")
            } trailing: {
                note(summary(devices.selectedInput, input: true)
                     + (engine.micEnabled ? "" : " • MIC OFF — interface không được mở"),
                     color: engine.micEnabled ? Console.label : Console.warn)
            }
            row("Loa (MAIN)") {
                deviceMenu(devices.outputDevices, selected: devices.selectedOutputUID) { devices.selectedOutputUID = $0 }
            } trailing: {
                outputNote(devices.selectedOutput)
            }
            row("Monitor") {
                OutputDeviceMenu(selected: devices.selectedMonitorOutputUID, name: devices.selectedMonitorOutput?.name, large: true) {
                    model.setMonitorDevice($0)
                }
                .help("Thiết bị monitor (tai nghe / loa kiểm âm) — khác loa chính và sub. Đổi khi đang chạy sẽ khởi động lại (~1 s).")
            } trailing: {
                outputNote(devices.selectedMonitorOutput, status: engine.monitorStatus, none: "bus MON")
            }
            row("Sub") {
                HStack(spacing: 6) {
                    OutputDeviceMenu(selected: devices.selectedSubOutputUID, name: devices.selectedSubOutput?.name, large: true) {
                        model.setSubDevice($0)
                    }
                    .help("Thiết bị sub — khác loa chính. Đổi khi đang chạy sẽ khởi động lại (~1 s).")
                    ConsoleMenu {
                        ForEach(SubOutSettings.SubSource.allCases, id: \.self) { src in
                            Button((engine.sub.source == src ? "✓ " : "") + src.label) { engine.sub.source = src }
                        }
                    } label: {
                        ConsoleMenuLabel(text: engine.sub.source.label, large: true)
                    }
                    .frame(width: 170)
                }
            } trailing: {
                outputNote(devices.selectedSubOutput, status: engine.subStatus)
            }
            row("Buffer") {
                SegmentedKeys(items: AudioEngineManager.bufferSizes.map { ("\($0)", $0) }, selection: $engine.bufferSize)
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help("Buffer (frames). Nhỏ hơn = trễ thấp hơn nhưng dễ lách tách hơn.")
            } trailing: {
                note("Nhỏ hơn = trễ thấp hơn nhưng dễ lách tách hơn.")
            }
        }
    }

    private func row<Control: View, Trailing: View>(_ label: String, @ViewBuilder control: () -> Control,
                                                    @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 11)).foregroundStyle(Console.label).lineLimit(1)
                .frame(width: 66, alignment: .leading)
            control().frame(minWidth: 200, maxWidth: 420)
            trailing().frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 28)
    }

    /// An output's engine status, else its wireless latency warning, else its summary.
    private func outputNote(_ d: AudioDevice?, status: String? = nil, none: String = "—") -> some View {
        let warning = status ?? d?.wirelessLatencyWarning
        return note(warning ?? (d == nil ? none : summary(d, input: false)), color: warning == nil ? Console.label : Console.warn)
    }

    private func note(_ text: String, color: Color = Console.label) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(color).lineLimit(2).help(text)
    }

    private func deviceMenu(_ list: [AudioDevice], selected: String?, set: @escaping (String?) -> Void) -> some View {
        ConsoleMenu {
            ForEach(list) { d in
                Button((selected == d.uid ? "✓ " : "") + d.name) { set(d.uid) }
            }
        } label: {
            ConsoleMenuLabel(text: list.first { $0.uid == selected }?.name ?? (selected == nil ? "Chưa chọn" : "Đã rút (chờ cắm lại)"), large: true)
        }
    }

    private func summary(_ d: AudioDevice?, input: Bool) -> String {
        guard let d else { return "—" }
        return "\(d.transport.rawValue) • \(input ? d.inputChannels : d.outputChannels) ch • \(AudioDevice.khzLabel(d.nominalSampleRate))"
    }
}

// MARK: - Session info

/// What the running audio path really uses: sample rate, buffer, latency and its parts, clock.
struct SessionInfoView: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        if let s = engine.session {
            HStack(alignment: .top, spacing: 18) {
                info("Sample rate", String(format: "%.0f Hz", s.sampleRate))
                info("Buffer", "\(s.bufferFrames) frames (\(String(format: "%.2f", s.ms(s.bufferFrames))) ms)")
                info("Độ trễ ước tính", String(format: "%.1f ms", s.estimatedLatencyMs),
                     highlight: s.estimatedLatencyMs < 15 ? Console.ok : Console.warn)
                info("Chi tiết", String(format: "2×buffer %.1f + mic %.1f + loa %.1f + DSP %.1f ms",
                                        s.ms(2 * s.bufferFrames), s.ms(s.inputHardwareFrames), s.ms(s.outputHardwareFrames),
                                        s.ms(s.dspLatencyFrames)))
                info("Đồng hồ", s.usesAggregate
                     ? "Aggregate, drift comp: \(s.driftCompensation.map { $0 ? "bật" : "tắt" } ?? "?")"
                     : "Cùng thiết bị")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Hint("Bấm START để mở đường âm thanh. Thông số thực tế (sample rate, buffer, độ trễ) hiện ở đây.")
        }
    }

    private func info(_ title: String, _ value: String, highlight: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Silk(title)
            Text(value).font(Console.monoFont(11)).foregroundStyle(highlight ?? Console.value)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Diagnostics

/// The Chẩn đoán tab: engine counters, the engine log (English, developer diagnostics) and two keys.
struct DebugView: View {
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.editorWidth) private var width

    var body: some View {
        let s = engine.stats
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: width >= 1100 ? 22 : 12) {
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
                Spacer(minLength: 0)
                if width >= 1100 { keys }
            }
            log
            if width < 1100 { keys }
        }
    }

    private var keys: some View {
        HStack(spacing: 8) {
            ConsoleKey("Copy debug info") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(engine.debugReport(), forType: .string)
            }
            ConsoleKey("Reset bộ đếm") { engine.resetStats() }
        }
    }

    /// The engine log in a recessed well, newest line at the bottom. While a snapshot renders (no
    /// scroll views) the last lines are laid out plainly.
    @ViewBuilder private var log: some View {
        if Snapshot.isRendering {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(engine.log.suffix(12).enumerated()), id: \.offset) { _, line in logLine(line) }
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 80, maxHeight: .infinity, alignment: .topLeading)
            .well()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(engine.log.enumerated()), id: \.offset) { i, line in
                            logLine(line).textSelection(.enabled).id(i)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 80, maxHeight: .infinity)
                .well()
                .onChange(of: engine.log.count) { proxy.scrollTo(engine.log.count - 1, anchor: .bottom) }
            }
        }
    }

    private func logLine(_ line: String) -> some View {
        Text(line).font(Console.monoFont(11, weight: .regular)).foregroundStyle(Console.text2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stat(_ title: String, _ value: String, bad: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Console.labelFont(10)).tracking(0.9).textCase(.uppercase).foregroundStyle(Console.label).lineLimit(1)
            Text(value).font(Console.monoFont(11)).foregroundStyle(bad ? Console.mute : Console.value).lineLimit(1)
        }
        .fixedSize(horizontal: width >= 1100, vertical: false)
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
