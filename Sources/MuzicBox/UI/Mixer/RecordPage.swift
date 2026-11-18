import AppKit
import MuzicBoxCore
import SwiftUI

extension AppModel {
    var recordKeyActive: Bool { isRecording || recordingState == .waitingForEngine }
    var recordKeyEnabled: Bool { recordKeyActive || canStartRecording }

    func pressRecordKey() {
        if recordingBusy {
            stopRecording()
        } else if startRecording() != nil {
            page = .record
        }
    }
}

enum RecordText {
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.isFinite ? seconds : 0))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func remaining(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "–" }
        let minutes = Int(seconds / 60)
        if minutes >= 100 * 60 { return "hơn 99 giờ" }
        if minutes >= 60 { return "\(minutes / 60) giờ \(minutes % 60) phút" }
        return "\(minutes) phút"
    }

    static func dropouts(_ ms: Double) -> String {
        String(format: "%.0f ms", ms.isFinite ? ms : 0)
    }

    static func path(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

struct RecordKey: View {
    let tier: TopBarTier
    let keyCap: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let active = model.recordKeyActive
        let enabled = model.recordKeyEnabled
        let finalizing = model.recordingState == .finalizing
        Button { model.pressRecordKey() } label: {
            HStack(spacing: tier == .narrow ? 4 : 6) {
                if !(active && tier == .narrow) {
                    Circle().fill(active ? Console.keyText : enabled ? Console.mute : Console.disabled).frame(width: 7, height: 7)
                }
                if active {
                    Live {
                        Text(RecordText.clock(model.recordingElapsed)).font(Console.monoFont(12, weight: .semibold))
                    }
                } else {
                    Text(finalizing ? "LƯU…" : "GHI").font(Console.labelFont(13, weight: .bold)).tracking(tier == .narrow ? 0.6 : 1.2)
                }
                if keyCap { KeyCap(text: "⌘R", lit: active) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(!enabled ? Console.disabled : active ? Console.keyText : Console.value)
            .frame(width: TopBarMetrics.recordKeyWidth(tier, keyCap: keyCap), height: 28)
            .background(KeyFace(lit: active, color: Console.mute))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .keyboardShortcut("r", modifiers: .command)
        .disabled(!enabled)
        .help(help)
        .contextMenu {
            Button("Mở cài đặt ghi âm") { model.page = .record }
        }
    }

    private var help: String {
        switch model.recordingState {
        case .recording: return "Đang ghi — bấm để dừng (⌘R)"
        case .waitingForEngine: return "Âm thanh đang khởi động lại, bản ghi mới sẽ tự bắt đầu. Bấm để dừng ghi (⌘R)"
        case .finalizing: return "Đang lưu file, chờ giây lát…"
        case .idle, .failed:
            return model.canStartRecording
                ? "Ghi các nguồn đã chọn (⌘R). Chuột phải: mở cài đặt ghi âm."
                : "Bấm START trước khi ghi âm."
        }
    }
}

struct RecordPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.editorWidth) private var width

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.recordingBusy {
                Label("Đang ghi — dừng ghi để đổi nguồn, tín hiệu kênh, định dạng hoặc thư mục.", systemImage: "lock.fill")
                    .font(.system(size: 11)).foregroundStyle(Console.warn)
            }
            if width >= 1100 {
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 12) {
                        RecordSourcesCard()
                        RecordTapCard()
                    }
                    VStack(spacing: 12) {
                        RecordFormatCard()
                        RecordFolderCard()
                    }
                    RecordStatusCard().frame(width: 360)
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 12) {
                        RecordStatusCard()
                        RecordSourcesCard()
                        RecordTapCard()
                    }
                    VStack(spacing: 12) {
                        RecordFormatCard()
                        RecordFolderCard()
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
    }
}

private struct RecordSourcesCard: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        let sources = model.recordableSources
        let settings = model.recordingSettings
        let locked = model.recordingBusy
        Card(title: "Nguồn ghi", dim: locked) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(sources) { item in
                    SourceRow(label: item.label, on: settings.contains(item.source), meter: meter(item.source)) {
                        model.setRecordingSource(item.source, enabled: !settings.contains(item.source))
                    }
                }
            }
            .disabled(locked)
            if !sources.contains(where: { settings.contains($0.source) }) {
                Hint("Chưa chọn nguồn nào — chọn ít nhất một nguồn để ghi.", color: Console.warn)
            }
            Hint("Mỗi nguồn ghi ra một file riêng.")
            Hint("Toàn bộ mix: lấy sau limiter, trước MASTER — vẫn ghi được khi MUTE ALL.")
        }
    }

    private func meter(_ source: RecordingSource) -> () -> (CGFloat, CGFloat?) {
        let engine = engine
        switch source {
        case .mix:
            return {
                let m = engine.live.output
                return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
            }
        case .channel(let i):
            return {
                let m = engine.live.channels[i].input
                return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
            }
        }
    }
}

private struct SourceRow: View {
    let label: String
    let on: Bool
    let meter: () -> (CGFloat, CGFloat?)
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    KeyFace(lit: on, color: Console.mute, radius: 2, flat: true)
                        .frame(width: 14, height: 14)
                        .overlay {
                            if on {
                                Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(Console.keyText)
                            }
                        }
                    Text(label).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(on ? Console.value : Console.text2)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
            FastHBar(read: meter, colors: StripStyle.meterColors(), height: 4)
                .frame(width: 72, height: 4)
                .help("Mức tín hiệu hiện tại")
        }
        .frame(height: 22)
    }
}

private struct ChoiceRow: View {
    let title: String
    let hint: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                ZStack {
                    Circle().fill(Console.well)
                    Circle().strokeBorder(Console.edge, lineWidth: 1)
                    if selected { Circle().fill(Console.lcd).padding(4) }
                }
                .frame(width: 14, height: 14)
                .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Console.labelFont(12, weight: .bold)).tracking(0.8).textCase(.uppercase)
                        .foregroundStyle(selected ? Console.value : Console.text2).lineLimit(1)
                    Hint(hint)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
    }
}

private struct RecordTapCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let tap = model.recordingSettings.tap
        let locked = model.recordingBusy
        Card(title: "Tín hiệu kênh", dim: locked) {
            ForEach(RecordingTapMode.allCases, id: \.self) { mode in
                ChoiceRow(title: mode.label, hint: hint(mode), selected: tap == mode) { model.setRecordingTap(mode) }
            }
            .disabled(locked)
            Hint("Không áp dụng cho Toàn bộ mix.")
        }
    }

    private func hint(_ mode: RecordingTapMode) -> String {
        switch mode {
        case .processed: return "Đã qua EQ, comp và các xử lý khác; chưa qua pan, fader, mute."
        case .raw: return "Ngay sau GAIN, chưa qua xử lý — tiện để mix lại sau."
        }
    }
}

private struct RecordFormatCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let format = model.recordingSettings.format
        let locked = model.recordingBusy
        Card(title: "Định dạng", dim: locked) {
            ForEach(RecordingFormat.allCases, id: \.self) { f in
                ChoiceRow(title: f.label + (f == .default ? " · mặc định" : ""), hint: f.hint, selected: format == f) {
                    model.setRecordingFormat(f)
                }
            }
            .disabled(locked)
        }
    }
}

private struct RecordFolderCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let url = model.recordingSettings.destination
        Card(title: "Thư mục lưu") {
            Text(RecordText.path(url))
                .font(Console.monoFont(11)).foregroundStyle(Console.value)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                .well()
                .help(url.path)
            HStack(spacing: 8) {
                ConsoleKey("Chọn…") { choose(from: url) }
                    .disabled(model.recordingBusy)
                    .help(model.recordingBusy ? "Dừng ghi trước khi đổi thư mục" : "Chọn thư mục lưu bản ghi")
                ConsoleKey("Hiện trong Finder") { reveal(url) }
                    .help("Mở thư mục lưu trong Finder")
                Spacer(minLength: 0)
            }
        }
    }

    private func choose(from url: URL) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = url
        panel.prompt = "Chọn"
        panel.message = "Chọn thư mục lưu bản ghi"
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        model.setRecordingDestination(picked)
    }

    private func reveal(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }
}

private struct RecordStatusCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let active = model.recordKeyActive
        Card(title: "Trạng thái") {
            HStack(spacing: 10) {
                stateLight
                Spacer(minLength: 0)
                LCDReadout(text: RecordText.clock(model.recordingElapsed), size: 20)
            }
            LitButton(title: active ? "Dừng ghi" : "Ghi", lit: active, color: Console.mute, height: 28) { model.pressRecordKey() }
                .disabled(!model.recordKeyEnabled)
                .opacity(model.recordKeyEnabled ? 1 : 0.45)
            if !model.recordKeyEnabled && model.recordingState != .finalizing {
                Hint("Bấm START trước khi ghi âm.")
            }
            HStack(alignment: .top, spacing: 16) {
                readout("Dung lượng", RecordText.bytes(model.recordingBytesWritten))
                readout("Còn trống", RecordText.remaining(model.recordingRemainingSeconds))
                    .help("Thời gian còn ghi được với dung lượng trống của ổ đĩa")
                readout("Rớt tiếng", RecordText.dropouts(model.recordingDroppedMilliseconds),
                        color: model.recordingDroppedMilliseconds > 0 ? Console.warn : Console.value)
                    .help("Âm thanh bị mất trong file vì ổ đĩa ghi không kịp")
            }
            if let message = model.recordingErrorMessage {
                errorRow(message)
            }
            takes
        }
    }

    private var stateLight: some View {
        Group {
            switch model.recordingState {
            case .recording: StateLight(text: "Đang ghi", color: Console.mute)
            case .waitingForEngine: StateLight(text: "Chờ khởi động", color: Console.warn)
            case .finalizing: StateLight(text: "Đang lưu…", color: Console.warn)
            case .failed: StateLight(text: "Lỗi", color: Console.mute, solid: true)
            case .idle: StateLight(text: "Chưa ghi", color: Console.label)
            }
        }
        .fixedSize()
    }

    private func readout(_ title: String, _ value: String, color: Color = Console.value) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Silk(title)
            Text(value).font(Console.monoFont(12)).foregroundStyle(color).lineLimit(1).fixedSize()
        }
    }

    private func errorRow(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ConsoleTag(text: "Lỗi")
            Text(message).font(.system(size: 12, weight: .medium)).foregroundStyle(Console.value)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            ConsoleKey("Đóng", height: 20) { model.clearRecordingError() }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 2).fill(Console.mute.opacity(0.16)))
        .overlay(alignment: .leading) { Rectangle().fill(Console.mute).frame(width: 3) }
    }

    @ViewBuilder private var takes: some View {
        Silk("Bản ghi gần đây")
        if model.lastTakes.isEmpty {
            Hint("Chưa có bản ghi nào. Bấm GHI hoặc ⌘R để bắt đầu.")
        } else {
            ForEach(model.lastTakes.prefix(5)) { take in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            if take.error != nil {
                                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(Console.warn)
                            }
                            Text(take.startedAt.formatted(date: .omitted, time: .standard) + " · " + RecordText.clock(take.duration))
                                .font(Console.monoFont(11)).foregroundStyle(Console.value).lineLimit(1)
                        }
                        Text("\(take.format.label) · \(take.files.count) file")
                            .font(.system(size: 11)).foregroundStyle(Console.label).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    ConsoleKey("Hiện trong Finder", height: 20) {
                        NSWorkspace.shared.activateFileViewerSelecting(take.files)
                    }
                    .disabled(take.files.isEmpty)
                }
                .help(take.error?.userMessage ?? take.files.map(\.lastPathComponent).joined(separator: "\n"))
            }
        }
    }
}
