import LiveMicCore
import SwiftUI

/// Spectrum analyzer + feedback suppressor controls + Ring out, for the selected channel.
/// At most `MixerSettings.maxFeedbackChannels` channels may run the suppressor.
struct FeedbackView: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let i = model.selectedChannel
        let ch = engine.mixer.channels[i]
        let fb = $engine.mixer.channels[i].feedback
        let snap = engine.channelFeedback[i]
        let fixedCount = snap.notches.filter(\.isFixed).count
        let learning = engine.learning[i]
        let locked = limitReason(engine, channel: i, users: engine.mixer.feedbackChannels,
                                 max: MixerSettings.maxFeedbackChannels, what: "Chống hú")
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Toggle("Chống hú", isOn: Binding(get: { engine.mixer.channels[i].feedback.enabled },
                                                 set: { engine.mixer.setFeedback($0, channel: i) }))
                    .toggleStyle(.switch)
                    .disabled(locked != nil)
                Button {
                    engine.learning[i].toggle()
                } label: {
                    Label(learning ? "DỪNG HỌC" : "Ring out / Learn",
                          systemImage: learning ? "stop.circle.fill" : "waveform.badge.magnifyingglass")
                        .frame(minWidth: 150)
                }
                .buttonStyle(.borderedProminent)
                .tint(learning ? .red : .accentColor)
                .disabled(!engine.isRunning || !ch.feedback.enabled)
                .focusable(false)
                Button("Reset notch động") { engine.resetNotches(channel: i, includeFixed: false) }.focusable(false)
                    .disabled(!ch.feedback.enabled)
                Button("Reset tất cả", role: .destructive) { engine.resetNotches(channel: i, includeFixed: true) }.focusable(false)
                Spacer()
                Text("Cố định: \(fixedCount)/\(snap.fixedLimit) • Động: \(snap.notches.count - fixedCount) • Tổng \(snap.notches.count)/12 • Phát hiện: \(snap.detections)")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            .controlSize(.small)

            if let locked {
                Label(locked, systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .padding(6)
                    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            } else if !ch.feedback.enabled {
                Text("Chống hú đang TẮT ở CH \(i + 1). Bật công tắc “Chống hú” ở trên để phân tích phổ và tự đặt notch khi hú "
                     + "(tối đa \(MixerSettings.maxFeedbackChannels) kênh; thường chỉ cần cho kênh mic). \(ch.notches.count) notch cố định đã lưu.")
                    .font(.callout).foregroundStyle(Console.label)
                    .padding(6)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            } else if engine.channelRouting[i].source.isOff {
                Text("CH \(i + 1) chưa có nguồn — chọn nguồn trên strip để phân tích.").font(.callout).foregroundStyle(.orange)
            }
            if learning {
                Text("ĐANG HỌC: tăng Master từ từ (0,5–1 dB mỗi lần). Mỗi khi hú, app tự đặt notch CỐ ĐỊNH. "
                     + "Khi đã đủ to mà không còn hú, bấm DỪNG HỌC rồi lưu preset để giữ các notch này.")
                    .font(.callout).foregroundStyle(.red)
            }
            if learning && snap.fixedLimitHits > 0 {
                Text("Đã đủ \(snap.fixedLimit) notch cố định — notch mới sẽ là notch động (vẫn chống hú nhưng không lưu). "
                     + "Nếu vẫn còn hú, dùng cắt EQ rộng bên dưới hoặc giảm Master.")
                    .font(.callout).foregroundStyle(.orange)
            }
            ForEach(Array(snap.clusters.enumerated()), id: \.offset) { _, c in
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(String(format: "%d notch dồn ở %@–%@ (trung bình %.0f dB): cả dải này đang hú — notch hẹp chỉ đuổi theo tiếng hú. Nên cắt rộng bằng EQ.",
                                c.count, NotchList.hz(c.lowHz), NotchList.hz(c.highHz), c.averageDepthDb))
                        .font(.callout)
                    Button(String(format: "Cắt EQ tại %@", NotchList.hz(c.centerHz))) { engine.applyEQCut(for: c, channel: i) }
                        .controlSize(.small).focusable(false)
                        .help("Dùng band Mid của EQ kênh: cắt −3 dB (bấm lại để cắt thêm −3 dB). Sau đó bấm Reset tất cả và Ring out lại.")
                }
                .padding(6)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            }
            if snap.maxedOut > 0 {
                Text("⚠︎ Có notch đã ở độ sâu tối đa mà vẫn hú (\(snap.maxedOut) lần) — giảm Master hoặc đổi vị trí mic/loa.")
                    .font(.callout).foregroundStyle(.orange)
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 8) {
                    SpectrumView(snapshot: snap, running: engine.isRunning && ch.feedback.enabled)
                        .frame(minHeight: 150, maxHeight: 300)
                    NotchList(channel: i, snapshot: snap)
                }
                .frame(maxWidth: .infinity)
                GroupBox("Thông số phát hiện") {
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
                        Toggle("Bỏ qua đỉnh có chuỗi hài (giọng hát)", isOn: fb.rejectHarmonics)
                    }
                    .controlSize(.small)
                    .padding(4)
                }
                .frame(width: 420)
                .opacity(ch.feedback.enabled ? 1 : 0.6)
            }
        }
        .padding(10)
    }
}

private struct NotchList: View {
    @Environment(AudioEngineManager.self) private var engine
    let channel: Int
    let snapshot: FeedbackSnapshot

    var body: some View {
        GroupBox("Notch đang hoạt động") {
            if snapshot.notches.isEmpty {
                Text("Chưa có notch nào.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(4)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(snapshot.notches.sorted { $0.frequency < $1.frequency }) { n in
                            HStack {
                                Circle().fill(n.isFixed ? Color.purple : Color.orange).frame(width: 8, height: 8)
                                Text(Self.hz(n.frequency)).monospacedDigit().frame(width: 80, alignment: .leading)
                                Text(String(format: "%.0f dB", n.depthDb)).monospacedDigit().frame(width: 56, alignment: .trailing)
                                let cur = snapshot.currentDb.indices.contains(n.slot) ? snapshot.currentDb[n.slot] : n.depthDb
                                Text(String(format: "(hiện %.1f)", cur)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Text(n.isFixed ? "cố định" : "động").font(.caption).foregroundStyle(n.isFixed ? .purple : .orange)
                                Text("\(n.hits)×").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Spacer()
                                Button { engine.removeNotch(slot: n.slot, channel: channel) } label: { Image(systemName: "xmark.circle") }
                                    .buttonStyle(.borderless).focusable(false)
                            }
                            .font(.callout)
                        }
                    }
                    .padding(4)
                }
                .frame(maxHeight: 110)
            }
        }
    }

    static func hz(_ f: Float) -> String { f >= 1000 ? String(format: "%.2f kHz", f / 1000) : String(format: "%.0f Hz", f) }
}

/// Log-frequency spectrum with notch markers. Purple = fixed, orange = live.
struct SpectrumView: View {
    let snapshot: FeedbackSnapshot
    let running: Bool
    private let topDb: Float = 0
    private let bottomDb: Float = -100

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let lo = FeedbackSnapshot.lowHz, hi = FeedbackSnapshot.highHz
            func x(_ f: Double) -> CGFloat { CGFloat(log(f / lo) / log(hi / lo)) * w }
            func y(_ db: Float) -> CGFloat { CGFloat((topDb - max(bottomDb, min(topDb, db))) / (topDb - bottomDb)) * h }

            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.primary.opacity(0.04)))
            // Grid
            for db in stride(from: -80, through: -20, by: 20) {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y(Float(db))))
                p.addLine(to: CGPoint(x: w, y: y(Float(db))))
                ctx.stroke(p, with: .color(.primary.opacity(0.08)))
                ctx.draw(Text("\(db)").font(.system(size: 9)).foregroundStyle(.secondary),
                         at: CGPoint(x: 4, y: y(Float(db)) - 6), anchor: .leading)
            }
            for (f, label) in [(50.0, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"),
                               (2000, "2k"), (5000, "5k"), (10000, "10k")] {
                var p = Path()
                p.move(to: CGPoint(x: x(f), y: 0))
                p.addLine(to: CGPoint(x: x(f), y: h))
                ctx.stroke(p, with: .color(.primary.opacity(0.08)))
                ctx.draw(Text(label).font(.system(size: 9)).foregroundStyle(.secondary),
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
                ctx.fill(fill, with: .color(.green.opacity(0.15)))
                ctx.stroke(line, with: .color(.green), lineWidth: 1.2)
            } else {
                ctx.draw(Text(running ? "Đang chờ dữ liệu…" : "Bấm START để xem phổ").foregroundStyle(.secondary),
                         at: CGPoint(x: w / 2, y: h / 2))
            }

            // Notches: a bar from the top whose length shows the current depth (−18 dB = 1/3 of the height).
            for n in snapshot.notches {
                let cur = snapshot.currentDb.indices.contains(n.slot) ? snapshot.currentDb[n.slot] : n.depthDb
                let color: Color = n.isFixed ? .purple : .orange
                let nx = x(Double(n.frequency))
                let len = CGFloat(-cur / 54) * h
                var p = Path()
                p.move(to: CGPoint(x: nx, y: 0))
                p.addLine(to: CGPoint(x: nx, y: max(6, len)))
                ctx.stroke(p, with: .color(color), lineWidth: 3)
                ctx.draw(Text(String(format: "%@ %.0f", NotchList.hz(n.frequency), cur))
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(color),
                         at: CGPoint(x: nx + 4, y: max(6, len) + 2), anchor: .topLeading)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
