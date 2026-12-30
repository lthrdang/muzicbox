import AppKit
import MuzicBoxCore
import SwiftUI

/// The console's editor ("màn hình"): the header (context selector, channel chips, title), the
/// signal-chain bar of the context, and the selected page.
struct ScreenView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        VStack(spacing: 0) {
            EditorHeader()
            GeometryReader { geo in
                VStack(spacing: 0) {
                    if model.page.context != .system { SignalChainBar() }
                    page.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .environment(\.editorWidth, geo.size.width)
            }
        }
        .background(Console.strip)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Console.edge, lineWidth: 1))
        .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var page: some View {
        switch model.page {
        case .setup: VScroll { SetupPage() }
        case .input: VScroll { InputPage() }
        case .preamp: VScroll { PreampPage() }
        case .feedback: VScroll { FeedbackView() }
        case .tune: VScroll { TunePage() }
        case .eq: EQPage()
        case .comp: VScroll { CompPage() }
        case .reverb: VScroll { ReverbPage() }
        case .echo: VScroll { EchoPage() }
        case .monitor: VScroll { MonitorPage() }
        case .sub: VScroll { SubPage() }
        case .mainEQ: MainEQPage()
        case .main: VScroll { MainPage() }
        case .presets: VScroll { PresetPage() }
        case .record: VScroll { RecordPage() }
        case .debug: DebugView().padding(12)
        }
    }
}

/// Vertical scrolling for a page that may be taller than the screen (while rendering a snapshot: laid
/// out unscrolled and clipped, like the scroll view at offset 0).
struct VScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        if Snapshot.isRendering {
            Color.clear
                .overlay(alignment: .topLeading) {
                    content().fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .clipped()
        } else {
            ScrollView(.vertical) { content().frame(maxWidth: .infinity, alignment: .topLeading) }
        }
    }
}

/// Re-evaluates its content ~10×/s while `active` (small SwiftUI drawings that follow a live level,
/// e.g. the dot on a transfer curve); static otherwise.
struct Polled<Content: View>: View {
    let active: Bool
    @ViewBuilder var content: () -> Content
    var body: some View {
        if active {
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in content() }
        } else {
            content()
        }
    }
}

// MARK: - Shared page pieces

/// Inline title row of a page: section title, the block's on/off switch, then keys and a note.
/// `lockedReason`: turning it on is not allowed right now (the 2-channel limit); shown instead of the note.
struct TitleRow<Trailing: View>: View {
    let title: String
    var color: Color = Console.lcd
    var enabled: Binding<Bool>?
    var note: String?
    var lockedReason: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        let lockedOff = lockedReason != nil && enabled?.wrappedValue != true
        HStack(spacing: 10) {
            SectionTitle(title)
            if let enabled {
                SlideSwitch(isOn: enabled, color: color)
                    .disabled(lockedOff).opacity(lockedOff ? 0.4 : 1)
            }
            trailing()
            if lockedOff, let lockedReason {
                Label(lockedReason, systemImage: "lock.fill").font(.system(size: 11)).foregroundStyle(Console.warn).lineLimit(2)
            } else if let note {
                Text(note).font(.system(size: 11)).foregroundStyle(Console.label).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 24)
    }
}

extension TitleRow where Trailing == EmptyView {
    init(title: String, color: Color = Console.lcd, enabled: Binding<Bool>? = nil, note: String? = nil, lockedReason: String? = nil) {
        self.init(title: title, color: color, enabled: enabled, note: note, lockedReason: lockedReason) { EmptyView() }
    }
}

/// Gain reduction as a horizontal LED bar (0…20 dB, filling from the right) under its number.
private struct GRRow: View {
    let gr: Float
    var color: Color = Console.comp

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Silk("GR")
                Text(String(format: "%.1f dB", gr)).font(Console.monoFont(10)).foregroundStyle(Console.value)
            }
            GRMeter(db: gr, color: color, height: 8)
        }
    }
}

/// Why the feedback suppressor / autotune cannot be turned on for `channel` (both already used on
/// `max` other channels), nil when it can.
@MainActor
func limitReason(_ engine: AudioEngineManager, channel: Int, users: [Int], max: Int, what: String) -> String? {
    let users = users.filter { !engine.channelRouting[$0].source.isOff }
    guard !users.contains(channel), users.count >= max else { return nil }
    let names = users.map { "CH \($0 + 1) (\(engine.mixer.channels[$0].name))" }.joined(separator: ", ")
    return "\(what) đã dùng ở \(names) — tối đa \(max) kênh. Tắt ở một kênh đó trước."
}

/// Log-frequency grid shared by the EQ / HPF graphs.
struct FreqGrid {
    static let lo = 20.0, hi = 20_000.0
    static func x(_ f: Double, _ w: CGFloat) -> CGFloat { CGFloat(log(f / lo) / log(hi / lo)) * w }
    static func f(_ x: CGFloat, _ w: CGFloat) -> Double { lo * pow(hi / lo, Double(x / w)) }

    static func draw(_ ctx: GraphicsContext, _ size: CGSize, dbRange: Double, labelEvery: Double) {
        let w = size.width, h = size.height
        for f in [50.0, 100, 200, 500, 1000, 2000, 5000, 10000] {
            var p = Path(); p.move(to: CGPoint(x: x(f, w), y: 0)); p.addLine(to: CGPoint(x: x(f, w), y: h))
            ctx.stroke(p, with: .color(.white.opacity(0.08)))
            ctx.draw(Text(f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))").font(Console.monoFont(9)).foregroundStyle(Console.label),
                     at: CGPoint(x: x(f, w) + 2, y: h - 2), anchor: .bottomLeading)
        }
        for db in stride(from: -dbRange, through: dbRange, by: labelEvery) {
            let y = h / 2 - CGFloat(db / dbRange) * h / 2
            var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y))
            ctx.stroke(p, with: .color(.white.opacity(db == 0 ? 0.25 : 0.08)))
            ctx.draw(Text(String(format: "%+.0f", db)).font(Console.monoFont(9)).foregroundStyle(Console.label),
                     at: CGPoint(x: 3, y: y - 1), anchor: .bottomLeading)
        }
    }
}

// MARK: - Setup

private struct SetupPage: View {
    @Environment(\.editorWidth) private var width

    var body: some View {
        Group {
            if width >= 1240 {
                HStack(alignment: .top, spacing: 12) {
                    devices
                    RemotePanel().frame(width: 380)
                    shortcuts.frame(width: 320)
                }
            } else {
                VStack(spacing: 12) {
                    devices
                    HStack(alignment: .top, spacing: 12) {
                        RemotePanel()
                        shortcuts
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
    }

    private var devices: some View {
        Card {
            Silk("Thiết bị")
            RoutingView()
            Hint("Nguồn của từng kênh chọn ngay trên strip (Tắt / kênh interface / app).")
            SessionInfoView()
        }
    }

    private var shortcuts: some View {
        Card {
            Silk("Phím tắt & thao tác")
            HStack(spacing: 6) {
                KeyCap(text: "Space")
                Hint("bật/tắt MUTE tổng")
                KeyCap(text: "Esc")
                Hint("mute ngay (panic)")
            }
            Hint("Knob/fader: kéo lên/xuống, giữ ⌥ để chỉnh tinh, nhấp đúp = giá trị mặc định (riêng fader MAIN không có mặc định)")
            Hint("Bấm vào một strip để chọn kênh — màn hình chỉnh kênh đang chọn.")
            Hint("Đèn HPF/GATE/EQ/COMP/FB/TUNE trên strip: sáng = đang bật, bấm = mở trang đó • nhấp đúp tên kênh để đổi tên")
        }
    }
}

// MARK: - HPF / Gate

private struct InputPage: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.editorWidth) private var width

    var body: some View {
        @Bindable var engine = engine
        let i = model.selectedChannel
        let s = engine.mixer.channels[i]
        let c = $engine.mixer.channels[i]
        HStack(alignment: .top, spacing: 12) {
            // Same gain / polarity / input meter as the strip.
            Card(title: "ĐẦU VÀO", accessory: AnyView(
                TinyToggle(title: "Ø", lit: s.invert, color: Console.input, width: 22, height: 16) { engine.mixer.channels[i].invert.toggle() }
                    .help("Đảo pha (polarity)"))) {
                HStack(alignment: .top, spacing: 12) {
                    Knob(label: "GAIN", value: c.inputGainDb, range: -12...24, defaultValue: 0,
                         unit: "dB", step: 0.5, color: Console.input, size: 44)
                    VStack(alignment: .leading, spacing: 5) {
                        Silk("Mức vào (sau gain)")
                        FastHBar(read: {
                            let m = engine.live.channels[i].input
                            return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
                        }, colors: StripStyle.meterColors(), height: 8)
                        Polled(active: engine.isRunning) {
                            Text("Đỉnh \(Fmt.db(engine.isRunning ? engine.live.channels[i].input.peakDb : -90)) dB")
                                .font(Console.monoFont(10)).foregroundStyle(Console.text2)
                        }
                    }
                    .padding(.top, 12)
                }
                Hint("Chỉnh GAIN để đỉnh nằm quanh −18…−12 dB khi hát to nhất.")
            }
            .frame(width: width >= 1000 ? 250 : 220)

            Card(title: "HIGH-PASS", color: Console.hpf, enabled: c.highPass.enabled, dim: !s.highPass.enabled) {
                HStack(alignment: .top, spacing: 12) {
                    Knob(label: "TẦN SỐ", value: c.highPass.frequency, range: 60...200, defaultValue: 100,
                         unit: "Hz", log: true, step: 1, color: Console.hpf, size: 44)
                    Canvas { ctx, size in
                        FreqGrid.draw(ctx, size, dbRange: 24, labelEvery: 12)
                        var p = Path()
                        for k in 0...200 {
                            let x = size.width * CGFloat(k) / 200
                            let db = Response.highPassDb(s.highPass, at: FreqGrid.f(x, size.width))
                            let y = size.height / 2 - CGFloat(max(-24, min(24, db)) / 24) * size.height / 2
                            if k == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                        }
                        ctx.stroke(p, with: .color(Console.hpf.opacity(s.highPass.enabled ? 1 : 0.3)), lineWidth: 2)
                    }
                    .frame(height: 84)
                    .well()
                }
                Hint("24 dB/oct — cắt tiếng ù, rung bàn, gió")
            }

            Card(title: "NOISE GATE", color: Console.gate, enabled: c.gate.enabled, dim: !s.gate.enabled) {
                HStack(alignment: .top, spacing: 10) {
                    Knob(label: "NGƯỠNG", value: c.gate.thresholdDb, range: -80...(-20), defaultValue: -55,
                         unit: "dB", step: 0.5, color: Console.gate, size: 44)
                    Knob(label: "RANGE", value: c.gate.rangeDb, range: -60...(-6), defaultValue: -30,
                         unit: "dB", step: 1, color: Console.gate, size: 44)
                    Knob(label: "RELEASE", value: c.gate.releaseMs, range: 50...1000, defaultValue: 200,
                         unit: "ms", log: true, step: 5, color: Console.gate, size: 44)
                    Spacer(minLength: 0)
                    Live {
                        let d = engine.stripDynamics[i]
                        VStack(alignment: .trailing, spacing: 3) {
                            ConsoleTag(text: s.gate.enabled ? (d.gateOpen ? "GATE MỞ" : "GATE ĐÓNG") : "GATE BYPASS",
                                       color: !s.gate.enabled ? Console.off : d.gateOpen ? Console.ok : Console.warn)
                            Text(String(format: "gain %.0f dB", d.gateGainDb)).font(Console.monoFont(10)).foregroundStyle(Console.label)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Silk("Mức vào · ngưỡng")
                    // Level (CALayer, 30 Hz) with the threshold as the white mark (−90…0 dB scale).
                    FastHBar(read: {
                        let m = engine.live.channels[i].input
                        let f = { (db: Float) in CGFloat(min(1, max(0, (db + 90) / 90))) }
                        return (f(m.peakDb), f(engine.mixer.channels[i].gate.thresholdDb))
                    }, colors: [Console.gate], height: 8)
                    Hint("Vạch trắng = ngưỡng. Mức vào (đỉnh) phải vượt vạch khi bạn nói thì gate mới mở.")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
    }
}

// MARK: - Tune

private struct TunePage: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.editorWidth) private var width

    var body: some View {
        @Bindable var engine = engine
        let i = model.selectedChannel
        let t = engine.mixer.channels[i].autotune
        let c = $engine.mixer.channels[i]
        let locked = limitReason(engine, channel: i, users: engine.mixer.tuneChannels, max: MixerSettings.maxTuneChannels, what: "Autotune")
        let wide = width >= 1000
        HStack(alignment: .top, spacing: 12) {
            Live {
                let d = engine.stripDynamics[i]
                VStack(spacing: 6) {
                    let heard: String = {
                        guard d.tuneHz > 0 else { return "—" }
                        return TuneScale.name(ofMidi: 69 + 12 * log2f(d.tuneHz / 440))
                    }()
                    Silk("NGHE")
                    LCDReadout(text: heard, size: 30)
                    Text(d.tuneHz > 0 ? String(format: "%.1f Hz", d.tuneHz) : "không có cao độ rõ")
                        .font(Console.monoFont(10)).foregroundStyle(Console.label)
                    CentsNeedle(cents: d.tuneHz > 0 ? Self.offCents(d.tuneHz) : nil)
                        .frame(height: 24)
                    HStack(spacing: 6) {
                        Text("→ \(TuneScale.name(ofMidi: d.tuneTargetMidi))").font(Console.monoFont(12, weight: .semibold))
                            .foregroundStyle(Console.tune)
                        Text(String(format: "đang sửa %+.0f¢", d.tuneCents)).font(Console.monoFont(10)).foregroundStyle(Console.text2)
                    }
                }
                .padding(12)
                .frame(width: wide ? 240 : 190)
                .frame(maxHeight: .infinity)
                .well(radius: 3)
            }

            VStack(alignment: .leading, spacing: 8) {
                TitleRow(title: "AUTOTUNE", color: Console.tune,
                         enabled: Binding(get: { engine.mixer.channels[i].autotune.enabled },
                                          set: { engine.setAutotune($0, channel: i) }),
                         note: "Thêm ~2–5 ms trễ khi bật. Hát một nốt rõ (không hợp âm). Tối đa \(MixerSettings.maxTuneChannels) kênh.",
                         lockedReason: locked)
                Group {
                    row("GIỌNG (KEY)", wide: wide) {
                        SegmentedKeys(items: (0..<12).map { (TuneScale.noteNames[$0], $0) },
                                      selection: Binding(get: { engine.mixer.channels[i].autotune.key },
                                                         set: { engine.mixer.channels[i].autotune.key = $0
                                                                engine.mixer.channels[i].autotune.autoKey = false }),
                                      color: Console.tune, small: !wide)
                    }
                    row("THANG ÂM", wide: wide) {
                        SegmentedKeys(items: TuneScale.allCases.map { ($0.label, $0) },
                                      selection: Binding(get: { engine.mixer.channels[i].autotune.scale },
                                                         set: { engine.mixer.channels[i].autotune.scale = $0
                                                                engine.mixer.channels[i].autotune.autoKey = false }),
                                      color: Console.tune, small: !wide)
                    }
                    HStack(spacing: 8) {
                        LitButton(title: "TỰ ĐỘNG", lit: t.autoKey, color: Console.tune, width: 190, height: 26) {
                            engine.mixer.channels[i].autotune.autoKey.toggle()
                        }
                        .help("Tự chọn giọng theo bài nhạc đang phát trên các kênh app (cần khoảng 10–20 giây nhạc để nhận ra). Chọn tay giọng hoặc thang âm sẽ tắt chế độ này.")
                        Text(Self.keyReadout(engine.keySnapshot, on: t.autoKey))
                            .font(Console.monoFont(11)).foregroundStyle(Self.keyReadoutColor(engine.keySnapshot))
                            .lineLimit(1).truncationMode(.tail)
                        if t.autoKey {
                            LitButton(title: "DÒ LẠI", lit: false, color: Console.tune, width: 70, height: 22) {
                                engine.resetKeyDetection()
                            }
                            .help("Bỏ giọng đã nhận ra và nghe lại từ đầu")
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(alignment: .top, spacing: 14) {
                        Knob(label: "TỐC ĐỘ CHỈNH", value: c.autotune.retuneMs, range: 0...400, defaultValue: 40,
                             unit: "ms", step: 5, color: Console.tune, size: 44)
                            .opacity(t.hardTune ? 0.4 : 1).disabled(t.hardTune)
                        Knob(label: "ĐỘ MẠNH", value: c.autotune.amountPercent, range: 0...100, defaultValue: 100,
                             unit: "%", step: 1, color: Console.tune, size: 44)
                        Knob(label: "MIX", value: c.autotune.mixPercent, range: 0...100, defaultValue: 100,
                             unit: "%", step: 1, color: Console.tune, size: 44)
                        VStack(alignment: .leading, spacing: 5) {
                            LitButton(title: "HARD TUNE (RAP)", lit: t.hardTune, color: Console.tune, width: 190, height: 26) {
                                engine.mixer.channels[i].autotune.hardTune.toggle()
                            }
                            Hint("Bắt cả giọng nói/khàn, giữ qua phụ âm, tốc độ = 0")
                            if t.hardTune && t.scale == .chromatic {
                                Hint("Mẹo: chọn Ngũ cung thứ theo giọng của beat.", color: Console.warn)
                            }
                        }
                        .padding(.top, 12)
                        Spacer(minLength: 0)
                    }
                    Hint("0 ms = robot (T-Pain) • 20–80 ms = rõ mà tự nhiên • 150+ ms = rất nhẹ")
                }
                .opacity(t.enabled ? 1 : 0.55)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
    }

    /// One-line state of the key detector next to the AUTO key.
    static func keyReadout(_ k: KeySnapshot, on: Bool) -> String {
        guard on else { return "—" }
        switch k.status {
        case .off: return "—"
        case .noSource: return "Chưa có nguồn nhạc (cần một kênh app)"
        case .listening: return k.estimateLabel.map { "Đang nghe… (\($0.text)?)" } ?? "Đang nghe…"
        case .locked:
            guard let l = k.lockedLabel else { return "Đang nghe…" }
            return "Bài hát: \(l.text) • \(Int((k.confidence * 100).rounded()))%"
        }
    }

    static func keyReadoutColor(_ k: KeySnapshot) -> Color {
        switch k.status {
        case .locked: return Console.tune
        case .noSource: return Console.warn
        case .listening: return Console.text2
        case .off: return Console.label
        }
    }

    /// Caption left of the keys when the editor is wide, above them otherwise.
    @ViewBuilder private func row<C: View>(_ caption: String, wide: Bool, @ViewBuilder _ content: () -> C) -> some View {
        if wide {
            HStack(spacing: 8) {
                Silk(caption).frame(width: 78, alignment: .leading)
                content().fixedSize()
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Silk(caption)
                content().fixedSize()
            }
        }
    }

    static func offCents(_ hz: Float) -> Float {
        let m = 69 + 12 * log2f(hz / 440)
        return (m - m.rounded()) * 100
    }
}

/// −50…+50 cents needle.
private struct CentsNeedle: View {
    let cents: Float?

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            for c in stride(from: -50, through: 50, by: 10) {
                let x = w / 2 + CGFloat(c) / 50 * (w / 2 - 4)
                var p = Path(); p.move(to: CGPoint(x: x, y: h * (c == 0 ? 0.1 : 0.45))); p.addLine(to: CGPoint(x: x, y: h * 0.8))
                ctx.stroke(p, with: .color(.white.opacity(c == 0 ? 0.8 : 0.25)), lineWidth: c == 0 ? 2 : 1)
            }
            guard let cents else { return }
            let c = CGFloat(max(-50, min(50, cents)))
            let x = w / 2 + c / 50 * (w / 2 - 4)
            let color: Color = abs(c) < 10 ? Console.ok : (abs(c) < 25 ? Console.meterMid : Console.warn)
            ctx.fill(Path(roundedRect: CGRect(x: x - 3, y: 0, width: 6, height: h * 0.9), cornerRadius: 2), with: .color(color))
        }
    }
}

// MARK: - EQ (4-band PEQ, Yamaha-style)

private struct EQPage: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let i = model.selectedChannel
        let s = engine.mixer.channels[i]
        let c = $engine.mixer.channels[i]
        let notches = engine.channelNotches[i].map { (frequency: $0.frequency, depthDb: $0.depthDb, q: $0.q) }
        PEQEditor(title: "PEQ 4 BAND", color: Console.eq, eq: c.eq,
                  note: "Kéo điểm trên đồ thị (ngang = tần số theo bước 1/12 oct, dọc = gain). Nét mờ: tổng gồm HPF + notch chống hú.",
                  extra: { f in Response.highPassDb(s.highPass, at: f) + Response.notchesDb(notches, at: f) },
                  marker: s.highPass.enabled ? (String(format: "HPF %.0f Hz", s.highPass.frequency), Double(s.highPass.frequency), Console.hpf) : nil)
    }
}

private struct MainEQPage: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        PEQEditor(title: "MAIN · PEQ 4 BAND", color: Console.eq, eq: $engine.mainEQ,
                  note: "EQ hệ thống trên tổng MAIN (mọi kênh + FX), trước limiter. Không lưu theo preset.",
                  extra: nil, marker: nil)
    }
}

/// Graph with draggable band points and the band table (type, frequency, gain, Q per band), as on a
/// Yamaha console's PEQ screen. Used for the channel strips and the MAIN bus. Wide editor: the table
/// sits right of the graph and nothing scrolls; otherwise the bands are columns under the graph.
struct PEQEditor: View {
    let title: String
    let color: Color
    @Binding var eq: PEQ
    let note: String
    /// Added to the EQ for the faint "total" curve (e.g. HPF + notches). nil = no total curve.
    let extra: ((Double) -> Double)?
    let marker: (String, Double, Color)?

    /// Editor width from which the band table fits beside the graph.
    static let wideWidth: CGFloat = 1000
    private static let tableWidth: CGFloat = 500

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= Self.wideWidth
            if wide && geo.size.height >= 200 {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        header
                        graph.frame(minHeight: 90, maxHeight: .infinity)
                    }
                    bandTable.frame(width: Self.tableWidth)
                }
                .padding(12)
            } else {
                VScroll {
                    VStack(alignment: .leading, spacing: 8) {
                        header
                        if wide {
                            HStack(alignment: .top, spacing: 12) {
                                graph.frame(height: 190)
                                bandTable.frame(width: Self.tableWidth, height: 190)
                            }
                        } else {
                            graph.frame(height: 150)
                            HStack(alignment: .top, spacing: 8) {
                                ForEach(0..<4, id: \.self) { bandColumn($0) }
                            }
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    private var header: some View {
        TitleRow(title: title, color: color, enabled: $eq.enabled, note: note) {
            ConsoleKey("Flat") {
                for k in PEQ.bandKeys { eq[keyPath: k].gainDb = 0 }
            }
        }
    }

    private var graph: some View {
        PEQGraph(eq: $eq, color: color, extra: extra, marker: marker)
    }

    private func band(_ i: Int) -> Binding<PEQ.Band> {
        let key = PEQ.bandKeys[i]
        return Binding(get: { eq[keyPath: key] }, set: { eq[keyPath: key] = $0 })
    }

    @ViewBuilder private func typeKeys(_ i: Int) -> some View {
        SegmentedKeys(items: PEQ.types(forBand: i).map { ($0.label, $0) }, selection: band(i).type, color: color, small: true)
            .fixedSize()
    }

    private func knobs(_ i: Int, inline: Bool, size: CGFloat) -> (freq: Knob, gain: some View, q: some View) {
        let band = band(i)
        let b = band.wrappedValue
        let freq = Knob(label: "FREQ", value: band.frequency, range: PEQ.frequencyRange,
                        defaultValue: PEQ().bands[i].frequency, unit: "Hz", log: true, color: color, size: size,
                        format: { Fmt.peqHz($0) }, snap: { PEQ.snapFrequency($0) }, inline: inline)
        let gain = Knob(label: "GAIN", value: band.gainDb, range: PEQ.gainRange, defaultValue: 0, unit: "dB", step: 0.1,
                        color: color, size: size, format: { String(format: "%+.1f", $0) }, inline: inline)
            .opacity(b.usesGain ? 1 : 0.3).allowsHitTesting(b.usesGain)
        let q = Knob(label: "Q", value: band.q, range: PEQ.qRange, defaultValue: 0.7, unit: "", log: true, color: color, size: size,
                     format: { String(format: $0 < 1 ? "%.2f" : "%.1f", $0) }, snap: { ($0 * 100).rounded() / 100 }, inline: inline)
            .opacity(b.usesQ ? 1 : 0.3).allowsHitTesting(b.usesQ)
        return (freq, gain, q)
    }

    // Column widths of the band table.
    private static let nameColumn: CGFloat = 72
    private static let typeColumn: CGFloat = 150
    private static let freqColumn: CGFloat = 98
    private static let gainColumn: CGFloat = 86

    /// Rows LOW / LOW-MID / HIGH-MID / HIGH; columns type keys, FREQ, GAIN, Q (small knobs with values).
    private var bandTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Silk("BAND").frame(width: Self.nameColumn, alignment: .leading)
                Silk("KIỂU").frame(width: Self.typeColumn, alignment: .leading)
                Silk("FREQ").frame(width: Self.freqColumn, alignment: .leading)
                Silk("GAIN").frame(width: Self.gainColumn, alignment: .leading)
                Silk("Q").frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 18)
            ForEach(0..<4, id: \.self) { i in
                let k = knobs(i, inline: true, size: 24)
                Rectangle().fill(Console.edge).frame(height: 1)
                HStack(spacing: 0) {
                    Text(PEQ.bandNames[i]).font(Console.monoFont(11)).foregroundStyle(Console.value)
                        .frame(width: Self.nameColumn, alignment: .leading)
                    typeKeys(i).frame(width: Self.typeColumn, alignment: .leading)
                    k.freq.frame(width: Self.freqColumn, alignment: .leading)
                    k.gain.frame(width: Self.gainColumn, alignment: .leading)
                    k.q.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 32, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 3).fill(Console.stripSelected))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Console.edge, lineWidth: 1))
    }

    /// One band as a card (narrow editor): type keys over the three knobs.
    private func bandColumn(_ i: Int) -> some View {
        let k = knobs(i, inline: false, size: 30)
        return VStack(spacing: 5) {
            Silk(PEQ.bandNames[i])
            typeKeys(i)
            HStack(spacing: 2) {
                k.freq
                k.gain
                k.q
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 3).fill(Console.stripSelected))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Console.edge, lineWidth: 1))
    }
}

private struct PEQGraph: View {
    @Binding var eq: PEQ
    let color: Color
    let extra: ((Double) -> Double)?
    let marker: (String, Double, Color)?
    private let range = 18.0
    private static let labels = ["L", "LM", "HM", "H"]

    var body: some View {
        let e = eq
        GeometryReader { geo in
            let size = geo.size
            Canvas { ctx, size in
                FreqGrid.draw(ctx, size, dbRange: range, labelEvery: 6)
                func y(_ db: Double) -> CGFloat { size.height / 2 - CGFloat(max(-range, min(range, db)) / range) * size.height / 2 }
                var total = Path(), eqPath = Path(), fill = Path()
                fill.move(to: CGPoint(x: 0, y: y(0)))
                for i in 0...300 {
                    let x = size.width * CGFloat(i) / 300
                    let f = FreqGrid.f(x, size.width)
                    let d = Response.peqDb(e, at: f)
                    let pe = CGPoint(x: x, y: y(d))
                    if i == 0 { eqPath.move(to: pe) } else { eqPath.addLine(to: pe) }
                    fill.addLine(to: pe)
                    if let extra {
                        let pt = CGPoint(x: x, y: y(d + extra(f)))
                        if i == 0 { total.move(to: pt) } else { total.addLine(to: pt) }
                    }
                }
                fill.addLine(to: CGPoint(x: size.width, y: y(0)))
                fill.closeSubpath()
                if extra != nil { ctx.stroke(total, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
                ctx.fill(fill, with: .color(color.opacity(e.enabled ? 0.18 : 0.05)))
                ctx.stroke(eqPath, with: .color(color.opacity(e.enabled ? 1 : 0.35)), lineWidth: 2)
                for (i, b) in e.bands.enumerated() {
                    let c = CGPoint(x: FreqGrid.x(Double(b.frequency), size.width), y: y(b.usesGain ? Double(b.gainDb) : 0))
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)), with: .color(color.opacity(e.enabled ? 1 : 0.5)))
                    ctx.draw(Text(Self.labels[i]).font(.system(size: 9, weight: .heavy)).foregroundStyle(Console.keyText), at: c)
                }
                if let (label, f, mc) = marker {
                    ctx.draw(Text(label).font(Console.monoFont(9)).foregroundStyle(mc),
                             at: CGPoint(x: FreqGrid.x(f, size.width) + 4, y: 4), anchor: .topLeading)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in drag(g, size: size) }
                    .onEnded { _ in DragMemory.start["peq.band"] = nil }
            )
        }
        .well()
    }

    private func drag(_ g: DragGesture.Value, size: CGSize) {
        let band: Int
        if let b = DragMemory.start["peq.band"] {
            band = Int(b)
        } else {
            let bs = eq.bands
            func y(_ db: Double) -> CGFloat { size.height / 2 - CGFloat(db / range) * size.height / 2 }
            band = bs.indices.min { a, b in
                hypot(FreqGrid.x(Double(bs[a].frequency), size.width) - g.startLocation.x, y(Double(bs[a].gainDb)) - g.startLocation.y)
                    < hypot(FreqGrid.x(Double(bs[b].frequency), size.width) - g.startLocation.x, y(Double(bs[b].gainDb)) - g.startLocation.y)
            } ?? 1
            DragMemory.start["peq.band"] = Float(band)
        }
        let key = PEQ.bandKeys[band]
        let f = Float(FreqGrid.f(min(size.width, max(0, g.location.x)), size.width))
        eq[keyPath: key].frequency = PEQ.snapFrequency(f)
        if eq[keyPath: key].usesGain {
            let gain = Float(((size.height / 2 - g.location.y) / (size.height / 2)) * CGFloat(range))
            eq[keyPath: key].gainDb = min(18, max(-18, (gain * 10).rounded() / 10))
        }
    }
}

// MARK: - Compressor

private struct CompPage: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let i = model.selectedChannel
        let comp = engine.mixer.channels[i].compressor
        let c = $engine.mixer.channels[i]
        HStack(alignment: .top, spacing: 12) {
            Polled(active: engine.isRunning) {
                TransferCurve(comp: comp, levelDb: engine.live.channels[i].input.peakDb)
            }
            .frame(width: 180, height: 180)
            .opacity(comp.enabled ? 1 : 0.55)
            VStack(alignment: .leading, spacing: 8) {
                TitleRow(title: "COMPRESSOR", color: Console.comp, enabled: c.compressor.enabled,
                         note: "MuzicBox compressor — không thêm độ trễ. Đứng sau EQ, trước fader.")
                Card(dim: !comp.enabled) {
                    HStack(alignment: .top, spacing: 0) {
                        Group {
                            Knob(label: "NGƯỠNG", value: c.compressor.thresholdDb, range: -40...0, defaultValue: -24,
                                 unit: "dB", step: 0.5, color: Console.comp, size: 44)
                            Knob(label: "RATIO", value: c.compressor.ratio, range: 1...20, defaultValue: 3,
                                 unit: ":1", log: true, step: 0.1, color: Console.comp, size: 44)
                            Knob(label: "KNEE", value: c.compressor.kneeDb, range: 0...18, defaultValue: 6,
                                 unit: "dB", step: 0.5, color: Console.comp, size: 44, format: { String(format: "%.1f dB", $0) })
                            Knob(label: "ATTACK", value: c.compressor.attackMs, range: 1...100, defaultValue: 10,
                                 unit: "ms", log: true, step: 0.5, color: Console.comp, size: 44)
                            Knob(label: "RELEASE", value: c.compressor.releaseMs, range: 20...1000, defaultValue: 150,
                                 unit: "ms", log: true, step: 5, color: Console.comp, size: 44)
                            Knob(label: "MAKEUP", value: c.compressor.makeupGainDb, range: 0...20, defaultValue: 3,
                                 unit: "dB", step: 0.5, color: Console.comp, size: 44)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Live { GRRow(gr: engine.stripDynamics[i].compressorReductionDb) }
                Hint("Chấm trắng trên đồ thị = mức vào hiện tại của kênh (sau gain, ước lượng).")
            }
        }
        .padding(12)
    }
}

// MARK: - Preamp compressor

private struct PreampPage: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.editorWidth) private var width

    var body: some View {
        @Bindable var engine = engine
        let i = model.selectedChannel
        let p = engine.mixer.channels[i].preampComp
        let c = $engine.mixer.channels[i]
        let curve = Response.preampCurve(amountPercent: p.amountPercent)
        HStack(alignment: .top, spacing: 12) {
            Polled(active: engine.isRunning) {
                TransferCurve(curve: { Response.preampOutDb(p, inputDb: $0) }, thresholdDb: curve.thresholdDb,
                              levelDb: engine.live.channels[i].input.peakDb, color: Console.preamp)
            }
            .frame(width: 180, height: 180)
            .opacity(p.enabled ? 1 : 0.55)
            Card(title: "PREAMP COMPRESSOR", color: Console.preamp, enabled: c.preampComp.enabled, dim: !p.enabled) {
                HStack(alignment: .center, spacing: 14) {
                    SegmentedKeys(items: [("OPTO", false), ("FAST", true)], selection: c.preampComp.fast, color: Console.preamp)
                        .fixedSize()
                    Knob(label: "COMP", value: c.preampComp.amountPercent, range: 0...100, defaultValue: 40,
                         unit: "%", step: 1, color: Console.preamp, size: 44)
                    Knob(label: "OUTPUT", value: c.preampComp.outputDb, range: -12...12, defaultValue: 0,
                         unit: "dB", step: 0.5, color: Console.preamp, size: 44, format: { String(format: "%+.1f dB", $0) })
                    Spacer(minLength: 0)
                }
                Hint(p.fast ? "attack 1 ms, nhả 60 ms — bắt tiếng bật hơi, la to" : "attack 10 ms, nhả chậm dần khi nén sâu — êm, tự nhiên")
                Live { GRRow(gr: engine.stripDynamics[i].preampReductionDb, color: Console.preamp) }
            }
            .frame(width: width >= 1000 ? 400 : 330)
            Card {
                Silk("Mẹo")
                Text(String(format: "Ngưỡng %.0f dB • Ratio %.1f:1 • Knee %.0f dB • Bù tự động %+.1f dB",
                            curve.thresholdDb, curve.ratio, curve.kneeDb, curve.makeupDb))
                    .font(Console.monoFont(10)).foregroundStyle(Console.value).fixedSize(horizontal: false, vertical: true)
                Hint("Nén một núm ngay sau preamp: giữ giọng đều trước chống hú, tune, EQ")
                Hint("Vặn COMP lên tới khi GR nhảy khoảng 3–6 dB lúc hát bình thường.")
                Hint("Dùng cùng COMP chính: preamp nén nhẹ cho đều, COMP chính tạo tiếng.")
                Hint("Tăng COMP làm tiếng nền to lên — nếu bị hú, giảm COMP hoặc bật GATE.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
    }
}

/// Input → output level curve (−60…0 dB in, −60…+12 out).
private struct TransferCurve: View {
    let curve: (Float) -> Float
    let thresholdDb: Float
    let levelDb: Float
    var color: Color = Console.comp

    init(comp: ChainSettings.Compressor, levelDb: Float) {
        curve = { Response.compressorOutDb(comp, inputDb: $0) }
        thresholdDb = comp.thresholdDb
        self.levelDb = levelDb
    }

    init(curve: @escaping (Float) -> Float, thresholdDb: Float, levelDb: Float, color: Color) {
        self.curve = curve
        self.thresholdDb = thresholdDb
        self.levelDb = levelDb
        self.color = color
    }

    var body: some View {
        Canvas { ctx, size in
            let lo: Float = -60, hi: Float = 0
            func x(_ db: Float) -> CGFloat { CGFloat((db - lo) / (hi - lo)) * size.width }
            func y(_ db: Float) -> CGFloat { size.height - CGFloat((min(12, max(lo, db)) - lo) / (12 - lo)) * size.height }
                        for db in stride(from: lo, through: hi, by: 10) {
                var p = Path(); p.move(to: CGPoint(x: x(db), y: 0)); p.addLine(to: CGPoint(x: x(db), y: size.height))
                ctx.stroke(p, with: .color(.white.opacity(0.07)))
                var q = Path(); q.move(to: CGPoint(x: 0, y: y(db))); q.addLine(to: CGPoint(x: size.width, y: y(db)))
                ctx.stroke(q, with: .color(.white.opacity(0.07)))
            }
            var unity = Path(); unity.move(to: CGPoint(x: x(lo), y: y(lo))); unity.addLine(to: CGPoint(x: x(hi), y: y(hi)))
            ctx.stroke(unity, with: .color(.white.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            var path = Path()
            for i in 0...120 {
                let inDb = lo + (hi - lo) * Float(i) / 120
                let pt = CGPoint(x: x(inDb), y: y(curve(inDb)))
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            ctx.stroke(path, with: .color(color), lineWidth: 2)
            let tx = x(thresholdDb)
            var t = Path(); t.move(to: CGPoint(x: tx, y: 0)); t.addLine(to: CGPoint(x: tx, y: size.height))
            ctx.stroke(t, with: .color(color.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            if levelDb > lo {
                let l = min(hi, levelDb)
                let c = CGPoint(x: x(l), y: y(curve(l)))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10)), with: .color(.white))
            }
            ctx.draw(Text("VÀO").font(Console.labelFont(9)).foregroundStyle(Console.label), at: CGPoint(x: size.width - 4, y: size.height - 4), anchor: .bottomTrailing)
            ctx.draw(Text("RA").font(Console.labelFont(9)).foregroundStyle(Console.label), at: CGPoint(x: 4, y: 4), anchor: .topLeading)
        }
        .well()
    }
}

// MARK: - Bus sends overview

/// One send level (+ PRE) per channel, for the REVERB / ECHO / MON / SUB pages.
private struct SendGrid: View {
    enum Bus { case mon, sub, reverb, echo }
    let bus: Bus
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    private var color: Color {
        switch bus {
        case .mon: return Console.mon
        case .sub: return Console.sub
        case .reverb: return Console.reverb
        case .echo: return Console.delay
        }
    }

    private var paths: (WritableKeyPath<ChannelSettings.Sends, Float>, WritableKeyPath<ChannelSettings.Sends, Bool>) {
        switch bus {
        case .mon: return (\.monDb, \.monPre)
        case .sub: return (\.subDb, \.subPre)
        case .reverb: return (\.revDb, \.revPre)
        case .echo: return (\.echoDb, \.echoPre)
        }
    }

    var body: some View {
        @Bindable var engine = engine
        let color = self.color
        let (levelPath, prePath) = paths
        let used = ChannelRouting.used(engine.channelRouting)
        Card {
            Silk(title)
            if used.isEmpty { Hint("Chưa có kênh nào. Bấm “Thêm nguồn” ở dãy kênh.") }
            HStack(alignment: .top, spacing: 4) {
                ForEach(used, id: \.self) { i in
                    let s = $engine.mixer.channels[i].sends
                    let level = s[dynamicMember: levelPath]
                    let pre = s[dynamicMember: prePath]
                    let source = engine.channelRouting[i].source
                    VStack(spacing: 3) {
                        Text(engine.mixer.channels[i].name).font(Console.labelFont(11, weight: .bold)).tracking(0.5).textCase(.uppercase)
                            .foregroundStyle(Console.value).lineLimit(1)
                        MiniKnob(id: "grid\(bus)\(i)", value: level, range: -90...10, taper: .channel, defaultValue: -90,
                                 color: level.wrappedValue > -90 ? color : Console.off, size: 32)
                        Text(Fmt.shortDb(level.wrappedValue)).font(Console.monoFont(10)).foregroundStyle(Console.value)
                        TinyToggle(title: "PRE", lit: pre.wrappedValue, color: color, width: 30) { pre.wrappedValue.toggle() }
                    }
                    .padding(.vertical, 5).padding(.horizontal, 2)
                    .frame(minWidth: 48, maxWidth: 120)
                    .background(RoundedRectangle(cornerRadius: 2).fill(model.selectedChannel == i ? Console.s3 : Color.clear))
                    .overlay(alignment: .bottom) { Rectangle().fill(StripStyle.color(source)).frame(height: 2) }
                    .help("CH \(i + 1) · \(engine.mixer.channels[i].name)")
                }
            }
        }
    }

    private var title: String {
        switch bus {
        case .mon: return "MON SEND CỦA TỪNG KÊNH (PRE = trước fader, mặc định)"
        case .sub: return "SUB SEND CỦA TỪNG KÊNH (chỉ dùng khi nguồn sub = AUX)"
        case .reverb: return "REVERB SEND CỦA TỪNG KÊNH (PRE = trước fader)"
        case .echo: return "ECHO SEND CỦA TỪNG KÊNH (PRE = trước fader)"
        }
    }
}

/// Return level + MUTE of the reverb or echo bus (into MAIN).
private struct ReturnRow: View {
    let id: String
    @Binding var db: Float
    @Binding var muted: Bool
    let color: Color
    let silentReason: String?

    var body: some View {
        HStack(spacing: 8) {
            Silk("RETURN → MAIN")
            MiniKnob(id: id, value: $db, range: -90...10, taper: .channel, defaultValue: 0, color: color, size: 28)
            Text(Fmt.db(db) + " dB").font(Console.monoFont(11)).foregroundStyle(Console.value).fixedSize()
            Spacer(minLength: 0)
            LitButton(title: "MUTE", lit: muted, color: Console.mute, width: 60, height: 24) { muted.toggle() }
        }
        if let silentReason, !muted {
            Hint(silentReason, color: Console.warn)
        }
    }
}

// MARK: - Reverb bus

private struct ReverbPage: View {
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.editorWidth) private var width

    var body: some View {
        VStack(spacing: 12) {
            if width >= 1160 {
                HStack(alignment: .top, spacing: 12) {
                    main.frame(width: 300)
                    shape
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                main
                shape
            }
            SendGrid(bus: .reverb)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
    }

    private static func percent(_ v: Float) -> String { String(format: "%.0f %%", v * 100) }

    private var main: some View {
        @Bindable var engine = engine
        let r = engine.mixer.reverb
        let base = ReverbSettings(preset: r.preset ?? .smallRoom)
        return Card(title: "REVERB", color: Console.reverb, enabled: $engine.mixer.reverb.enabled) {
            ConsoleMenu {
                ForEach(ReverbPreset.allCases) { p in
                    Button((r.preset == p ? "✓ " : "") + p.label) { engine.mixer.reverb.load(p) }
                }
            } label: {
                ConsoleMenuLabel(text: r.preset?.label ?? "Tùy chỉnh", large: true)
            }
            .opacity(r.enabled ? 1 : 0.55)
            HStack(alignment: .top, spacing: 8) {
                Knob(label: "PRE-DELAY", value: $engine.mixer.reverb.preDelayMs, range: 0...200, defaultValue: base.preDelayMs,
                     unit: "ms", step: 1, color: Console.reverb, size: 44)
                Knob(label: "DECAY", value: $engine.mixer.reverb.decaySeconds, range: 0.2...10, defaultValue: base.decaySeconds,
                     unit: "s", log: true, step: 0.05, color: Console.reverb, size: 44)
                Knob(label: "SIZE", value: $engine.mixer.reverb.size, range: 0...1, defaultValue: base.size,
                     step: 0.01, color: Console.reverb, size: 44, format: Self.percent)
            }
            .opacity(r.enabled ? 1 : 0.55)
            Hint("Nói: phòng nhỏ, send thấp. Hát: hội trường / plate. Send cao dễ hú hơn.")
            Spacer(minLength: 0)
            ReturnRow(id: "revreturn", db: $engine.mixer.reverb.returnDb, muted: $engine.mixer.reverb.returnMuted,
                      color: Console.reverb, silentReason: r.enabled ? nil : "Reverb đang tắt → return im lặng")
        }
    }

    private var shape: some View {
        @Bindable var engine = engine
        let r = engine.mixer.reverb
        let base = ReverbSettings(preset: r.preset ?? .smallRoom)
        return Card(title: "MÀU VANG", color: Console.reverb, dim: !r.enabled) {
            HStack(alignment: .top, spacing: 8) {
                Knob(label: "DAMPING", value: $engine.mixer.reverb.damping, range: 0...1, defaultValue: base.damping,
                     step: 0.01, color: Console.reverb, size: 40, format: Self.percent)
                Knob(label: "LOW CUT", value: $engine.mixer.reverb.lowCutHz, range: 20...1000, defaultValue: base.lowCutHz,
                     unit: "Hz", log: true, step: 1, color: Console.reverb, size: 40)
                Knob(label: "HIGH CUT", value: $engine.mixer.reverb.highCutHz, range: 1000...20000, defaultValue: base.highCutHz,
                     unit: "Hz", log: true, step: 50, color: Console.reverb, size: 40)
                Knob(label: "WIDTH", value: $engine.mixer.reverb.width, range: 0...1, defaultValue: base.width,
                     step: 0.01, color: Console.reverb, size: 40, format: Self.percent)
                Knob(label: "EARLY", value: $engine.mixer.reverb.earlyLevel, range: 0...1, defaultValue: base.earlyLevel,
                     step: 0.01, color: Console.reverb, size: 40, format: Self.percent)
                Knob(label: "MOD", value: $engine.mixer.reverb.modDepth, range: 0...1, defaultValue: base.modDepth,
                     step: 0.01, color: Console.reverb, size: 40, format: Self.percent)
            }
            Hint("Damping cao = vang tối hơn • Early = phản xạ sớm của phòng • Mod = làm mượt đuôi vang")
        }
    }
}

// MARK: - Echo bus

private struct EchoPage: View {
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.editorWidth) private var width

    var body: some View {
        Group {
            if width >= 1160 {
                HStack(alignment: .top, spacing: 12) {
                    delay.frame(width: 420)
                    SendGrid(bus: .echo)
                }
            } else {
                VStack(spacing: 12) {
                    delay
                    SendGrid(bus: .echo)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
    }

    private var delay: some View {
        @Bindable var engine = engine
        let dl = engine.mixer.echo
        return Card(title: "ECHO", color: Console.delay, enabled: $engine.mixer.echo.enabled, dim: !dl.enabled) {
            HStack(alignment: .top, spacing: 8) {
                Knob(label: "THỜI GIAN", value: $engine.mixer.echo.timeMs, range: 20...1000, defaultValue: 180,
                     unit: "ms", log: true, step: 1, color: Console.delay, size: 44)
                Knob(label: "FEEDBACK", value: $engine.mixer.echo.feedbackPercent, range: 0...90, defaultValue: 20,
                     unit: "%", step: 1, color: Console.delay, size: 44)
                Knob(label: "LOW-PASS", value: $engine.mixer.echo.lowPassCutoff, range: 1000...15000, defaultValue: 6000,
                     unit: "Hz", log: true, step: 50, color: Console.delay, size: 44)
                Canvas { ctx, size in
                    // Echo taps: one bar per repeat, height = feedbackⁿ, x = time.
                    let span = max(1.0, Double(dl.timeMs) * 8)
                    func x(_ ms: Double) -> CGFloat { CGFloat(ms / span) * (size.width - 3) }
                    ctx.fill(Path(CGRect(x: x(0), y: 0, width: 3, height: size.height)), with: .color(Console.value.opacity(0.8)))
                    var level = 0.6
                    var t = Double(dl.timeMs), n = 0
                    while t < span, n < 30, level > 0.005 {
                        let h = CGFloat(min(1, level)) * size.height
                        ctx.fill(Path(CGRect(x: x(t), y: size.height - h, width: 3, height: h)), with: .color(Console.delay.opacity(dl.enabled ? 1 : 0.3)))
                        level *= Double(dl.feedbackPercent) / 100
                        t += Double(dl.timeMs); n += 1
                    }
                    ctx.draw(Text(String(format: "%.0f ms", span)).font(Console.monoFont(9)).foregroundStyle(Console.label),
                             at: CGPoint(x: size.width - 3, y: 2), anchor: .topTrailing)
                }
                .frame(minWidth: 50, maxWidth: .infinity)
                .frame(height: 70)
                .well()
            }
            HStack(spacing: 6) {
                Silk("MS")
                SegmentedKeys(items: [80, 120, 180, 250, 375, 500].map { ("\($0)", $0) },
                              selection: Binding(get: { Int(dl.timeMs) }, set: { engine.mixer.echo.timeMs = Float($0) }),
                              color: Console.delay, small: true)
                    .fixedSize()
            }
            Hint("Slapback 80–120 ms • echo 250–500 ms")
            HStack(spacing: 8) {
                TinyToggle(title: "VÀO REVERB", lit: dl.toReverb, color: Console.reverb, width: 86) { engine.mixer.echo.toReverb.toggle() }
                    .help("Echo vào reverb: tiếng vọng cũng được thêm vang")
                MiniKnob(id: "echotorev", value: $engine.mixer.echo.toReverbDb, range: -90...10, taper: .channel, defaultValue: 0,
                         color: dl.toReverb ? Console.reverb : Console.off, size: 26)
                Text(Fmt.db(dl.toReverbDb) + " dB").font(Console.monoFont(11)).foregroundStyle(Console.value).fixedSize()
                Spacer(minLength: 0)
            }
            .opacity(dl.toReverb ? 1 : 0.6)
            Spacer(minLength: 0)
            ReturnRow(id: "echoreturn", db: $engine.mixer.echo.returnDb, muted: $engine.mixer.echo.returnMuted,
                      color: Console.delay, silentReason: dl.enabled ? nil : "Echo đang tắt → return im lặng")
        }
    }
}

// MARK: - Monitor

private struct MonitorPage: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(\.editorWidth) private var width

    var body: some View {
        @Bindable var engine = engine
        let soloed = engine.channelRouting.indices.filter { engine.channelRouting[$0].solo }
        HStack(alignment: .top, spacing: 12) {
            Card(title: "MONITOR (MON BUS)") {
                VStack(alignment: .leading, spacing: 4) {
                    Silk("Thiết bị monitor")
                    OutputDeviceMenu(selected: devices.selectedMonitorOutputUID, name: devices.selectedMonitorOutput?.name, large: true) {
                        model.setMonitorDevice($0)
                    }
                    .help("Thiết bị monitor (tai nghe / loa kiểm âm) — khác loa chính và sub. Đổi khi đang chạy sẽ khởi động lại (~1 s).")
                    Hint(engine.monitorStatus ?? (engine.monitorActive ? "Đang phát" : (devices.selectedMonitorOutputUID == nil ? "Chưa chọn thiết bị" : "Bấm START")),
                         color: engine.monitorStatus == nil ? Console.label : Console.warn)
                }
                HStack(spacing: 8) {
                    Silk("MỨC")
                    MiniKnob(id: "monlevel", value: $engine.monitorLevelDb, range: -90...10, taper: .channel, defaultValue: 0,
                             color: Console.mon, size: 28)
                    Text(Fmt.db(engine.monitorLevelDb) + " dB").font(Console.monoFont(11)).foregroundStyle(Console.value).fixedSize()
                    Spacer(minLength: 0)
                    LitButton(title: "MUTE", lit: engine.monitorMuted, color: Console.mute, width: 60, height: 24) { engine.monitorMuted.toggle() }
                    LitButton(title: "BỎ SOLO", lit: !soloed.isEmpty, color: Console.solo, width: 74, height: 24) {
                        for i in soloed { engine.channelRouting[i].solo = false }
                    }
                    .disabled(soloed.isEmpty)
                }
                Hint(soloed.isEmpty ? "Không kênh nào solo — MON = các MON send"
                                    : "MON đang nghe: " + soloed.map { "CH \($0 + 1)" }.joined(separator: ", "),
                     color: soloed.isEmpty ? Console.label : Console.solo)
                Hint("Tai nghe / loa kiểm âm trên thiết bị riêng. Không lưu theo preset; MUTE ALL tắt cả monitor.")
            }
            .frame(width: width >= 1000 ? 340 : 320)
            SendGrid(bus: .mon)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
    }
}

// MARK: - Sub out

private struct SubPage: View {
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(\.editorWidth) private var width

    var body: some View {
        @Bindable var engine = engine
        let s = engine.sub
        let wide = width >= 1100
        VStack(alignment: .leading, spacing: 10) {
            TitleRow(title: "SUB OUT", color: Console.sub, enabled: $engine.sub.enabled,
                     note: "Ra: \(devices.selectedSubOutput?.name ?? "chưa chọn thiết bị") — mono. "
                         + (s.source == .crossover ? "Crossover: phần trầm của MAIN sau MASTER." : "AUX: tổng SUB send của các kênh.")) {
                SegmentedKeys(items: SubOutSettings.SubSource.allCases.map { ($0.label, $0) }, selection: $engine.sub.source, color: Console.sub)
                    .fixedSize()
            }
            Group {
                if wide {
                    HStack(alignment: .top, spacing: 12) {
                        graph(s).frame(width: 400).frame(minHeight: 150, maxHeight: .infinity)
                        VStack(alignment: .leading, spacing: 10) {
                            knobs
                            switches(s)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    knobs
                    switches(s)
                    graph(s).frame(height: 140)
                }
                if s.source == .aux { SendGrid(bus: .sub).fixedSize(horizontal: false, vertical: true) }
                Hint("Căn pha: đứng ở vị trí khán giả, bật/tắt Ø và chỉnh DELAY tới khi vùng tần số cắt nghe dày nhất. MUTE/PANIC tắt cả sub.")
            }
            .opacity(s.enabled ? 1 : 0.6)
        }
        .padding(12)
    }

    private func graph(_ s: SubOutSettings) -> some View {
        Canvas { ctx, size in
            FreqGrid.draw(ctx, size, dbRange: 24, labelEvery: 12)
            func curve(_ f: (Double) -> Double, _ color: Color, dashed: Bool) {
                var p = Path()
                for i in 0...240 {
                    let x = size.width * CGFloat(i) / 240
                    let db = f(FreqGrid.f(x, size.width))
                    let y = size.height / 2 - CGFloat(max(-26, min(26, db)) / 24) * size.height / 2
                    if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: dashed ? [5, 4] : []))
            }
            if s.source == .crossover { curve({ Response.subMainDb(s, at: $0) }, Console.main.opacity(0.8), dashed: true) }
            curve({ Response.subDb(s, at: $0) }, Console.sub, dashed: false)
            let xx = FreqGrid.x(Double(s.crossoverHz), size.width)
            var v = Path(); v.move(to: CGPoint(x: xx, y: 0)); v.addLine(to: CGPoint(x: xx, y: size.height))
            ctx.stroke(v, with: .color(Console.sub.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            ctx.draw(Text("SUB").font(Console.labelFont(10, weight: .bold)).foregroundStyle(Console.sub), at: CGPoint(x: 30, y: 8), anchor: .topLeading)
            if s.source == .crossover {
                ctx.draw(Text("LOA CHÍNH").font(Console.labelFont(10, weight: .bold)).foregroundStyle(Console.main),
                         at: CGPoint(x: size.width - 6, y: 8), anchor: .topTrailing)
            }
        }
        .well()
    }

    /// Crossover / subsonic / delay, then the two EQ bands, in one card.
    private var knobs: some View {
        @Bindable var engine = engine
        return Card {
            HStack(alignment: .top, spacing: 0) {
                Group {
                    Knob(label: "TẦN SỐ (X-OVER)", value: $engine.sub.crossoverHz, range: 40...200, defaultValue: 90,
                         unit: "Hz", log: true, step: 1, color: Console.sub, size: 44)
                    Knob(label: "HPF (SUBSONIC)", value: $engine.sub.subsonicHz, range: 15...60, defaultValue: 30,
                         unit: "Hz", step: 1, color: engine.sub.subsonicOn ? Console.sub : Console.off, size: 44)
                    Knob(label: "DELAY", value: $engine.sub.delayMs, range: 0...20, defaultValue: 0,
                         unit: "ms", step: 0.1, color: Console.sub, size: 44, format: { String(format: "%.1f ms", $0) })
                }
                .frame(maxWidth: .infinity)
                divider
                Group {
                    Knob(label: "F1", value: $engine.sub.eq1.frequency, range: 20...200, defaultValue: 50, unit: "Hz", log: true, step: 1, color: Console.sub, size: 44)
                    Knob(label: "G1", value: $engine.sub.eq1.gainDb, range: -12...12, defaultValue: 0, unit: "dB", step: 0.5, color: Console.sub, size: 44)
                    Knob(label: "Q1", value: $engine.sub.eq1.q, range: 0.5...8, defaultValue: 1.4, unit: "", log: true, step: 0.1, color: Console.sub, size: 44,
                         format: { String(format: "%.1f", $0) })
                }
                .frame(maxWidth: .infinity)
                divider
                Group {
                    Knob(label: "F2", value: $engine.sub.eq2.frequency, range: 20...200, defaultValue: 80, unit: "Hz", log: true, step: 1, color: Console.sub, size: 44)
                    Knob(label: "G2", value: $engine.sub.eq2.gainDb, range: -12...12, defaultValue: 0, unit: "dB", step: 0.5, color: Console.sub, size: 44)
                    Knob(label: "Q2", value: $engine.sub.eq2.q, range: 0.5...8, defaultValue: 1.4, unit: "", log: true, step: 0.1, color: Console.sub, size: 44,
                         format: { String(format: "%.1f", $0) })
                }
                .frame(maxWidth: .infinity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var divider: some View {
        Rectangle().fill(Console.edge).frame(width: 1, height: 56).padding(.horizontal, 4).padding(.top, 8)
    }

    /// Phase, the main speakers' high-pass, the subsonic filter, then level and mute (as on the strip).
    private func switches(_ s: SubOutSettings) -> some View {
        @Bindable var engine = engine
        return HStack(spacing: 8) {
            Silk("PHA")
            SegmentedKeys(items: [("Ø 0°", false), ("Ø 180°", true)], selection: $engine.sub.invert, color: Console.sub, small: true)
                .fixedSize()
            LitButton(title: "HPF LOA CHÍNH", lit: s.mainHighPass, color: Console.sub, width: 110, height: 24) { engine.sub.mainHighPass.toggle() }
                .disabled(s.source == .aux).opacity(s.source == .aux ? 0.4 : 1)
            LitButton(title: "SUBSONIC", lit: s.subsonicOn, color: Console.sub, width: 84, height: 24) { engine.sub.subsonicOn.toggle() }
            Spacer(minLength: 0)
            Silk("MỨC")
            Text(Fmt.db(s.levelDb) + " dB").font(Console.monoFont(11)).foregroundStyle(Console.value).fixedSize()
            LitButton(title: "MUTE", lit: s.muted, color: Console.mute, width: 60, height: 24) { engine.sub.muted.toggle() }
                .help("Mute riêng sub (loa chính vẫn chạy)")
        }
    }
}

// MARK: - Main, presets

private struct MainPage: View {
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.editorWidth) private var width

    var body: some View {
        @Bindable var engine = engine
        HStack(alignment: .top, spacing: 12) {
            Card(title: "LIMITER", accessory: AnyView(
                Text("LUÔN BẬT").font(Console.labelFont(10, weight: .bold)).tracking(0.8).foregroundStyle(Console.comp)
                    .padding(.horizontal, 4).frame(height: 15)
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.comp.opacity(0.6), lineWidth: 1)))) {
                HStack(alignment: .top, spacing: 12) {
                    Knob(label: "ATTACK", value: $engine.mixer.limiter.attackMs, range: 1...30, defaultValue: 1,
                         unit: "ms", step: 0.5, color: Console.comp, size: 44)
                    Knob(label: "RELEASE", value: $engine.mixer.limiter.releaseMs, range: 1...60, defaultValue: 25,
                         unit: "ms", step: 1, color: Console.comp, size: 44)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Silk("RA")
                            Polled(active: engine.isRunning) {
                                Text(Fmt.db(engine.isRunning ? engine.live.output.peakDb : -90) + " dB")
                                    .font(Console.monoFont(10)).foregroundStyle(Console.value)
                            }
                        }
                        FastHBar(read: {
                            let m = engine.live.output
                            return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
                        }, colors: StripStyle.meterColors(), height: 8)
                    }
                    .padding(.top, 12)
                }
                Hint("Limiter luôn bật, chặn đỉnh ở 0 dBFS để bảo vệ loa (lưu theo preset)")
                Hint("Attack cũng là độ trễ look-ahead của limiter.")
            }
            .frame(width: width >= 1000 ? 420 : 340)

            // The signal flow itself is shown by the signal-chain bar above the page.
            Card {
                SessionInfoView()
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Silk("MASTER")
                    Text(String(format: "%.1f dB", engine.masterVolumeDb)).font(Console.monoFont(13)).foregroundStyle(Console.value).fixedSize()
                    Spacer(minLength: 0)
                    LitButton(title: "MAIN OUT", lit: engine.mainOutMuted, color: Console.mute, width: 90, height: 24) { engine.mainOutMuted.toggle() }
                        .help("Mute riêng loa chính (sub, monitor vẫn chạy)")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
    }
}

private struct PresetPage: View {
    @Environment(AppModel.self) private var model
    @Environment(PresetStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Hint("Preset lưu xử lý + tên của 8 kênh, notch cố định, FX bus, limiter. Không lưu nguồn, fader, mute, solo, master, monitor, sub (an toàn cho loa).")
            PresetBar()
            Silk("CÓ SẴN")
            presetGrid(PresetStore.builtIns)
            if !store.userPresets.isEmpty {
                Silk("CỦA TÔI")
                presetGrid(store.userPresets)
            }
        }
        .padding(12)
    }

    /// One key per scene; the current one is lit in the LCD accent.
    private func presetGrid(_ presets: [Preset]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(presets) { p in
                LitButton(title: p.name, lit: model.currentPresetName == p.name, color: Console.lcd, height: 28) { model.loadPreset(p.name) }
            }
        }
    }
}
