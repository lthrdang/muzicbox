import AppKit
import MuzicBoxCore
import SwiftUI

// The console row: 8 channel strips (a collapsed slot for a channel without a source), then FX
// return, MON, SUB and MAIN.
// Meters are Core Animation layers that read `engine.live` (unobserved) on the shared 30 Hz ticker;
// strip bodies only read the scene/routing, so they re-render when a control changes, never at
// meter rate.

enum StripStyle {
    /// Minimum fader height (incl. its 30 pt of end stops) by density.
    static func faderMin(_ d: StripDensity) -> CGFloat { d == .compact ? 80 : 120 }

    /// Scribble colour by source kind: interface = mic yellow, app = pink, off = grey.
    static func color(_ source: ChannelSource) -> Color {
        switch source {
        case .off: return Console.off
        case .interface: return Console.input
        case .app(let s): return s == .off ? Console.off : Console.app
        }
    }

    /// Mono source → constant-power PAN; stereo pair / app → BALANCE.
    static func panLabel(_ source: ChannelSource) -> String {
        switch source {
        case .interface(_, let stereo): return stereo ? "BAL" : "PAN"
        case .app(let s): return s == .off ? "PAN" : "BAL"
        case .off: return "PAN"
        }
    }

    /// One short status line under a strip (nil = nothing to say).
    @MainActor
    static func status(_ engine: AudioEngineManager, _ i: Int) -> (String, Color)? {
        let src = engine.channelRouting[i].source
        if src.isOff { return ("Chưa chọn nguồn", Console.label) }
        if src.usesInterface && !engine.micEnabled { return ("MIC OFF", Console.warn) }
        if let s = engine.channelStatus[i] { return (s, Console.warn) }
        if engine.isRunning && !engine.channelActive[i] { return ("Đang chờ…", Console.label) }
        if !engine.isRunning && !engine.isBusy { return ("Bấm START", Console.label) }
        return nil
    }

    /// Several colours = the level scale (green / amber / red steps, see `HBarLayerView.fill`).
    static func meterColors() -> [Color] { [Console.ok, Console.ok, Console.meterMid, Console.mute] }

    /// Silk-screen caption on a strip.
    static func caption(_ text: String) -> some View {
        Text(text).font(Console.labelFont(9, weight: .bold)).tracking(0.5).foregroundStyle(Console.label).lineLimit(1).fixedSize()
    }

    /// Status line under a master strip.
    static func masterStatus(_ text: String, color: Color = Console.label) -> some View {
        Text(text).font(Console.labelFont(10, weight: .medium)).foregroundStyle(color)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 14, alignment: .top)
            .help(text)
    }
}

// MARK: - Console row

/// Channel strips (scrolling when they don't fit) | masters pinned at the right edge.
struct ConsoleRow: View {
    let layout: MixerLayout
    let bank: ChannelBank
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        let s = MixerLayout.spacing
        let appChannel = bank.visible.first { engine.channelRouting[$0].source.appSource != nil }
        HStack(alignment: .top, spacing: s) {
            HScroll {
                HStack(spacing: s) {
                    ForEach(bank.visible, id: \.self) { i in
                        ChannelSlot(index: i, layout: layout).tourAnchor(i == appChannel ? .appStrip : nil)
                    }
                    if let add = bank.addChannel {
                        AddChannelSlot(index: add, width: layout.collapsedWidth)
                    }
                }
                .frame(height: layout.rowHeight)
            }
            .frame(width: layout.bankViewport(bank), height: layout.consoleHeight)
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 2).padding(.vertical, 20).padding(.horizontal, 2)
                .frame(width: MixerLayout.separatorWidth, height: layout.rowHeight)
            HStack(spacing: s) {
                ReturnStrip(bus: .reverb, width: layout.returnWidth)
                ReturnStrip(bus: .echo, width: layout.returnWidth)
                if layout.showsMonitor { MonitorStrip(width: layout.masterWidth) }
                SubStrip(width: layout.masterWidth)
                MainStrip(width: layout.mainWidth).tourAnchor(.mainStrip)
            }
            .frame(height: layout.rowHeight)
        }
        .environment(\.stripDensity, layout.density)
    }
}

/// One place in the channel bank: the full strip, or the collapsed slot while the channel has no source.
private struct ChannelSlot: View {
    let index: Int
    let layout: MixerLayout
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        if engine.channelRouting[index].source.isOff {
            CollapsedSlotView(index: index, width: layout.collapsedWidth)
        } else {
            ChannelStripView(index: index, width: layout.channelWidth, knob: layout.channelKnob)
        }
    }
}

// MARK: - Collapsed slot

/// A channel without a source: its number and one dashed button that opens the source menu. No MUTE
/// key and no knobs, so an unused channel adds nothing red to the console.
struct CollapsedSlotView: View {
    let index: Int
    var width: CGFloat = MixerLayout.collapsedMin
    @Environment(AppModel.self) private var model

    var body: some View {
        let selected = model.selectedChannel == index
        StripPanel(width: width, spacing: 4, padding: 4, highlight: selected ? Console.off : nil) {
            Button { model.select(index) } label: {
                Text("\(index + 1)").font(Console.monoFont(11, weight: .semibold)).foregroundStyle(Console.text2)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 2).fill(Console.s3))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.edge, lineWidth: 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
            .help("CH \(index + 1) — chưa chọn nguồn")
            ConsoleMenu {
                SourceMenuItems(index: index)
            } label: {
                VStack(spacing: 6) {
                    Text("+").font(.system(size: 18, weight: .light))
                    Text("Chọn nguồn").font(Console.labelFont(10)).tracking(0.8).textCase(.uppercase)
                        .multilineTextAlignment(.center).lineLimit(2)
                }
                .foregroundStyle(Console.label)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.s4, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                .contentShape(Rectangle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .help("Chọn nguồn cho CH \(index + 1). Đổi nguồn khi đang chạy sẽ khởi động lại âm thanh (~1 s).")
        }
    }
}

/// Simple mode: picking a source here fills the lowest free channel, which then shows as a strip.
struct AddChannelSlot: View {
    let index: Int
    var width: CGFloat = MixerLayout.collapsedMin

    var body: some View {
        StripPanel(width: width, spacing: 4, padding: 4) {
            ConsoleMenu {
                SourceMenuItems(index: index, includeOff: false)
            } label: {
                VStack(spacing: 6) {
                    Text("+").font(.system(size: 18, weight: .light))
                    Text("Thêm kênh").font(Console.labelFont(10)).tracking(0.8).textCase(.uppercase)
                        .multilineTextAlignment(.center).lineLimit(2)
                }
                .foregroundStyle(Console.label)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.s4, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                .contentShape(Rectangle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .help("Thêm kênh — chọn nguồn (mic, app…) cho CH \(index + 1)")
        }
    }
}

// MARK: - Channel strip

struct ChannelStripView: View {
    let index: Int
    var width: CGFloat = MixerLayout.channelMin
    /// Knob diameter (`MixerLayout.channelKnob`).
    var knob: CGFloat = 28
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.stripDensity) private var density

    var body: some View {
        @Bindable var engine = engine
        let i = index
        let ch = engine.mixer.channels[i]
        let route = engine.channelRouting[i]
        let color = StripStyle.color(route.source)
        let selected = model.selectedChannel == i
        let micOff = route.source.usesInterface && !engine.micEnabled
        let c = $engine.mixer.channels[i]
        let simple = model.isSimple
        StripPanel(width: width, spacing: 3, padding: MixerLayout.channelPadding, highlight: selected ? color : nil) {
            ChannelName(index: i, color: color, soloed: route.solo, desaturated: micOff)
            // MIC OFF: everything between the scribble and the status line is dimmed.
            Group {
            HStack(spacing: 3) {
                SourceMenu(index: i)
                if width >= RemoveChannelButton.minStripWidth { RemoveChannelButton(index: i) }
            }

            if simple {
                GenreMenu(index: i)
            } else {
                knobSection(ch, c, route)
            }

            HStack(spacing: 3) {
                LitButton(title: "MUTE", lit: route.muted, color: Console.mute, height: 20) { engine.channelRouting[i].muted.toggle() }
                if !simple {
                    LitButton(title: "SOLO", lit: route.solo, color: Console.solo, height: 20) { engine.channelRouting[i].solo.toggle() }
                        .help("Solo (PFL): MON chỉ nghe các kênh đang solo, trước fader. Loa chính không đổi.")
                }
            }

            HStack(alignment: .bottom, spacing: 2) {
                // The room left of the fader holds the channel's 4-band EQ gains.
                StripEQColumn(index: i, eq: c.eq)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Fader(id: "ch\(i)", value: $engine.channelRouting[i].faderDb, taper: .channel, defaultValue: 0, color: color)
                FastVMeter(read: { engine.live.channels[i].output }, width: 8)
            }
            .frame(maxHeight: .infinity)
            .frame(minHeight: StripStyle.faderMin(density))
            if !simple {
                HStack(spacing: 3) {
                    LCDReadout(text: Fmt.db(route.faderDb), muted: route.muted)
                    Spacer(minLength: 0)
                    StripStyle.caption("GR")
                    FastHBar(read: { (CGFloat(min(1, max(0, -engine.live.channels[i].compressorReductionDb / 20))), nil) },
                             fromRight: true, colors: [Console.comp], height: 4)
                        .frame(width: 30)
                        .help("Compressor gain reduction (0…20 dB)")
                }
                .frame(height: 18)
            }
            }
            .opacity(micOff ? 0.45 : 1)
            if !simple { statusLine }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.select(i) })
    }

    /// GAIN · PAN · Ø/MAIN, the input meter, the processing lights and the aux sends.
    @ViewBuilder private func knobSection(_ ch: ChannelSettings, _ c: Binding<ChannelSettings>, _ route: ChannelRouting) -> some View {
        let i = index
        let panLabel = StripStyle.panLabel(route.source)
        // Knob grid, 3 equal columns. Row 1: GAIN · PAN/BAL · Ø over MAIN (centred on the knobs).
        grid(alignment: .center) {
            knobCell("GAIN", value: Fmt.shortDb(ch.inputGainDb)) {
                MiniKnob(id: "gain\(i)", value: c.inputGainDb, range: -12...24, defaultValue: 0, color: Console.input,
                         size: knob, help: "Gain (trim) −12…+24 dB. Nhấp đúp = 0 dB.")
            }
            knobCell(panLabel, value: Fmt.pan(ch.balance)) {
                MiniKnob(id: "bal\(i)", value: c.balance, range: -1...1, defaultValue: 0, step: 0.02, color: Console.value,
                         size: knob, help: panLabel == "PAN" ? "Pan (nguồn mono). Nhấp đúp = giữa." : "Balance (nguồn stereo). Nhấp đúp = giữa.")
            }
            VStack(spacing: 4) {
                TinyToggle(title: "Ø", lit: ch.invert, color: Console.input, width: switchWidth, height: 15) { c.wrappedValue.invert.toggle() }
                    .help("Đảo pha (polarity)")
                TinyToggle(title: "MAIN", lit: ch.sends.main, color: Console.main, width: switchWidth, height: 15) {
                    c.wrappedValue.sends.main.toggle()
                }
                .help("Gửi kênh vào MAIN (sau fader)")
            }
            .frame(maxWidth: .infinity)
        }
        FastHBar(read: {
            let m = engine.live.channels[i].input
            return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
        }, colors: StripStyle.meterColors(), height: 4, ghost: route.muted)
            .help("Mức vào (sau gain). Vạch trắng = đỉnh.")

        if density == .full {
            indicators(ch)
        }

        // Row 2: the four aux sends, each with its PRE switch (compact: the value lights up instead).
        grid {
            sendCell("MON", level: c.sends.monDb, pre: c.sends.monPre, color: Console.mon)
            sendCell("SUB", level: c.sends.subDb, pre: c.sends.subPre, color: Console.sub)
            sendCell("REV", level: c.sends.revDb, pre: c.sends.revPre, color: Console.reverb)
            sendCell("ECHO", level: c.sends.echoDb, pre: c.sends.echoPre, color: Console.delay)
        }
    }

    @ViewBuilder private var statusLine: some View {
        let s = StripStyle.status(engine, index)
        let lines = density == .compact ? 1 : 2
        Text(s?.0 ?? " ")
            .font(Console.labelFont(10, weight: .medium))
            .foregroundStyle(s?.1 ?? Console.label)
            .lineLimit(lines).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: CGFloat(lines) * 12, maxHeight: CGFloat(lines) * 12, alignment: .top)
            .help(s?.0 ?? "")
    }

    // MARK: Knob grid

    /// Width of one knob-grid column (3 per strip).
    private var column: CGFloat { MixerLayout.knobColumn(width: width) }
    /// Ø / MAIN / PRE switches: the column, at most 34 pt.
    private var switchWidth: CGFloat { min(column - 2, 34) }
    /// The send row has four columns in the width of three.
    private var sendColumn: CGFloat { (3 * column - MixerLayout.knobGridGap) / 4 }
    private var sendKnob: CGFloat { min(knob, sendColumn) }
    private var sendSwitchWidth: CGFloat { min(sendColumn - 2, 34) }
    /// Captions above the knobs (compact: only the sends have them).
    private var showLabels: Bool { density != .compact }

    /// One grid row: three equal columns.
    private func grid<C: View>(alignment: VerticalAlignment = .top, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: alignment, spacing: MixerLayout.knobGridGap) { content() }
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Caption above (full / medium), knob, value below (tucked 3 pt into the open bottom of the arc).
    private func knobCell<K: View>(_ label: String, value: String, @ViewBuilder knob: () -> K) -> some View {
        VStack(spacing: 0) {
            if showLabels { caption(label) }
            knob()
            valueText(value)
        }
        .frame(maxWidth: .infinity)
    }

    private func caption(_ label: String) -> some View {
        Text(label).font(Console.labelFont(10)).tracking(0.5).foregroundStyle(Console.label)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(height: 10)
    }

    private func valueText(_ value: String) -> some View {
        Text(value).font(Console.monoFont(10)).foregroundStyle(Console.value)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(height: 12)
            .padding(.top, -3)
    }

    /// Aux send: caption, knob, value, PRE switch. Compact: the value itself is the PRE
    /// switch (lit in the bus colour when PRE); PRE/POST is also on right-click.
    private func sendCell(_ label: String, level: Binding<Float>, pre: Binding<Bool>, color: Color) -> some View {
        let on = level.wrappedValue > -90
        let isPre = pre.wrappedValue
        let state = (isPre ? "PRE" : "POST") + " " + Fmt.shortDb(level.wrappedValue) + " dB"
        let preHelp = isPre ? "Trước fader (không theo fader kênh)" : "Sau fader (theo fader kênh)"
        return VStack(spacing: 0) {
            caption(label)
            MiniKnob(id: "\(label)\(index)", value: level, range: -90...10, taper: .channel, defaultValue: -90,
                     color: on ? color : Console.off, size: sendKnob,
                     help: showLabels ? "Gửi \(label) (−∞…+10 dB). Nhấp đúp = tắt."
                                      : "Gửi \(label): \(state). Nhấp đúp = tắt. Bấm số = PRE/POST.")
            if showLabels {
                valueText(Fmt.shortDb(level.wrappedValue))
                TinyToggle(title: "PRE", lit: isPre, color: color, width: sendSwitchWidth, height: 13) { pre.wrappedValue.toggle() }
                    .help(preHelp)
                    .padding(.top, 1)
            } else {
                Button { pre.wrappedValue.toggle() } label: {
                    Text(Fmt.shortDb(level.wrappedValue))
                        .font(Console.monoFont(10))
                        .foregroundStyle(isPre ? Console.keyText : Console.value)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(width: sendSwitchWidth, height: 12)
                        .background(RoundedRectangle(cornerRadius: 2).fill(isPre ? color : Color.clear))
                        .contentShape(Rectangle())
                }
                .padding(.top, -3)
                .buttonStyle(.plain).focusable(false)
                .help("\(label) \(isPre ? "PRE" : "POST"): " + preHelp + " — bấm để đổi")
            }
        }
        .frame(maxWidth: .infinity)
        .opacity(on ? 1 : 0.7)
        .contextMenu {
            Button(isPre ? "\(label): chuyển sang sau fader (POST)" : "\(label): chuyển sang trước fader (PRE)") {
                pre.wrappedValue.toggle()
            }
            Button("\(label): tắt gửi") { level.wrappedValue = -90 }
        }
    }

    /// Processing lights: 3 × 2, or 6 × 1 when the strip is wide enough for 23 pt lights.
    private func indicators(_ ch: ChannelSettings) -> some View {
        let i = index
        let inner = width - 2 * MixerLayout.channelPadding
        let oneRow = inner >= 156
        let gap: CGFloat = 3
        let w = ((inner - gap * (oneRow ? 5 : 2)) / (oneRow ? 6 : 3)).rounded(.down)
        func ind(_ t: String, _ on: Bool, _ c: Color, _ p: MixerPage) -> some View {
            TinyToggle(title: t, lit: on, color: c, width: w, height: 13) { model.select(i, page: p) }
                .help("\(t): \(on ? "đang bật" : "tắt") — bấm để mở trang \(p.title) của CH \(i + 1)")
        }
        let first = Group {
            ind("HPF", ch.highPass.enabled, Console.hpf, .input)
            ind("GATE", ch.gate.enabled, Console.gate, .input)
            ind("EQ", ch.eq.enabled && !ch.eq.isFlat, Console.eq, .eq)
        }
        let second = Group {
            ind("COMP", ch.compressor.enabled || ch.preampComp.enabled, Console.comp, ch.compressor.enabled || !ch.preampComp.enabled ? .comp : .preamp)
            ind("FB", ch.feedback.enabled, Console.feedback, .feedback)
            ind("TUNE", ch.autotune.enabled, Console.tune, .tune)
        }
        return VStack(spacing: 2) {
            if oneRow {
                HStack(spacing: gap) { first; second }
            } else {
                HStack(spacing: gap) { first }
                HStack(spacing: gap) { second }
            }
        }
    }
}

/// The channel's PEQ beside its fader: EQ on/off, then LOW / LOW-MID / HIGH-MID / HIGH gain knobs
/// (frequency, type and Q stay on the EQ page; a band set to HPF/LPF shows its type instead of a knob).
/// Sizes itself to the room it gets and hides when that is too small for a usable knob.
private struct StripEQColumn: View {
    let index: Int
    @Binding var eq: PEQ
    @Environment(AppModel.self) private var model

    /// Two-letter captions; the full band names are in the tooltips.
    private static let short = ["LO", "LM", "HM", "HI"]
    private static let header: CGFloat = 15
    /// Caption + value around each knob.
    private static let textRows: CGFloat = 9 + 10

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let slot = (geo.size.height - Self.header - 4) / 4
            // Roomy: caption + knob + value. Tight: knob + value (the band name is in the tooltip).
            let roomy = min(w - 2, slot - Self.textRows, 40).rounded(.down)
            let captions = roomy >= 20
            let knob = captions ? roomy : min(w - 2, slot - 10, 40).rounded(.down)
            if knob >= 16 {
                VStack(spacing: 0) {
                    TinyToggle(title: "EQ", lit: eq.enabled, color: Console.eq, width: min(w - 2, 34), height: 13) {
                        eq.enabled.toggle()
                    }
                    .help("Bật/tắt EQ 4 band của CH \(index + 1)")
                    .frame(height: Self.header, alignment: .top)
                    Spacer(minLength: 2)
                    ForEach(0..<4, id: \.self) { b in
                        // Tight: the caption moves to the left of the knob when the column is wide enough.
                        if !captions && w >= knob + 30 {
                            HStack(spacing: 2) {
                                caption(b).frame(width: 14)
                                band(b, knob: knob, caption: false)
                            }
                            .padding(.trailing, 14)
                            .frame(height: slot)
                        } else {
                            band(b, knob: knob, caption: captions)
                                .frame(height: slot)
                        }
                    }
                }
                .frame(width: w, height: geo.size.height, alignment: .bottom)
                .opacity(eq.enabled ? 1 : 0.5)
            }
        }
    }

    /// Two-letter band caption; a click opens the EQ page.
    private func caption(_ b: Int) -> some View {
        let band = eq[keyPath: PEQ.bandKeys[b]]
        return Button { model.select(index, page: .eq) } label: {
            Text(Self.short[b]).font(Console.labelFont(9, weight: .bold)).tracking(0.5).foregroundStyle(Console.label)
                .lineLimit(1).fixedSize().frame(height: 9)
        }
        .buttonStyle(.plain).focusable(false)
        .help("\(PEQ.bandNames[b]) · \(band.type.label) \(Fmt.peqHz(band.frequency)) — bấm để mở trang EQ")
    }

    @ViewBuilder private func band(_ b: Int, knob: CGFloat, caption: Bool) -> some View {
        let key = PEQ.bandKeys[b]
        let band = eq[keyPath: key]
        let name = PEQ.bandNames[b]
        VStack(spacing: 0) {
            if caption { self.caption(b) }
            if band.usesGain {
                MiniKnob(id: "eq\(index).\(b)", value: $eq[dynamicMember: key].gainDb, range: PEQ.gainRange,
                         defaultValue: 0, step: 0.5, color: band.gainDb == 0 ? Console.off : Console.eq, size: knob,
                         help: "\(name) gain ±18 dB · \(band.type.label) \(Fmt.peqHz(band.frequency)). Nhấp đúp = 0 dB.")
                Text(Fmt.shortDb(band.gainDb))
                    .font(Console.monoFont(9)).foregroundStyle(Console.value)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(height: 10).padding(.top, -3)
            } else {
                Text(band.type.label)
                    .font(Console.labelFont(9, weight: .bold)).foregroundStyle(Console.eq)
                    .frame(width: knob, height: knob)
                    .background(RoundedRectangle(cornerRadius: 2).stroke(Console.eq.opacity(0.5)))
                Text(Fmt.peqHz(band.frequency))
                    .font(Console.monoFont(9)).foregroundStyle(Console.value)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(height: 10)
            }
        }
    }
}

/// Scribble strip: a solid block in the source-kind colour with the channel number and name in dark
/// text, and `PFL` / `CLIP` tags at the right. Double-click to rename (the name is part of the scene).
private struct ChannelName: View {
    let index: Int
    let color: Color
    var soloed = false
    /// MIC OFF: the colour block goes grey.
    var desaturated = false
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var engine = engine
        let name = engine.mixer.channels[index].name
        HStack(spacing: 5) {
            Text("\(index + 1)").font(Console.monoFont(11, weight: .semibold)).foregroundStyle(Console.keyText.opacity(0.7)).fixedSize()
            if model.renamingChannel == index {
                TextField("Tên kênh", text: Binding(get: { engine.mixer.channels[index].name },
                                                     set: { engine.mixer.channels[index].name = String($0.prefix(16)) }))
                    .textFieldStyle(.plain)
                    .font(Console.labelFont(15, weight: .bold))
                    .foregroundStyle(Console.keyText)
                    .focused($focused)
                    .onSubmit { model.renamingChannel = nil }
                    .onAppear { focused = true }
                    .onChange(of: focused) { if !focused, model.renamingChannel == index { model.renamingChannel = nil } }
            } else {
                Text(name.isEmpty ? "—" : name).font(Console.labelFont(16, weight: .bold)).tracking(0.8).textCase(.uppercase)
                    .foregroundStyle(Console.keyText).lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
            if soloed { ConsoleTag(text: "PFL", color: Console.solo) }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32)
        .background(ScribbleFace(color: color).saturation(desaturated ? 0.15 : 1))
        .overlay(alignment: .trailing) {
            // The clip flag is a live meter value (30 Hz, unobserved): a layer-backed tag polls it.
            if !Snapshot.isRendering {
                FastTag(text: "CLIP") { engine.live.channels[index].output.clipped }
                    .padding(.trailing, soloed ? 34 : 5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.renamingChannel = index }
        .help("CH \(index + 1) — nhấp đúp để đổi tên")
    }
}

/// Source picker: Off / interface input N (mono) / N–N+1 (stereo) / app (process tap).
struct SourceMenu: View {
    let index: Int
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        let src = engine.channelRouting[index].source
        ConsoleMenu {
            SourceMenuItems(index: index)
        } label: {
            ConsoleMenuLabel(text: src.isOff ? "Chọn nguồn…" : src.label)
        }
        .frame(maxWidth: .infinity)
        .help("Nguồn của CH \(index + 1): \(src.label). Đổi nguồn khi đang chạy sẽ khởi động lại âm thanh (~1 s).")
    }
}

/// Asks before removing. Narrow strips leave it out: the source menu has the same command.
struct RemoveChannelButton: View {
    static let minStripWidth: CGFloat = 124
    let index: Int
    @Environment(AppModel.self) private var model

    var body: some View {
        let enabled = model.canRemoveChannel(index)
        TinyToggle(title: "✕", lit: false, width: 20, height: 22) { model.channelPendingRemoval = index }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.4)
            .accessibilityLabel("Xoá kênh \(index + 1)")
            .help(enabled ? "Xoá CH \(index + 1) khỏi mixer" : "Dừng ghi âm trước khi xoá kênh")
    }
}

/// Simple mode: the genre EQ of a channel (sets the 4 band gains, remembered across launches).
struct GenreMenu: View {
    let index: Int
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        let current = GenreEQ.matching(engine.mixer.channels[index].eq)
        ConsoleMenu {
            ForEach(GenreEQ.all) { genre in
                Button((genre == current ? "✓ " : "") + genre.name) { model.applyGenre(genre, channel: index) }
            }
        } label: {
            ConsoleMenuLabel(text: current?.name ?? "Tuỳ chỉnh")
        }
        .frame(maxWidth: .infinity)
        .help("Chọn kiểu nhạc cho CH \(index + 1) — tự chỉnh 4 núm EQ bên dưới")
    }
}

/// The items of a channel's source menu (shared by the strip's menu and the collapsed slot).
struct SourceMenuItems: View {
    let index: Int
    var includeOff = true
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices

    var body: some View {
        let n = min(32, devices.selectedInput?.inputChannels ?? 0)
        if includeOff { item(.off, "Tắt") }
        Section(devices.selectedInput.map { "Interface: \($0.name)" + (engine.micEnabled ? "" : " (MIC OFF)") } ?? "Interface: chưa chọn (SETUP)") {
            if n == 0 { Text("Không có kênh vào") }
            ForEach(0..<n, id: \.self) { c in item(.interface(firstChannel: c, stereo: false), "In \(c + 1) (mono)") }
            if n >= 2 {
                Menu("Stereo (cặp kênh)") {
                    ForEach(Array(stride(from: 0, to: n - 1, by: 2)), id: \.self) { c in
                        item(.interface(firstChannel: c, stereo: true), "In \(c + 1)–\(c + 2) (stereo)")
                    }
                }
            }
        }
        Section("Âm thanh app") {
            item(.app(.allApps), "Tất cả app (trừ MuzicBox)")
            if model.audioApps.isEmpty { Text("Chưa có app nào phát âm thanh") }
            ForEach(model.audioApps) { a in
                item(.app(.app(bundleID: a.bundleID, name: a.name)), (a.isPlaying ? "▶︎ " : "") + a.name)
            }
        }
        if !engine.channelRouting[index].source.isOff {
            Divider()
            Button("Xoá kênh…", role: .destructive) { model.channelPendingRemoval = index }
                .disabled(!model.canRemoveChannel(index))
        }
    }

    private func item(_ s: ChannelSource, _ title: String) -> some View {
        let current = engine.channelRouting[index].source
        let selected = s == current || (s.isOff && current.isOff)
        return Button((selected ? "✓ " : "") + title) { model.setSource(s, channel: index) }
    }
}

/// Device menu of the MON / SUB strips: "Không dùng" or an output device other than the main one.
struct OutputDeviceMenu: View {
    let selected: String?
    let name: String?
    /// 28 pt label (editor pages) instead of the strips' 22 pt.
    var large = false
    let set: (String?) -> Void
    @Environment(DeviceManager.self) private var devices

    var body: some View {
        ConsoleMenu {
            Button((selected == nil ? "✓ " : "") + "Không dùng") { set(nil) }
            ForEach(devices.outputDevices.filter { $0.uid != devices.selectedOutputUID && !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }) { d in
                Button((selected == d.uid ? "✓ " : "") + d.name) { set(d.uid) }
            }
        } label: {
            ConsoleMenuLabel(text: name ?? "Không dùng", large: large)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Reverb / echo returns

/// One effect bus: on/off, the send sum, return level, mute, return meter. Editing on its page.
struct ReturnStrip: View {
    enum Bus { case reverb, echo }
    let bus: Bus
    var width: CGFloat = MixerLayout.returnBase
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.stripDensity) private var density

    var body: some View {
        @Bindable var engine = engine
        let reverb = bus == .reverb
        let page: MixerPage = reverb ? .reverb : .echo
        let color = reverb ? Console.reverb : Console.delay
        let r = engine.mixer.reverb, e = engine.mixer.echo
        let enabled = reverb ? r.enabled : e.enabled
        let muted = reverb ? r.returnMuted : e.returnMuted
        let db = reverb ? r.returnDb : e.returnDb
        let detail = reverb ? (r.preset?.label ?? "Tùy chỉnh") : String(format: "%.0f ms · fb %.0f%%", e.timeMs, e.feedbackPercent)
        let compact = density == .compact
        let simple = model.isSimple
        StripPanel(width: width, spacing: compact ? 4 : 6, highlight: model.page == page ? color : nil) {
            Scribble(title: reverb ? "REV" : "ECHO", subtitle: "RETURN", color: color).onTapGesture { model.page = page }
                .help(reverb ? "Bấm để mở trang REVERB" : "Bấm để mở trang ECHO")
            if !simple {
                LitButton(title: "ON", lit: enabled, color: color, height: 20) {
                    if reverb { engine.mixer.reverb.enabled.toggle() } else { engine.mixer.echo.enabled.toggle() }
                }
                .help((reverb ? "Reverb: " : "Echo: ") + detail)
                if !compact {
                    Text(detail).font(Console.monoFont(9)).foregroundStyle(Console.label).lineLimit(1).minimumScaleFactor(0.8)
                }
                HStack(spacing: 3) {
                    StripStyle.caption("SEND")
                    FastHBar(read: {
                        let m = reverb ? engine.live.buses.reverb : engine.live.buses.echo
                        return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
                    }, colors: StripStyle.meterColors(), height: 4)
                }
                .help(reverb ? "Tổng reverb send từ các kênh" : "Tổng echo send từ các kênh")
            }
            Spacer(minLength: 0)
            LitButton(title: "MUTE", lit: muted, color: Console.mute, height: 20) {
                if reverb { engine.mixer.reverb.returnMuted.toggle() } else { engine.mixer.echo.returnMuted.toggle() }
            }
            HStack(alignment: .bottom, spacing: 2) {
                Fader(id: reverb ? "revret" : "echoret", value: reverb ? $engine.mixer.reverb.returnDb : $engine.mixer.echo.returnDb,
                      taper: .channel, defaultValue: 0, color: color)
                FastVMeter(read: { reverb ? engine.live.buses.reverbReturn : engine.live.buses.echoReturn }, width: 8)
            }
            .frame(maxHeight: .infinity).frame(minHeight: StripStyle.faderMin(density))
            LCDReadout(text: Fmt.db(db) + " dB", muted: muted, fill: true)
            if !compact && !simple {
                let silent = !enabled && !muted
                StripStyle.masterStatus(silent ? (reverb ? "Reverb tắt" : "Echo tắt") : "RETURN → MAIN",
                                        color: silent ? Console.warn : Console.label)
            }
        }
    }
}

// MARK: - Monitor

/// MON master: the MON bus → its own device (headphones / wedge). Soloed channels replace the
/// sends (PFL).
struct MonitorStrip: View {
    var width: CGFloat = MixerLayout.masterBase
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(\.stripDensity) private var density

    var body: some View {
        @Bindable var engine = engine
        let soloed = engine.channelRouting.indices.filter { engine.channelRouting[$0].solo }
        let compact = density == .compact
        StripPanel(width: width, spacing: compact ? 4 : 6, highlight: model.page == .monitor ? Console.mon : nil) {
            Scribble(title: "MON", subtitle: "MONITOR · PFL", color: Console.mon)
                .onTapGesture { model.page = .monitor }
                .help("Bấm để mở trang MON")
            OutputDeviceMenu(selected: devices.selectedMonitorOutputUID, name: devices.selectedMonitorOutput?.name) { model.setMonitorDevice($0) }
                .help("Thiết bị monitor (tai nghe / loa kiểm âm) — khác loa chính và sub. Đổi khi đang chạy sẽ khởi động lại (~1 s).")
            if let s = engine.monitorStatus {
                Text(s).font(Console.labelFont(10)).foregroundStyle(Console.warn).lineLimit(compact ? 1 : 3).fixedSize(horizontal: false, vertical: true)
                    .help(s)
            }
            LitButton(title: soloed.isEmpty ? "PFL" : "PFL · \(soloed.count)", lit: !soloed.isEmpty, color: Console.solo, height: 20) {
                for i in soloed { engine.channelRouting[i].solo = false }
            }
            .help(soloed.isEmpty ? "Bấm SOLO trên kênh để nghe riêng kênh đó ở MON (trước fader)"
                                 : "Đang solo: " + soloed.map { "CH \($0 + 1)" }.joined(separator: ", ") + " — bấm để bỏ tất cả solo")
            HStack(spacing: 3) {
                StripStyle.caption("BUS")
                FastHBar(read: {
                    let m = engine.live.buses.mon
                    return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
                }, colors: StripStyle.meterColors(), height: 4)
            }
            .help("Bus MON trước level/mute")
            Spacer(minLength: 0)
            LitButton(title: "MUTE", lit: engine.monitorMuted, color: Console.mute, height: 20) { engine.monitorMuted.toggle() }
            HStack(alignment: .bottom, spacing: 2) {
                Fader(id: "mon", value: $engine.monitorLevelDb, taper: .channel, defaultValue: 0, color: Console.mon)
                FastVMeter(read: { engine.live.buses.monitor }, width: 8)
            }
            .frame(maxHeight: .infinity).frame(minHeight: StripStyle.faderMin(density))
            LCDReadout(text: Fmt.db(engine.monitorLevelDb) + " dB", muted: engine.monitorMuted, fill: true)
            if !compact {
                StripStyle.masterStatus(engine.monitorActive ? "đang phát" : (devices.selectedMonitorOutputUID == nil ? "chọn thiết bị ở trên" : "chưa chạy"))
            }
        }
        .opacity(engine.monitorActive || devices.selectedMonitorOutputUID == nil ? 1 : 0.8)
    }
}

// MARK: - Sub

/// Sub out: device, source (crossover from MAIN / SUB aux bus), ON, Ø, level fader + meter, mute.
struct SubStrip: View {
    var width: CGFloat = MixerLayout.masterBase
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(\.stripDensity) private var density

    var body: some View {
        @Bindable var engine = engine
        let on = engine.sub.enabled
        let compact = density == .compact
        let simple = model.isSimple
        StripPanel(width: width, spacing: compact ? 4 : 6, highlight: model.page == .sub ? Console.sub : nil) {
            Scribble(title: "SUB", subtitle: engine.sub.source == .crossover ? String(format: "X-OVER %.0f Hz", engine.sub.crossoverHz) : "AUX · SUB SEND",
                     color: Console.sub)
                .onTapGesture { model.page = .sub }
                .help("Bấm để mở trang SUB")
            OutputDeviceMenu(selected: devices.selectedSubOutputUID, name: devices.selectedSubOutput?.name) { model.setSubDevice($0) }
                .help("Thiết bị sub — khác loa chính. Đổi khi đang chạy sẽ khởi động lại (~1 s).")
            if let s = engine.subStatus {
                Text(s).font(Console.labelFont(10)).foregroundStyle(Console.warn).lineLimit(compact ? 1 : 3).fixedSize(horizontal: false, vertical: true)
                    .help(s)
            }
            if compact && !simple {
                HStack(spacing: 3) {
                    LitButton(title: on ? "ON" : "OFF", lit: on, color: Console.sub, height: 20) { engine.sub.enabled.toggle() }
                    LitButton(title: engine.sub.invert ? "Ø180" : "Ø0", lit: engine.sub.invert, color: Console.sub, height: 20) { engine.sub.invert.toggle() }
                        .help("Đảo pha sub")
                }
            } else {
                LitButton(title: on ? "ON" : "OFF", lit: on, color: Console.sub, height: 20) { engine.sub.enabled.toggle() }
            }
            if !simple {
                HStack(spacing: 3) {
                    LitButton(title: "X-OVER", lit: engine.sub.source == .crossover, color: Console.sub, height: 18) { engine.sub.source = .crossover }
                        .help(SubOutSettings.SubSource.crossover.label + " — sub nhận phần trầm của tổng MAIN")
                    LitButton(title: "AUX", lit: engine.sub.source == .aux, color: Console.sub, height: 18) { engine.sub.source = .aux }
                        .help(SubOutSettings.SubSource.aux.label + " — sub nhận tổng SUB send của các kênh")
                }
                if !compact {
                    LitButton(title: engine.sub.invert ? "Ø 180°" : "Ø 0°", lit: engine.sub.invert, color: Console.sub, height: 20) { engine.sub.invert.toggle() }
                        .help("Đảo pha sub")
                }
            }
            Spacer(minLength: 0)
            LitButton(title: "MUTE", lit: engine.sub.muted, color: Console.mute, height: 20) { engine.sub.muted.toggle() }
                .help("Mute riêng sub (loa chính vẫn chạy)")
            HStack(alignment: .bottom, spacing: 2) {
                Fader(id: "sub", value: $engine.sub.levelDb, taper: .channel, defaultValue: 0, color: Console.sub)
                FastVMeter(read: { engine.live.sub }, width: 8)
            }
            .frame(maxHeight: .infinity).frame(minHeight: StripStyle.faderMin(density))
            LCDReadout(text: Fmt.db(engine.sub.levelDb) + " dB", muted: engine.sub.muted, fill: true)
            if !compact {
                StripStyle.masterStatus(engine.subStatus == nil && engine.subActive ? "đang phát" : " ")
            }
        }
        .opacity(on && engine.subActive ? 1 : 0.75)
    }
}

// MARK: - Main

struct MainStrip: View {
    var width: CGFloat = MixerLayout.mainBase
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(\.stripDensity) private var density

    var body: some View {
        @Bindable var engine = engine
        let compact = density == .compact
        StripPanel(width: width, spacing: compact ? 4 : 6, highlight: model.page == .main || model.page == .mainEQ ? Console.main : nil) {
            Scribble(title: "MAIN", subtitle: "LOA · " + (devices.selectedOutput?.name ?? "—"), color: Console.main,
                     tag: engine.isMuted ? "MUTED" : nil)
                .onTapGesture { model.page = .main }
                .help("Bấm để mở trang MAIN")
            LitButton(title: "MAIN OUT", lit: engine.mainOutMuted, color: Console.mute, height: compact ? 20 : 24) { engine.mainOutMuted.toggle() }
                .help("Mute riêng loa chính (sub, monitor vẫn chạy)")
            if !model.isSimple {
                HStack(spacing: 3) {
                    LitButton(title: "MAIN EQ", lit: model.page == .mainEQ, color: Console.eq, height: 20) { model.page = .mainEQ }
                    LitButton(title: "LIMIT", lit: model.page == .main, color: Console.comp, height: 20) { model.page = .main }
                        .help("Limiter luôn bật — chỉnh attack/release ở trang MAIN")
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 3) {
                Fader(id: "main", value: $engine.masterVolumeDb, taper: .master, color: Console.main, cap: CGSize(width: 32, height: 40))
                FastVMeter(read: { engine.live.output }, width: 9)
                FastVMeter(read: { engine.live.output }, width: 9)
            }
            .frame(maxHeight: .infinity).frame(minHeight: compact ? 100 : 150)
            LCDReadout(text: String(format: "%.1f dB", engine.masterVolumeDb), muted: engine.isMuted, size: 19, fill: true)
            StripStyle.masterStatus(engine.isMuted ? "Space để mở tiếng" : " ")
        }
    }
}
