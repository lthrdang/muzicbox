import AppKit
import LiveMicCore
import SwiftUI

/// The console's centre screen: page tabs + the selected page.
struct ScreenView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(MixerPage.allCases) { p in
                    Button { model.page = p } label: {
                        Text(p.title)
                            .font(.system(size: 10, weight: .bold))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(model.page == p ? Color.black : p.color.opacity(0.9))
                            .frame(maxWidth: .infinity, minHeight: 22)
                            .background(RoundedRectangle(cornerRadius: 4).fill(model.page == p ? p.color : Color.white.opacity(0.06)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focusable(false)
                }
            }
            Group {
                switch model.page {
                case .setup: SetupPage()
                case .input: InputPage()
                case .preamp: PreampPage()
                case .feedback: FeedbackView()
                case .tune: TunePage()
                case .eq: EQPage()
                case .comp: CompPage()
                case .insert: InsertPage()
                case .delay: DelayPage()
                case .reverb: ReverbPage()
                case .sub: SubPage()
                case .mainEQ: MainEQPage()
                case .main: MainPage()
                case .presets: PresetPage()
                case .debug: DebugView().padding(10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Console.screen))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(model.page.color.opacity(0.5)))
        }
        .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Shared page pieces

private struct PageHeader: View {
    let title: String
    let color: Color
    var enabled: Binding<Bool>?
    var note: String?

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 15, weight: .heavy)).foregroundStyle(color)
            if let enabled {
                LitButton(title: enabled.wrappedValue ? "ON" : "BYPASS", lit: enabled.wrappedValue, color: color, width: 70) {
                    enabled.wrappedValue.toggle()
                }
            }
            if let note { Text(note).font(.caption).foregroundStyle(Console.label) }
            Spacer()
        }
    }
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
            ctx.draw(Text(f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))").font(.system(size: 9)).foregroundStyle(Console.label),
                     at: CGPoint(x: x(f, w) + 2, y: h - 2), anchor: .bottomLeading)
        }
        for db in stride(from: -dbRange, through: dbRange, by: labelEvery) {
            let y = h / 2 - CGFloat(db / dbRange) * h / 2
            var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y))
            ctx.stroke(p, with: .color(.white.opacity(db == 0 ? 0.25 : 0.08)))
            ctx.draw(Text(String(format: "%+.0f", db)).font(.system(size: 9)).foregroundStyle(Console.label),
                     at: CGPoint(x: 3, y: y - 1), anchor: .bottomLeading)
        }
    }
}

// MARK: - Setup

private struct SetupPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: "SETUP — ĐƯỜNG TÍN HIỆU", color: Console.input)
            RoutingView()
            SessionInfoView()
            HStack(alignment: .top, spacing: 10) {
                RemotePanel().frame(width: 380)
                GroupBox("Phím tắt & thao tác") {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Space: bật/tắt MUTE tổng • Esc: mute ngay (panic)")
                        Text("Knob/fader: kéo lên/xuống, giữ ⌥ để chỉnh tinh, nhấp đúp = giá trị mặc định (riêng fader MAIN không có mặc định)")
                        Text("Bấm ô đèn bên trái mỗi khối để bật/bypass, bấm tên khối để mở trên màn hình này")
                    }
                    .font(.callout).foregroundStyle(Console.label)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(4)
                }
            }
            Spacer()
        }
        .padding(12)
    }
}

// MARK: - HPF / Gate

private struct InputPage: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let s = engine.settings
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: "HIGH-PASS", color: Console.hpf, enabled: $engine.settings.highPass.enabled,
                       note: "24 dB/oct — cắt tiếng ù, rung bàn, gió")
            HStack(spacing: 16) {
                Knob(label: "TẦN SỐ", value: $engine.settings.highPass.frequency, range: 60...200, defaultValue: 100,
                     unit: "Hz", log: true, step: 1, color: Console.hpf, size: 54)
                Canvas { ctx, size in
                    FreqGrid.draw(ctx, size, dbRange: 24, labelEvery: 12)
                    var p = Path()
                    for i in 0...200 {
                        let x = size.width * CGFloat(i) / 200
                        let db = Response.highPassDb(s.highPass, at: FreqGrid.f(x, size.width))
                        let y = size.height / 2 - CGFloat(max(-24, min(24, db)) / 24) * size.height / 2
                        if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                    }
                    ctx.stroke(p, with: .color(Console.hpf.opacity(s.highPass.enabled ? 1 : 0.3)), lineWidth: 2)
                }
                .frame(height: 130)
            }
            .opacity(s.highPass.enabled ? 1 : 0.6)

            Divider()
            PageHeader(title: "NOISE GATE", color: Console.gate, enabled: $engine.settings.gate.enabled,
                       note: "Đóng tiếng ồn nền khi không nói/hát")
            HStack(spacing: 16) {
                Knob(label: "NGƯỠNG", value: $engine.settings.gate.thresholdDb, range: -80...(-20), defaultValue: -55,
                     unit: "dB", step: 0.5, color: Console.gate, size: 54)
                Knob(label: "RANGE", value: $engine.settings.gate.rangeDb, range: -60...(-6), defaultValue: -30,
                     unit: "dB", step: 1, color: Console.gate, size: 54)
                Knob(label: "RELEASE", value: $engine.settings.gate.releaseMs, range: 50...1000, defaultValue: 200,
                     unit: "ms", log: true, step: 5, color: Console.gate, size: 54)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Circle().fill(engine.dynamics.gateOpen ? Color.green : Color.orange).frame(width: 12, height: 12)
                        Text(s.gate.enabled ? (engine.dynamics.gateOpen ? "GATE MỞ" : "GATE ĐÓNG") : "GATE BYPASS")
                            .font(.system(size: 13, weight: .bold))
                        Text(String(format: "gain %.0f dB", engine.dynamics.gateGainDb)).font(.caption.monospacedDigit())
                            .foregroundStyle(Console.label)
                    }
                    ThresholdMeter(levelDb: engine.inputMeter.peakDb, thresholdDb: s.gate.thresholdDb, color: Console.gate)
                    Text("Vạch = ngưỡng. Mức mic (đỉnh) phải vượt vạch khi bạn nói thì gate mới mở.")
                        .font(.caption).foregroundStyle(Console.label)
                }
            }
            .opacity(s.gate.enabled ? 1 : 0.6)
            Spacer()
        }
        .padding(12)
    }
}

/// Horizontal −90…0 dB level bar with a threshold marker.
struct ThresholdMeter: View {
    let levelDb: Float
    let thresholdDb: Float
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let x = { (db: Float) -> CGFloat in CGFloat(min(1, max(0, (db + 90) / 90))) * w }
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.black.opacity(0.7))
                Rectangle().fill(levelDb > thresholdDb ? Color.green : Color.gray).frame(width: x(levelDb))
                Rectangle().fill(color).frame(width: 2).offset(x: x(thresholdDb) - 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2))
        }
        .frame(height: 12)
    }
}

// MARK: - Tune

private struct TunePage: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let t = engine.settings.autotune
        let d = engine.dynamics
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: "AUTOTUNE", color: Console.tune, enabled: $engine.settings.autotune.enabled,
                       note: "Thêm ~2–5 ms trễ khi bật. Hát một nốt rõ (không hợp âm).")
            HStack(alignment: .top, spacing: 20) {
                // Tuner display
                VStack(spacing: 6) {
                    let heard: String = {
                        guard d.tuneHz > 0 else { return "—" }
                        return TuneScale.name(ofMidi: 69 + 12 * log2f(d.tuneHz / 440))
                    }()
                    Text("NGHE").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
                    Text(heard).font(.system(size: 44, weight: .heavy).monospacedDigit()).foregroundStyle(Console.value)
                    Text(d.tuneHz > 0 ? String(format: "%.1f Hz", d.tuneHz) : "không có cao độ rõ")
                        .font(.caption.monospacedDigit()).foregroundStyle(Console.label)
                    CentsNeedle(cents: d.tuneHz > 0 ? offCents(d.tuneHz) : nil)
                        .frame(width: 220, height: 34)
                    HStack {
                        Text("→ \(TuneScale.name(ofMidi: d.tuneTargetMidi))").font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Console.tune)
                        Text(String(format: "đang sửa %+.0f¢", d.tuneCents)).font(.callout.monospacedDigit())
                    }
                }
                .frame(width: 240)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04)))

                VStack(alignment: .leading, spacing: 10) {
                    Text("GIỌNG (KEY)").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
                    HStack(spacing: 3) {
                        ForEach(0..<12, id: \.self) { k in
                            LitButton(title: TuneScale.noteNames[k], lit: t.key == k, color: Console.tune, width: 30) {
                                engine.settings.autotune.key = k
                            }
                        }
                    }
                    Text("THANG ÂM").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
                    HStack(spacing: 3) {
                        ForEach(TuneScale.allCases) { sc in
                            LitButton(title: sc.label, lit: t.scale == sc, color: Console.tune) { engine.settings.autotune.scale = sc }
                        }
                    }
                    HStack(spacing: 18) {
                        Knob(label: "TỐC ĐỘ CHỈNH", value: $engine.settings.autotune.retuneMs, range: 0...400, defaultValue: 40,
                             unit: "ms", step: 5, color: Console.tune, size: 52)
                            .opacity(t.hardTune ? 0.4 : 1).disabled(t.hardTune)
                        Knob(label: "ĐỘ MẠNH", value: $engine.settings.autotune.amountPercent, range: 0...100, defaultValue: 100,
                             unit: "%", step: 1, color: Console.tune, size: 52)
                        Knob(label: "MIX", value: $engine.settings.autotune.mixPercent, range: 0...100, defaultValue: 100,
                             unit: "%", step: 1, color: Console.tune, size: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            LitButton(title: "HARD TUNE (RAP)", lit: t.hardTune, color: .pink, width: 140, height: 30) {
                                engine.settings.autotune.hardTune.toggle()
                            }
                            Text("Bắt cả giọng nói/khàn, giữ qua phụ âm, tốc độ = 0").font(.caption).foregroundStyle(Console.label)
                            if t.hardTune && t.scale == .chromatic {
                                Text("Mẹo: chọn Ngũ cung thứ theo giọng của beat.").font(.caption).foregroundStyle(.orange)
                            }
                        }
                    }
                    Text("0 ms = robot (T-Pain) • 20–80 ms = rõ mà tự nhiên • 150+ ms = rất nhẹ")
                        .font(.caption).foregroundStyle(Console.label)
                }
            }
            .opacity(t.enabled ? 1 : 0.6)
            Spacer()
        }
        .padding(12)
    }

    private func offCents(_ hz: Float) -> Float {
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
            let color: Color = abs(c) < 10 ? .green : (abs(c) < 25 ? .yellow : .orange)
            ctx.fill(Path(roundedRect: CGRect(x: x - 3, y: 0, width: 6, height: h * 0.9), cornerRadius: 2), with: .color(color))
        }
    }
}

// MARK: - EQ (4-band PEQ, Yamaha-style)

private struct EQPage: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let s = engine.settings
        let notches = engine.notches.map { (frequency: $0.frequency, depthDb: $0.depthDb, q: $0.q) }
        PEQEditor(title: "CH 1 · PEQ 4 BAND", color: Console.eq, eq: $engine.settings.eq,
                  note: "Kéo điểm trên đồ thị (ngang = tần số theo bước 1/12 oct, dọc = gain). Nét mờ: tổng gồm HPF + notch chống hú.",
                  extra: { f in Response.highPassDb(s.highPass, at: f) + Response.notchesDb(notches, at: f) },
                  marker: s.highPass.enabled ? ("HPF", Double(s.highPass.frequency), Console.hpf) : nil) {
            peqGroup("HPF", Console.hpf) {
                LitButton(title: s.highPass.enabled ? "ON" : "OFF", lit: s.highPass.enabled, color: Console.hpf, width: 40) {
                    engine.settings.highPass.enabled.toggle()
                }
                Knob(label: "TẦN SỐ", value: $engine.settings.highPass.frequency, range: 60...200, defaultValue: 100,
                     unit: "Hz", log: true, step: 1, color: Console.hpf, size: 34)
            }
        }
    }
}

private struct MainEQPage: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        PEQEditor(title: "MAIN · PEQ 4 BAND", color: Console.main, eq: $engine.mainEQ,
                  note: "EQ hệ thống trên tổng mix (mic + app), trước limiter, cấp cho cả loa chính và sub. Không lưu theo preset.",
                  extra: nil, marker: nil) { EmptyView() }
    }
}

/// Graph with draggable band points + one column per band (type, frequency, gain, Q), as on a Yamaha
/// console's PEQ screen. Used for the mic channel and the MAIN bus.
struct PEQEditor<Extra: View>: View {
    let title: String
    let color: Color
    @Binding var eq: PEQ
    let note: String
    /// Added to the EQ for the faint "total" curve (e.g. HPF + notches). nil = no total curve.
    let extra: ((Double) -> Double)?
    let marker: (String, Double, Color)?
    @ViewBuilder var trailing: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PageHeader(title: title, color: color, enabled: $eq.enabled, note: note)
                Button("Flat") {
                    for k in PEQ.bandKeys { eq[keyPath: k].gainDb = 0 }
                }
                .controlSize(.small).focusable(false)
            }
            PEQGraph(eq: $eq, color: color, extra: extra, marker: marker)
                .frame(minHeight: 150, maxHeight: .infinity)
            // Wraps to two rows when the screen is narrow.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 6, alignment: .top)], alignment: .leading, spacing: 6) {
                ForEach(0..<4, id: \.self) { i in bandColumn(i) }
                trailing()
            }
        }
        .padding(12)
    }

    private func bandColumn(_ i: Int) -> some View {
        let key = PEQ.bandKeys[i]
        let b = eq[keyPath: key]
        let band = Binding(get: { eq[keyPath: key] }, set: { eq[keyPath: key] = $0 })
        let types = PEQ.types(forBand: i)
        return peqGroup(PEQ.bandNames[i], color) {
            VStack(spacing: 4) {
                if types.count > 1 {
                    HStack(spacing: 2) {
                        ForEach(types, id: \.self) { t in
                            LitButton(title: t.label, lit: b.type == t, color: color, width: 36, height: 18) { band.wrappedValue.type = t }
                        }
                    }
                } else {
                    Text("PEAK").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label).frame(height: 18)
                }
                HStack(spacing: 2) {
                    Knob(label: "FREQ", value: band.frequency, range: PEQ.frequencyRange,
                         defaultValue: PEQ().bands[i].frequency, unit: "Hz", log: true, color: color, size: 30,
                         format: { Fmt.peqHz($0) }, snap: { PEQ.snapFrequency($0) })
                    Knob(label: "GAIN", value: band.gainDb, range: PEQ.gainRange, defaultValue: 0, unit: "dB", step: 0.1,
                         color: color, size: 30, format: { String(format: "%+.1f", $0) })
                        .opacity(b.usesGain ? 1 : 0.3).allowsHitTesting(b.usesGain)
                    Knob(label: "Q", value: band.q, range: PEQ.qRange, defaultValue: 0.7, unit: "", log: true, color: color, size: 30,
                         format: { String(format: $0 < 1 ? "%.2f" : "%.1f", $0) }, snap: { ($0 * 100).rounded() / 100 })
                        .opacity(b.usesQ ? 1 : 0.3).allowsHitTesting(b.usesQ)
                }
            }
        }
    }

}

func peqGroup<C: View>(_ title: String, _ color: Color, @ViewBuilder _ content: () -> C) -> some View {
    VStack(spacing: 4) {
        Text(title).font(.system(size: 9, weight: .heavy)).foregroundStyle(color)
        HStack(spacing: 4, content: content)
    }
    .padding(6)
    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.04)))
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
                    ctx.draw(Text(Self.labels[i]).font(.system(size: 9, weight: .heavy)).foregroundStyle(.black), at: c)
                }
                if let (label, f, mc) = marker {
                    ctx.draw(Text(label).font(.system(size: 9, weight: .bold)).foregroundStyle(mc),
                             at: CGPoint(x: FreqGrid.x(f, size.width), y: 10))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in drag(g, size: size) }
                    .onEnded { _ in DragMemory.start["peq.band"] = nil }
            )
        }
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.35)))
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
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let c = engine.settings.compressor
        let gr = engine.dynamics.compressorReductionDb
        VStack(alignment: .leading, spacing: 10) {
            PageHeader(title: "COMPRESSOR", color: Console.comp, enabled: $engine.settings.compressor.enabled)
            HStack(spacing: 6) {
                ForEach(ChainSettings.CompressorType.allCases) { t in
                    LitButton(title: t.label, lit: c.type == t, color: Console.comp, width: 180) { engine.settings.compressor.type = t }
                }
                Text(c.type == .liveMic ? "không thêm độ trễ" : "thêm ~5 ms look-ahead").font(.caption).foregroundStyle(Console.label)
            }
            HStack(alignment: .top, spacing: 14) {
                TransferCurve(comp: c, levelDb: engine.inputMeter.peakDb)
                    .frame(width: 230, height: 230)
                VStack(spacing: 4) {
                    Text("GR").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
                    GeometryReader { geo in
                        ZStack(alignment: .top) {
                            Rectangle().fill(Color.black.opacity(0.7))
                            Rectangle().fill(Console.comp).frame(height: geo.size.height * CGFloat(min(1, -gr / 20)))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                    }
                    .frame(width: 14)
                    Text(String(format: "%.1f", gr)).font(.system(size: 10).monospacedDigit())
                }
                .frame(height: 230)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Knob(label: "NGƯỠNG", value: $engine.settings.compressor.thresholdDb, range: -40...0, defaultValue: -24,
                             unit: "dB", step: 0.5, color: Console.comp, size: 50)
                        if c.type == .liveMic {
                            Knob(label: "RATIO", value: $engine.settings.compressor.ratio, range: 1...20, defaultValue: 3,
                                 unit: ":1", log: true, step: 0.1, color: Console.comp, size: 50)
                            Knob(label: "KNEE", value: $engine.settings.compressor.kneeDb, range: 0...18, defaultValue: 6,
                                 unit: "dB", step: 0.5, color: Console.comp, size: 50, format: { String(format: "%.1f dB", $0) })
                        } else {
                            Knob(label: "HEADROOM", value: $engine.settings.compressor.headroomDb, range: 1...30, defaultValue: 10,
                                 unit: "dB", step: 0.5, color: Console.comp, size: 50, format: { String(format: "%.1f dB", $0) })
                        }
                    }
                    HStack(spacing: 12) {
                        Knob(label: "ATTACK", value: $engine.settings.compressor.attackMs, range: 1...100, defaultValue: 10,
                             unit: "ms", log: true, step: 0.5, color: Console.comp, size: 50)
                        Knob(label: "RELEASE", value: $engine.settings.compressor.releaseMs, range: 20...1000, defaultValue: 150,
                             unit: "ms", log: true, step: 5, color: Console.comp, size: 50)
                        Knob(label: "MAKEUP", value: $engine.settings.compressor.makeupGainDb, range: 0...20, defaultValue: 3,
                             unit: "dB", step: 0.5, color: Console.comp, size: 50)
                    }
                    Text("Chấm trắng trên đồ thị = mức mic hiện tại (trước EQ, ước lượng).").font(.caption).foregroundStyle(Console.label)
                }
            }
            .opacity(c.enabled ? 1 : 0.6)
            Spacer()
        }
        .padding(12)
    }
}

// MARK: - Preamp compressor

private struct PreampPage: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let p = engine.settings.preampComp
        let gr = engine.dynamics.preampReductionDb
        let c = Response.preampCurve(amountPercent: p.amountPercent)
        VStack(alignment: .leading, spacing: 10) {
            PageHeader(title: "PREAMP COMPRESSOR", color: Console.preamp, enabled: $engine.settings.preampComp.enabled,
                       note: "Nén một núm ngay sau preamp: giữ giọng đều trước chống hú, tune, EQ")
            HStack(spacing: 6) {
                LitButton(title: "OPTO", lit: !p.fast, color: Console.preamp, width: 110) { engine.settings.preampComp.fast = false }
                LitButton(title: "FAST", lit: p.fast, color: Console.preamp, width: 110) { engine.settings.preampComp.fast = true }
                Text(p.fast ? "attack 1 ms, nhả 60 ms — bắt tiếng bật hơi, la to" : "attack 10 ms, nhả chậm dần khi nén sâu — êm, tự nhiên")
                    .font(.caption).foregroundStyle(Console.label)
            }
            HStack(alignment: .top, spacing: 14) {
                TransferCurve(curve: { Response.preampOutDb(p, inputDb: $0) }, thresholdDb: c.thresholdDb,
                              levelDb: engine.inputMeter.peakDb, color: Console.preamp)
                    .frame(width: 230, height: 230)
                VStack(spacing: 4) {
                    Text("GR").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
                    GeometryReader { geo in
                        ZStack(alignment: .top) {
                            Rectangle().fill(Color.black.opacity(0.7))
                            Rectangle().fill(Console.preamp).frame(height: geo.size.height * CGFloat(min(1, -gr / 20)))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                    }
                    .frame(width: 14)
                    Text(String(format: "%.1f", gr)).font(.system(size: 10).monospacedDigit())
                }
                .frame(height: 230)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        Knob(label: "COMP", value: $engine.settings.preampComp.amountPercent, range: 0...100, defaultValue: 40,
                             unit: "%", step: 1, color: Console.preamp, size: 72)
                        Knob(label: "OUTPUT", value: $engine.settings.preampComp.outputDb, range: -12...12, defaultValue: 0,
                             unit: "dB", step: 0.5, color: Console.preamp, size: 50, format: { String(format: "%+.1f dB", $0) })
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(format: "Ngưỡng %.0f dB • Ratio %.1f:1 • Knee %.0f dB • Bù tự động %+.1f dB",
                                    c.thresholdDb, c.ratio, c.kneeDb, c.makeupDb))
                            .font(.system(size: 11).monospacedDigit()).foregroundStyle(Console.value)
                        Text("Vặn COMP lên tới khi GR nhảy khoảng 3–6 dB lúc hát bình thường.")
                        Text("Dùng cùng COMP chính: preamp nén nhẹ cho đều, COMP chính tạo tiếng.")
                        Text("Tăng COMP làm tiếng nền to lên — nếu bị hú, giảm COMP hoặc bật GATE.")
                    }
                    .font(.caption).foregroundStyle(Console.label)
                }
            }
            .opacity(p.enabled ? 1 : 0.6)
            Spacer()
        }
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
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.35)))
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
            ctx.draw(Text("VÀO").font(.system(size: 9)).foregroundStyle(Console.label), at: CGPoint(x: size.width - 4, y: size.height - 4), anchor: .bottomTrailing)
            ctx.draw(Text("RA").font(.system(size: 9)).foregroundStyle(Console.label), at: CGPoint(x: 4, y: 4), anchor: .topLeading)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

// MARK: - Insert, Delay, Reverb

private struct InsertPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PageHeader(title: "INSERT — PLUGIN AU", color: Console.insert)
            Text("Khe cắm plugin Audio Unit của bên thứ ba (giữa Compressor và Delay) sẽ có ở Phase 4: chọn plugin đã cài, bật/bypass, mở giao diện riêng của plugin.")
                .foregroundStyle(Console.label)
            Spacer()
        }
        .padding(12)
    }
}

private struct DelayPage: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let dl = engine.settings.delay
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: "FX 1 — DELAY / ECHO", color: Console.delay, enabled: $engine.settings.delay.enabled)
            Canvas { ctx, size in
                // Echo taps: one bar per repeat, height = level (mix × feedbackⁿ), x = time.
                let span = max(1.0, Double(dl.timeMs) * 8)
                func x(_ ms: Double) -> CGFloat { CGFloat(ms / span) * size.width }
                ctx.fill(Path(CGRect(x: x(0), y: 0, width: 4, height: size.height)), with: .color(.white.opacity(0.8)))
                var level = Double(dl.mixPercent) / 100
                var t = Double(dl.timeMs), n = 0
                while t < span, n < 30, level > 0.005 {
                    let h = CGFloat(min(1, level * 1.6)) * size.height
                    ctx.fill(Path(CGRect(x: x(t), y: size.height - h, width: 4, height: h)), with: .color(Console.delay.opacity(dl.enabled ? 1 : 0.3)))
                    level *= Double(dl.feedbackPercent) / 100
                    t += Double(dl.timeMs); n += 1
                }
                ctx.draw(Text(String(format: "%.0f ms", span)).font(.system(size: 9)).foregroundStyle(Console.label),
                         at: CGPoint(x: size.width - 2, y: 2), anchor: .topTrailing)
            }
            .frame(height: 120)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.35)))
            HStack(spacing: 18) {
                Knob(label: "THỜI GIAN", value: $engine.settings.delay.timeMs, range: 20...1000, defaultValue: 180,
                     unit: "ms", log: true, step: 1, color: Console.delay, size: 56)
                Knob(label: "FEEDBACK", value: $engine.settings.delay.feedbackPercent, range: 0...90, defaultValue: 20,
                     unit: "%", step: 1, color: Console.delay, size: 56)
                Knob(label: "LOW-PASS", value: $engine.settings.delay.lowPassCutoff, range: 1000...15000, defaultValue: 6000,
                     unit: "Hz", log: true, step: 50, color: Console.delay, size: 56)
                Knob(label: "MIX", value: $engine.settings.delay.mixPercent, range: 0...60, defaultValue: 12,
                     unit: "%", step: 1, color: Console.delay, size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("NHANH").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
                    HStack(spacing: 4) {
                        ForEach([80, 120, 180, 250, 375, 500], id: \.self) { ms in
                            LitButton(title: "\(ms)", lit: Int(dl.timeMs) == ms, color: Console.delay, width: 40) {
                                engine.settings.delay.timeMs = Float(ms)
                            }
                        }
                    }
                    Text("Slapback 80–120 ms • echo 250–500 ms").font(.caption).foregroundStyle(Console.label)
                }
            }
            .opacity(dl.enabled ? 1 : 0.6)
            Spacer()
        }
        .padding(12)
    }
}

// MARK: - Sub out

private struct SubPage: View {
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices

    var body: some View {
        @Bindable var engine = engine
        let s = engine.sub
        VStack(alignment: .leading, spacing: 10) {
            PageHeader(title: "SUB OUT", color: Console.sub, enabled: $engine.sub.enabled,
                       note: "Ra: \(devices.selectedSubOutput?.name ?? "chưa chọn thiết bị (strip SUB)") — lấy từ mix sau MASTER, mono")
            Canvas { ctx, size in
                FreqGrid.draw(ctx, size, dbRange: 24, labelEvery: 6)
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
                curve({ Response.subMainDb(s, at: $0) }, Console.main.opacity(0.8), dashed: true)
                curve({ Response.subDb(s, at: $0) }, Console.sub, dashed: false)
                let xx = FreqGrid.x(Double(s.crossoverHz), size.width)
                var v = Path(); v.move(to: CGPoint(x: xx, y: 0)); v.addLine(to: CGPoint(x: xx, y: size.height))
                ctx.stroke(v, with: .color(Console.sub.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                ctx.draw(Text("SUB").font(.system(size: 10, weight: .bold)).foregroundStyle(Console.sub), at: CGPoint(x: 30, y: 12), anchor: .topLeading)
                ctx.draw(Text("LOA CHÍNH").font(.system(size: 10, weight: .bold)).foregroundStyle(Console.main), at: CGPoint(x: size.width - 6, y: 12), anchor: .topTrailing)
            }
            .frame(height: 180)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            HStack(alignment: .top, spacing: 14) {
                group("CROSSOVER") {
                    Knob(label: "TẦN SỐ", value: $engine.sub.crossoverHz, range: 40...200, defaultValue: 90,
                         unit: "Hz", log: true, step: 1, color: Console.sub, size: 48)
                    LitButton(title: "HPF LOA CHÍNH", lit: s.mainHighPass, color: Console.main, width: 110) { engine.sub.mainHighPass.toggle() }
                }
                group("SUBSONIC") {
                    Knob(label: "HPF", value: $engine.sub.subsonicHz, range: 15...60, defaultValue: 30,
                         unit: "Hz", step: 1, color: Console.sub, size: 40)
                    LitButton(title: s.subsonicOn ? "ON" : "OFF", lit: s.subsonicOn, color: Console.sub, width: 60) { engine.sub.subsonicOn.toggle() }
                }
                group("PHA") {
                    LitButton(title: s.invert ? "Ø 180°" : "Ø 0°", lit: s.invert, color: Console.sub, width: 70) { engine.sub.invert.toggle() }
                    Knob(label: "DELAY", value: $engine.sub.delayMs, range: 0...20, defaultValue: 0,
                         unit: "ms", step: 0.1, color: Console.sub, size: 40, format: { String(format: "%.1f ms", $0) })
                }
            }
            HStack(alignment: .top, spacing: 14) {
                group("EQ 1") {
                    HStack(spacing: 4) {
                        Knob(label: "F1", value: $engine.sub.eq1.frequency, range: 20...200, defaultValue: 50, unit: "Hz", log: true, step: 1, color: Console.eq, size: 34)
                        Knob(label: "G1", value: $engine.sub.eq1.gainDb, range: -12...12, defaultValue: 0, unit: "dB", step: 0.5, color: Console.eq, size: 34)
                        Knob(label: "Q1", value: $engine.sub.eq1.q, range: 0.5...8, defaultValue: 1.4, unit: "", log: true, step: 0.1, color: Console.eq, size: 34,
                             format: { String(format: "%.1f", $0) })
                    }
                }
                group("EQ 2") {
                    HStack(spacing: 4) {
                        Knob(label: "F2", value: $engine.sub.eq2.frequency, range: 20...200, defaultValue: 80, unit: "Hz", log: true, step: 1, color: Console.eq, size: 34)
                        Knob(label: "G2", value: $engine.sub.eq2.gainDb, range: -12...12, defaultValue: 0, unit: "dB", step: 0.5, color: Console.eq, size: 34)
                        Knob(label: "Q2", value: $engine.sub.eq2.q, range: 0.5...8, defaultValue: 1.4, unit: "", log: true, step: 0.1, color: Console.eq, size: 34,
                             format: { String(format: "%.1f", $0) })
                    }
                }
            }
            Text("Căn pha: đứng ở vị trí khán giả, bật/tắt Ø và chỉnh DELAY tới khi vùng tần số cắt nghe dày nhất. Sub chỉ nhận tiếng sau MASTER — MUTE/PANIC tắt cả sub.")
                .font(.caption).foregroundStyle(Console.label)
            Spacer()
        }
        .padding(12)
        .opacity(s.enabled ? 1 : 0.7)
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
            content()
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04)))
    }
}

private struct ReverbPage: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        let r = engine.settings.reverb
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: "FX 2 — REVERB", color: Console.reverb, enabled: $engine.settings.reverb.enabled)
            HStack(alignment: .top, spacing: 18) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(130), spacing: 6), count: 3), spacing: 6) {
                    ForEach(ReverbPreset.allCases) { p in
                        LitButton(title: p.label, lit: r.preset == p, color: Console.reverb, height: 28) { engine.settings.reverb.preset = p }
                    }
                }
                .frame(width: 410)
                Knob(label: "MIX", value: $engine.settings.reverb.mixPercent, range: 0...80, defaultValue: 10,
                     unit: "%", step: 1, color: Console.reverb, size: 64)
            }
            .opacity(r.enabled ? 1 : 0.6)
            Text("Nói: phòng nhỏ 5–10 %. Hát: hội trường / plate 15–30 %. Mix cao dễ hú hơn.").font(.caption).foregroundStyle(Console.label)
            Spacer()
        }
        .padding(12)
    }
}

// MARK: - Main, presets

private struct MainPage: View {
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: "MAIN — LIMITER & LOA", color: Console.main, note: "Limiter luôn bật, chặn đỉnh ở 0 dBFS để bảo vệ loa")
            HStack(spacing: 18) {
                Knob(label: "ATTACK", value: $engine.settings.limiter.attackMs, range: 1...30, defaultValue: 1,
                     unit: "ms", step: 0.5, color: Console.main, size: 56)
                Knob(label: "RELEASE", value: $engine.settings.limiter.releaseMs, range: 1...60, defaultValue: 25,
                     unit: "ms", step: 1, color: Console.main, size: 56)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Attack cũng là độ trễ look-ahead của limiter.").font(.caption).foregroundStyle(Console.label)
                    HStack {
                        Text("RA").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
                        MeterBar(reading: engine.outputMeter)
                        Text(Fmt.db(engine.outputMeter.peakDb)).font(.caption.monospacedDigit()).frame(width: 44)
                    }
                    HStack {
                        Text("VÀO").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
                        MeterBar(reading: engine.inputMeter)
                        Text(Fmt.db(engine.inputMeter.peakDb)).font(.caption.monospacedDigit()).frame(width: 44)
                    }
                }
            }
            SessionInfoView()
            Text("Thứ tự: MIC → GAIN → HPF → GATE → PRE COMP → CHỐNG HÚ → TUNE → EQ → COMP → [INSERT] → FADER CH1 → DELAY → REVERB → LIMITER → MAIN → LOA")
                .font(.caption.monospaced()).foregroundStyle(Console.label)
            Spacer()
        }
        .padding(12)
    }
}

private struct PresetPage: View {
    @Environment(AppModel.self) private var model
    @Environment(PresetStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: "PRESET / SCENE", color: .white, note: "Preset lưu toàn bộ xử lý + notch cố định. Không lưu fader & mute (an toàn cho loa).")
            PresetBar()
            Text("CÓ SẴN").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
            presetGrid(PresetStore.builtIns)
            if !store.userPresets.isEmpty {
                Text("CỦA TÔI").font(.system(size: 9, weight: .bold)).foregroundStyle(Console.label)
                presetGrid(store.userPresets)
            }
            Spacer()
        }
        .padding(12)
    }

    private func presetGrid(_ presets: [Preset]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(160), spacing: 6), count: 4), alignment: .leading, spacing: 6) {
            ForEach(presets) { p in
                LitButton(title: p.name, lit: model.currentPresetName == p.name, color: .white, height: 30) { model.loadPreset(p.name) }
            }
        }
    }
}
