import MuzicBoxCore
import SwiftUI

/// Spectrum analyzer + feedback suppressor controls + Ring out, for the selected channel.
/// At most `MixerSettings.maxFeedbackChannels` channels may run the suppressor.
struct FeedbackView: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.editorWidth) private var width

    var body: some View {
        @Bindable var engine = engine
        let i = model.selectedChannel
        let ch = engine.mixer.channels[i]
        let fb = $engine.mixer.channels[i].feedback
        let snap = engine.channelFeedback[i]
        let learning = engine.learning[i]
        let locked = limitReason(engine, channel: i, users: engine.mixer.feedbackChannels,
                                 max: MixerSettings.maxFeedbackChannels, what: "Chống hú")
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        headerKeys(i, learning: learning, locked: locked != nil)
                        Spacer(minLength: 0)
                        notchCount(snap)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) { headerKeys(i, learning: learning, locked: locked != nil) }
                        notchCount(snap)
                    }
                }

                if let locked {
                    Notice(text: locked, color: Console.warn, icon: "lock.fill")
                } else if !ch.feedback.enabled {
                    Notice(text: "Chống hú đang TẮT ở CH \(i + 1). Bật công tắc “Chống hú” ở trên để phân tích phổ và tự đặt notch khi hú "
                           + "(tối đa \(MixerSettings.maxFeedbackChannels) kênh; thường chỉ cần cho kênh mic). \(ch.notches.count) notch cố định đã lưu.",
                           color: Console.label)
                } else if engine.channelRouting[i].source.isOff {
                    Notice(text: "CH \(i + 1) chưa có nguồn — chọn nguồn trên strip để phân tích.", color: Console.warn)
                }
                if learning {
                    Notice(text: "ĐANG HỌC: tăng Master từ từ (0,5–1 dB mỗi lần). Mỗi khi hú, app tự đặt notch CỐ ĐỊNH. "
                           + "Khi đã đủ to mà không còn hú, bấm DỪNG HỌC rồi lưu preset để giữ các notch này.", color: Console.mute)
                }
                if learning && snap.fixedLimitHits > 0 {
                    Notice(text: "Đã đủ \(snap.fixedLimit) notch cố định — notch mới sẽ là notch động (vẫn chống hú nhưng không lưu). "
                           + "Nếu vẫn còn hú, dùng cắt EQ rộng bên dưới hoặc giảm Master.", color: Console.warn)
                }
                ForEach(Array(snap.clusters.enumerated()), id: \.offset) { _, c in
                    HStack(spacing: 10) {
                        Notice(text: String(format: "%d notch dồn ở %@–%@ (trung bình %.0f dB): cả dải này đang hú — notch hẹp chỉ đuổi theo tiếng hú. Nên cắt rộng bằng EQ.",
                                            c.count, Fmt.hz(c.lowHz), Fmt.hz(c.highHz), c.averageDepthDb),
                               color: Console.warn, icon: "exclamationmark.triangle.fill")
                        ConsoleKey(String(format: "Cắt EQ tại %@", Fmt.hz(c.centerHz))) { engine.applyEQCut(for: c, channel: i) }
                            .help("Dùng band Mid của EQ kênh: cắt −3 dB (bấm lại để cắt thêm −3 dB). Sau đó bấm Reset tất cả và Ring out lại.")
                    }
                }
                if snap.maxedOut > 0 {
                    Notice(text: "Có notch đã ở độ sâu tối đa mà vẫn hú (\(snap.maxedOut) lần) — giảm Master hoặc đổi vị trí mic/loa.",
                           color: Console.warn, icon: "exclamationmark.triangle.fill")
                }

                SpectrumView(snapshot: snap, running: engine.isRunning, enabled: ch.feedback.enabled)
                    .frame(minHeight: 110, maxHeight: 300)
                NotchList(channel: i, snapshot: snap)
            }
            .frame(maxWidth: .infinity)

            Card(dim: !ch.feedback.enabled) {
                Silk("Thông số phát hiện")
                VStack(alignment: .leading, spacing: 3) {
                    ParamSlider("Ngưỡng PAPR", value: fb.paprDb, range: 6...30, step: 0.5, unit: "dB")
                        .help("Đỉnh phải cao hơn phổ xung quanh bấy nhiêu dB. Thấp hơn = nhạy hơn (dễ cắt nhầm).")
                    ParamSlider("Thời gian tồn tại", value: fb.persistenceMs, range: 100...1000, step: 10, unit: "ms")
                    ParamSlider("Độ ổn định tần số", value: fb.stabilityHz, range: 1...15, step: 0.5, unit: "Hz")
                        .help("Tần số được dao động tối đa bấy nhiêu. Giọng có vibrato dao động nhiều hơn.")
                    ParamSlider("Mức tối thiểu", value: fb.minLevelDb, range: -80...(-20), step: 1, unit: "dB")
                    ParamSlider("Q notch", value: fb.q, range: 10...60, step: 1, unit: "")
                    ParamSlider("Độ cắt tối đa", value: fb.maxDepthDb, range: 6...30, step: 1, unit: "dB")
                    ParamSlider("Nhả notch động sau", value: fb.liveReleaseSeconds, range: 3...60, step: 1, unit: "s")
                    ParamSlider("Notch cố định tối đa", value: Binding(
                        get: { Float(engine.mixer.channels[i].feedback.maxFixedNotches) },
                        set: { engine.mixer.channels[i].feedback.maxFixedNotches = Int($0.rounded()) }
                    ), range: 0...10, step: 1, unit: "/ 12")
                        .help("Số slot Ring out được dùng. Phần còn lại luôn để dành cho notch động.")
                    HStack(spacing: 8) {
                        SlideSwitch(isOn: fb.rejectHarmonics, color: Console.feedback)
                        Hint("Bỏ qua đỉnh có chuỗi hài (giọng hát)")
                    }
                    .padding(.top, 2)
                }
            }
            .frame(width: width >= 1000 ? 390 : 330)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
    }

    @ViewBuilder private func headerKeys(_ i: Int, learning: Bool, locked: Bool) -> some View {
        SectionTitle("Chống hú")
        SlideSwitch(isOn: Binding(get: { engine.mixer.channels[i].feedback.enabled },
                                  set: { engine.mixer.setFeedback($0, channel: i) }),
                    color: Console.feedback)
            .disabled(locked).opacity(locked ? 0.4 : 1)
        ConsoleKey(learning ? "DỪNG HỌC" : "Ring out (học)", lit: learning, color: Console.mute) { engine.learning[i].toggle() }
            .disabled(!engine.isRunning || !engine.mixer.channels[i].feedback.enabled)
        ConsoleKey("Reset notch động") { engine.resetNotches(channel: i, includeFixed: false) }
            .disabled(!engine.mixer.channels[i].feedback.enabled)
        ConsoleKey("Reset tất cả") { engine.resetNotches(channel: i, includeFixed: true) }
    }

    private func notchCount(_ snap: FeedbackSnapshot) -> some View {
        let fixedCount = snap.notches.filter(\.isFixed).count
        return Text("Cố định: \(fixedCount)/\(snap.fixedLimit) • Động: \(snap.notches.count - fixedCount) • Tổng \(snap.notches.count)/12 • Phát hiện: \(snap.detections)")
            .font(.system(size: 11)).monospacedDigit().foregroundStyle(Console.label).lineLimit(1)
    }
}

/// One-line (wrapping) notice on a page: tinted panel with a 3 pt bar in the status colour.
struct Notice: View {
    let text: String
    var color: Color = Console.warn
    var icon: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(color) }
            Text(text).font(.system(size: 11)).foregroundStyle(color == Console.label ? Console.text2 : Console.value)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { ZStack { Console.well; color.opacity(0.14) } }
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.edge, lineWidth: 1))
    }
}

/// The active notches as chips: frequency · depth (current) · fixed / live · hits, with a remove key.
private struct NotchList: View {
    @Environment(AudioEngineManager.self) private var engine
    let channel: Int
    let snapshot: FeedbackSnapshot

    var body: some View {
        HStack(spacing: 8) {
            Silk("Notch đang hoạt động")
            if snapshot.notches.isEmpty {
                Text("Chưa có notch nào.").font(.system(size: 11)).foregroundStyle(Console.label)
                Spacer(minLength: 0)
            } else {
                HScroll {
                    HStack(spacing: 4) {
                        ForEach(snapshot.notches.sorted { $0.frequency < $1.frequency }) { n in chip(n) }
                    }
                }
                .frame(height: 20 + (Snapshot.isRendering ? 0 : MixerLayout.scrollerInset))
            }
        }
        .frame(minHeight: 20)
    }

    private func chip(_ n: NotchInfo) -> some View {
        let cur = snapshot.currentDb.indices.contains(n.slot) ? snapshot.currentDb[n.slot] : n.depthDb
        return HStack(spacing: 5) {
            Text(String(format: "%@ · %.0f dB (hiện %.1f) · %@ · %d×", Fmt.hz(n.frequency), n.depthDb, cur, n.isFixed ? "cố định" : "động", n.hits))
                .font(Console.monoFont(10)).foregroundStyle(Console.warn.opacity(n.isFixed ? 1 : 0.75)).lineLimit(1).fixedSize()
            Button { engine.removeNotch(slot: n.slot, channel: channel) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Console.text2)
                    .frame(width: 14, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
            .help("Xoá notch này")
        }
        .padding(.leading, 6).padding(.trailing, 2)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 2).fill(Console.warn.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.warn.opacity(n.isFixed ? 0.7 : 0.35), lineWidth: 1))
    }
}

/// Log-frequency spectrum with notch markers (solid = fixed, dashed = live), in a recessed well.
struct SpectrumView: View {
    let snapshot: FeedbackSnapshot
    let running: Bool
    let enabled: Bool
    private let topDb: Float = 0
    private let bottomDb: Float = -100

    static func idleText(running: Bool, enabled: Bool) -> String {
        if !enabled { return "Bật Chống hú để xem phổ" }
        return running ? "Đang chờ dữ liệu…" : "Bấm START để xem phổ"
    }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let lo = FeedbackSnapshot.lowHz, hi = FeedbackSnapshot.highHz
            func x(_ f: Double) -> CGFloat { CGFloat(log(f / lo) / log(hi / lo)) * w }
            func y(_ db: Float) -> CGFloat { CGFloat((topDb - max(bottomDb, min(topDb, db))) / (topDb - bottomDb)) * h }

            // Grid
            for db in stride(from: -80, through: -20, by: 20) {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y(Float(db))))
                p.addLine(to: CGPoint(x: w, y: y(Float(db))))
                ctx.stroke(p, with: .color(.white.opacity(0.08)))
                ctx.draw(Text("\(db)").font(Console.monoFont(9)).foregroundStyle(Console.label),
                         at: CGPoint(x: 4, y: y(Float(db)) - 6), anchor: .leading)
            }
            for (f, label) in [(50.0, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"),
                               (2000, "2k"), (5000, "5k"), (10000, "10k")] {
                var p = Path()
                p.move(to: CGPoint(x: x(f), y: 0))
                p.addLine(to: CGPoint(x: x(f), y: h))
                ctx.stroke(p, with: .color(.white.opacity(0.08)))
                ctx.draw(Text(label).font(Console.monoFont(9)).foregroundStyle(Console.label),
                         at: CGPoint(x: x(f) + 2, y: h - 2), anchor: .bottomLeading)
            }

            // Spectrum
            let s = snapshot.spectrum
            if s.count > 1 {
                var line = Path()
                var fill = Path()
                fill.move(to: CGPoint(x: 0, y: h))
                for (i, db) in s.enumerated() {
                    let pt = CGPoint(x: x(FeedbackSnapshot.frequency(ofPoint: i)), y: y(db))
                    if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                    fill.addLine(to: pt)
                }
                fill.addLine(to: CGPoint(x: w, y: h))
                fill.closeSubpath()
                ctx.fill(fill, with: .color(Console.feedback.opacity(0.12)))
                ctx.stroke(line, with: .color(Console.feedback.opacity(0.9)), lineWidth: 1.2)
            } else {
                ctx.draw(Text(Self.idleText(running: running, enabled: enabled)).font(.system(size: 12)).foregroundStyle(Console.label),
                         at: CGPoint(x: w / 2, y: h / 2))
            }

            // Notches: a bar from the top whose length shows the current depth (−18 dB = 1/3 of the height).
            for n in snapshot.notches {
                let cur = snapshot.currentDb.indices.contains(n.slot) ? snapshot.currentDb[n.slot] : n.depthDb
                let nx = x(Double(n.frequency))
                let len = CGFloat(-cur / 54) * h
                var p = Path()
                p.move(to: CGPoint(x: nx, y: 0))
                p.addLine(to: CGPoint(x: nx, y: max(6, len)))
                ctx.stroke(p, with: .color(Console.warn), style: StrokeStyle(lineWidth: n.isFixed ? 3 : 2, dash: n.isFixed ? [] : [4, 3]))
                ctx.draw(Text(String(format: "%@ %.0f", Fmt.hz(n.frequency), cur))
                            .font(Console.monoFont(9)).foregroundStyle(Console.warn),
                         at: CGPoint(x: nx + 4, y: max(6, len) + 2), anchor: .topLeading)
            }
        }
        .well()
    }
}
