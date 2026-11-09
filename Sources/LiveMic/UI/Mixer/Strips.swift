import AppKit
import LiveMicCore
import SwiftUI

// The console row: 8 channel strips, then FX return, MON, SUB and MAIN.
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
        if src.usesInterface && !engine.micEnabled { return ("MIC OFF", .orange) }
        if let s = engine.channelStatus[i] { return (s, .orange) }
        if engine.isRunning && !engine.channelActive[i] { return ("Đang chờ…", Console.label) }
        if !engine.isRunning && !engine.isBusy { return ("Bấm START", Console.label) }
        return nil
    }

    static func meterColors() -> [Color] { [.green, .green, .yellow, .red] }
}

// MARK: - Console row

/// Channel strips (scrolling when they don't fit) | masters pinned at the right edge.
struct ConsoleRow: View {
    let layout: MixerLayout

    var body: some View {
        let s = MixerLayout.spacing
        HStack(alignment: .top, spacing: s) {
            HScroll {
                HStack(spacing: s) {
                    ForEach(0..<MixerSettings.channelCount, id: \.self) { ChannelStripView(index: $0, width: layout.channelWidth, knob: layout.channelKnob) }
                }
                .frame(height: layout.rowHeight)
            }
            .frame(width: layout.channelsViewport, height: layout.consoleHeight)
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 2).padding(.vertical, 20).padding(.horizontal, 2)
                .frame(width: MixerLayout.separatorWidth, height: layout.rowHeight)
            HStack(spacing: s) {
                FXReturnStrip(width: layout.masterWidth)
                MonitorStrip(width: layout.masterWidth)
                SubStrip(width: layout.masterWidth)
                MainStrip(width: layout.mainWidth)
            }
            .frame(height: layout.rowHeight)
        }
        .environment(\.stripDensity, layout.density)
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
        let panLabel = StripStyle.panLabel(route.source)
        StripPanel(width: width, spacing: 3, padding: MixerLayout.channelPadding, highlight: selected ? color : nil) {
            ChannelName(index: i, color: color)
            SourceMenu(index: i)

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
            }, colors: StripStyle.meterColors(), height: 4)
                .help("Mức vào (sau gain). Vạch trắng = đỉnh.")

            if density == .full {
                indicators(ch)
            }

            // Row 2: the three aux sends, each with its PRE switch (compact: the value lights up instead).
            grid {
                sendCell("MON", level: c.sends.monDb, pre: c.sends.monPre, color: Console.mon)
                sendCell("SUB", level: c.sends.subDb, pre: c.sends.subPre, color: Console.sub)
                sendCell("FX", level: c.sends.fxDb, pre: c.sends.fxPre, color: Console.fx)
            }

            HStack(spacing: 3) {
                LitButton(title: "MUTE", lit: route.muted, color: .red, height: 18) { engine.channelRouting[i].muted.toggle() }
                LitButton(title: "SOLO", lit: route.solo, color: .yellow, height: 18) { engine.channelRouting[i].solo.toggle() }
                    .help("Solo (PFL): MON chỉ nghe các kênh đang solo, trước fader. Loa chính không đổi.")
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
            HStack(spacing: 3) {
                Text(Fmt.db(route.faderDb)).font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(route.muted ? .red : Console.value)
                Spacer(minLength: 0)
                Text("GR").font(.system(size: 7, weight: .bold)).foregroundStyle(Console.label)
                FastHBar(read: { (CGFloat(min(1, max(0, -engine.live.channels[i].compressorReductionDb / 20))), nil) },
                         fromRight: true, colors: [Console.comp], height: 4)
                    .frame(width: 30)
                    .help("Compressor gain reduction (0…20 dB)")
            }
            statusLine
        }
        .opacity(route.source.isOff || micOff ? 0.55 : 1)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.select(i) })
    }

    @ViewBuilder private var statusLine: some View {
        let s = StripStyle.status(engine, index)
        let lines = density == .compact ? 1 : 2
        Text(s?.0 ?? " ")
            .font(.system(size: 8, weight: .medium))
            .foregroundStyle(s?.1 ?? Console.label)
            .lineLimit(lines).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: CGFloat(lines) * 10, maxHeight: CGFloat(lines) * 10, alignment: .top)
            .help(s?.0 ?? "")
    }

    // MARK: Knob grid

    /// Width of one knob-grid column (3 per strip).
    private var column: CGFloat { MixerLayout.knobColumn(width: width) }
    /// Ø / MAIN / PRE switches: the column, at most 34 pt.
    private var switchWidth: CGFloat { min(column - 2, 34) }
    /// Captions above the knobs (compact: in the tooltips only).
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
        Text(label).font(.system(size: 8, weight: .bold)).foregroundStyle(Console.label)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(height: 9)
    }

    private func valueText(_ value: String) -> some View {
        Text(value).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(Console.value)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(height: 12)
            .padding(.top, -3)
    }

    /// Aux send: caption, knob, value, PRE switch. Compact: no caption, and the value itself is the PRE
    /// switch (lit in the bus colour when PRE); PRE/POST is also on right-click.
    private func sendCell(_ label: String, level: Binding<Float>, pre: Binding<Bool>, color: Color) -> some View {
        let on = level.wrappedValue > -90
        let isPre = pre.wrappedValue
        let state = (isPre ? "PRE" : "POST") + " " + Fmt.shortDb(level.wrappedValue) + " dB"
        let preHelp = isPre ? "Trước fader (không theo fader kênh)" : "Sau fader (theo fader kênh)"
        return VStack(spacing: 0) {
            if showLabels { caption(label) }
            MiniKnob(id: "\(label)\(index)", value: level, range: -90...10, taper: .channel, defaultValue: -90,
                     color: on ? color : Console.off, size: knob,
                     help: showLabels ? "Gửi \(label) (−∞…+10 dB). Nhấp đúp = tắt."
                                      : "Gửi \(label): \(state). Nhấp đúp = tắt. Bấm số = PRE/POST.")
            if showLabels {
                valueText(Fmt.shortDb(level.wrappedValue))
                TinyToggle(title: "PRE", lit: isPre, color: color, width: switchWidth, height: 13) { pre.wrappedValue.toggle() }
                    .help(preHelp)
                    .padding(.top, 1)
            } else {
                Button { pre.wrappedValue.toggle() } label: {
                    Text(Fmt.shortDb(level.wrappedValue))
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isPre ? Color.black : Console.value)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(width: switchWidth, height: 12)
                        .background(RoundedRectangle(cornerRadius: 3).fill(isPre ? color : Color.clear))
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

    private static let short = ["LOW", "L-MID", "H-MID", "HIGH"]
    private static let header: CGFloat = 15
    /// Caption + value around each knob.
    private static let textRows: CGFloat = 8 + 10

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
                        band(b, knob: knob, caption: captions)
                            .frame(height: slot)
                    }
                }
                .frame(width: w, height: geo.size.height, alignment: .bottom)
                .opacity(eq.enabled ? 1 : 0.5)
            }
        }
    }

    @ViewBuilder private func band(_ b: Int, knob: CGFloat, caption: Bool) -> some View {
        let key = PEQ.bandKeys[b]
        let band = eq[keyPath: key]
        let name = PEQ.bandNames[b]
        VStack(spacing: 0) {
            if caption {
                Button { model.select(index, page: .eq) } label: {
                    Text(Self.short[b]).font(.system(size: 7, weight: .bold)).foregroundStyle(Console.label)
                        .lineLimit(1).minimumScaleFactor(0.7).frame(height: 8)
                }
                .buttonStyle(.plain).focusable(false)
                .help("\(name) · \(band.type.label) \(Fmt.peqHz(band.frequency)) — bấm để mở trang EQ")
            }
            if band.usesGain {
                MiniKnob(id: "eq\(index).\(b)", value: $eq[dynamicMember: key].gainDb, range: PEQ.gainRange,
                         defaultValue: 0, step: 0.5, color: band.gainDb == 0 ? Console.off : Console.eq, size: knob,
                         help: "\(name) gain ±18 dB · \(band.type.label) \(Fmt.peqHz(band.frequency)). Nhấp đúp = 0 dB.")
                Text(Fmt.shortDb(band.gainDb))
                    .font(.system(size: 9, weight: .semibold).monospacedDigit()).foregroundStyle(Console.value)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(height: 10).padding(.top, -3)
            } else {
                Text(band.type.label)
                    .font(.system(size: 8, weight: .heavy)).foregroundStyle(Console.eq)
                    .frame(width: knob, height: knob)
                    .background(RoundedRectangle(cornerRadius: 3).stroke(Console.eq.opacity(0.5)))
                Text(Fmt.peqHz(band.frequency))
                    .font(.system(size: 9, weight: .semibold).monospacedDigit()).foregroundStyle(Console.value)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(height: 10)
            }
        }
    }
}

/// Scribble strip: channel number + name; double-click to rename (the name is part of the scene).
private struct ChannelName: View {
    let index: Int
    let color: Color
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var engine = engine
        let name = engine.mixer.channels[index].name
        VStack(spacing: 0) {
            Text("CH \(index + 1)").font(.system(size: 9, weight: .heavy)).foregroundStyle(.black.opacity(0.6))
            if model.renamingChannel == index {
                TextField("Tên kênh", text: Binding(get: { engine.mixer.channels[index].name },
                                                     set: { engine.mixer.channels[index].name = String($0.prefix(16)) }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .heavy))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.black)
                    .focused($focused)
                    .onSubmit { model.renamingChannel = nil }
                    .onAppear { focused = true }
                    .onChange(of: focused) { if !focused, model.renamingChannel == index { model.renamingChannel = nil } }
            } else {
                Text(name.isEmpty ? "—" : name).font(.system(size: 12, weight: .heavy)).foregroundStyle(.black)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
        }
        .padding(.horizontal, 3)
        .frame(maxWidth: .infinity, minHeight: 32)
        .background(RoundedRectangle(cornerRadius: 4).fill(color))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.renamingChannel = index }
        .help("CH \(index + 1) — nhấp đúp để đổi tên")
    }
}

/// Source picker: Off / interface input N (mono) / N–N+1 (stereo) / app (process tap).
struct SourceMenu: View {
    let index: Int
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices

    var body: some View {
        let src = engine.channelRouting[index].source
        let n = min(32, devices.selectedInput?.inputChannels ?? 0)
        Menu {
            item(.off, "Tắt")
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
        } label: {
            Text(src.isOff ? "Chọn nguồn…" : src.label).font(.system(size: 10, weight: .semibold)).lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .frame(maxWidth: .infinity, minHeight: 18)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.35)))
        .help("Nguồn của CH \(index + 1): \(src.label). Đổi nguồn khi đang chạy sẽ khởi động lại âm thanh (~1 s).")
    }

    private func item(_ s: ChannelSource, _ title: String) -> some View {
        let current = engine.channelRouting[index].source
        let selected = s == current || (s.isOff && current.isOff)
        return Button((selected ? "✓ " : "") + title) { model.setSource(s, channel: index) }
    }
}

// MARK: - FX return

/// The shared FX bus: delay/reverb on-off, return level, mute, return meter. Editing on the FX page.
struct FXReturnStrip: View {
    var width: CGFloat = MixerLayout.masterBase
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.stripDensity) private var density

    var body: some View {
        @Bindable var engine = engine
        let fx = engine.mixer.fx
        let compact = density == .compact
        StripPanel(width: width, spacing: compact ? 4 : 6, highlight: model.page == .fx ? Console.fx : nil) {
            Scribble(title: "FX", subtitle: "DELAY → REVERB", color: Console.fx).onTapGesture { model.page = .fx }
            LitButton(title: "DELAY", lit: fx.delay.enabled, color: Console.delay, height: 20) { engine.mixer.fx.delay.enabled.toggle() }
                .help(String(format: "Delay %.0f ms · feedback %.0f%%", fx.delay.timeMs, fx.delay.feedbackPercent))
            if !compact {
                Text(String(format: "%.0f ms · fb %.0f%%", fx.delay.timeMs, fx.delay.feedbackPercent))
                    .font(.system(size: 8).monospacedDigit()).foregroundStyle(Console.label).lineLimit(1)
            }
            LitButton(title: "REVERB", lit: fx.reverb.enabled, color: Console.reverb, height: 20) { engine.mixer.fx.reverb.enabled.toggle() }
                .help("Reverb: " + fx.reverb.preset.label)
            if !compact {
                Text(fx.reverb.preset.label).font(.system(size: 8)).foregroundStyle(Console.label).lineLimit(1)
            }
            HStack(spacing: 3) {
                Text("SEND").font(.system(size: 7, weight: .bold)).foregroundStyle(Console.label)
                FastHBar(read: {
                    let m = engine.live.buses.fx
                    return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
                }, colors: StripStyle.meterColors(), height: 4)
            }
            .help("Tổng FX send từ các kênh (vào delay/reverb)")
            if !compact {
                LitButton(title: "EDIT", lit: model.page == .fx, color: Console.fx, height: 20) { model.page = .fx }
            }
            Spacer(minLength: 0)
            LitButton(title: "MUTE", lit: fx.returnMuted, color: .red, height: 20) { engine.mixer.fx.returnMuted.toggle() }
            HStack(alignment: .bottom, spacing: 2) {
                Fader(id: "fxret", value: $engine.mixer.fx.returnDb, taper: .channel, defaultValue: 0, color: Console.fx)
                FastVMeter(read: { engine.live.buses.fxReturn }, width: 8)
            }
            .frame(maxHeight: .infinity).frame(minHeight: StripStyle.faderMin(density))
            Text(Fmt.db(fx.returnDb) + " dB").font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(fx.returnMuted ? .red : Console.value)
            if !compact {
                Text(fx.returnsSilence && !fx.returnMuted ? "Delay & reverb tắt" : "RETURN → MAIN")
                    .font(.system(size: 8)).foregroundStyle(fx.returnsSilence && !fx.returnMuted ? .orange : Console.label)
                    .lineLimit(1)
                    .frame(minHeight: 20, alignment: .top)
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
            Scribble(title: "MON", subtitle: devices.selectedMonitorOutput?.name ?? "chưa chọn", color: Console.mon)
                .onTapGesture { model.page = .monitor }
            MonitorDevicePicker().labelsHidden().controlSize(.mini)
            if let s = engine.monitorStatus {
                Text(s).font(.system(size: 8)).foregroundStyle(.orange).lineLimit(compact ? 1 : 3).fixedSize(horizontal: false, vertical: true)
                    .help(s)
            }
            LitButton(title: soloed.isEmpty ? "PFL" : "PFL · \(soloed.count)", lit: !soloed.isEmpty, color: .yellow, height: 20) {
                for i in soloed { engine.channelRouting[i].solo = false }
            }
            .help(soloed.isEmpty ? "Bấm SOLO trên kênh để nghe riêng kênh đó ở MON (trước fader)"
                                 : "Đang solo: " + soloed.map { "CH \($0 + 1)" }.joined(separator: ", ") + " — bấm để bỏ tất cả solo")
            HStack(spacing: 3) {
                Text("BUS").font(.system(size: 7, weight: .bold)).foregroundStyle(Console.label)
                FastHBar(read: {
                    let m = engine.live.buses.mon
                    return (Fmt.meterFraction(m.rmsDb), Fmt.meterFraction(m.peakDb))
                }, colors: StripStyle.meterColors(), height: 4)
            }
            .help("Bus MON trước level/mute")
            if !compact {
                LitButton(title: "EDIT", lit: model.page == .monitor, color: Console.mon, height: 20) { model.page = .monitor }
            }
            Spacer(minLength: 0)
            LitButton(title: "MUTE", lit: engine.monitorMuted, color: .red, height: 20) { engine.monitorMuted.toggle() }
            HStack(alignment: .bottom, spacing: 2) {
                Fader(id: "mon", value: $engine.monitorLevelDb, taper: .channel, defaultValue: 0, color: Console.mon)
                FastVMeter(read: { engine.live.buses.monitor }, width: 8)
            }
            .frame(maxHeight: .infinity).frame(minHeight: StripStyle.faderMin(density))
            Text(Fmt.db(engine.monitorLevelDb) + " dB").font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(engine.monitorMuted ? .red : Console.value)
            if !compact {
                Text(engine.monitorActive ? "đang phát" : (devices.selectedMonitorOutputUID == nil ? "chọn thiết bị ở trên" : "chưa chạy"))
                    .font(.system(size: 8)).foregroundStyle(Console.label).lineLimit(1).frame(minHeight: 20, alignment: .top)
            }
        }
        .opacity(engine.monitorActive || devices.selectedMonitorOutputUID == nil ? 1 : 0.8)
    }
}

struct MonitorDevicePicker: View {
    @Environment(AppModel.self) private var model
    @Environment(DeviceManager.self) private var devices

    var body: some View {
        Picker("Monitor", selection: Binding(get: { devices.selectedMonitorOutputUID ?? "" },
                                             set: { model.setMonitorDevice($0.isEmpty ? nil : $0) })) {
            Text("Không dùng").tag("")
            ForEach(devices.outputDevices.filter { $0.uid != devices.selectedOutputUID && !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }) {
                Text($0.name).tag($0.uid)
            }
        }
        .help("Thiết bị monitor (tai nghe / loa kiểm âm) — khác loa chính và sub. Đổi khi đang chạy sẽ khởi động lại (~1 s).")
    }
}

struct SubDevicePicker: View {
    @Environment(AppModel.self) private var model
    @Environment(DeviceManager.self) private var devices

    var body: some View {
        Picker("Sub", selection: Binding(get: { devices.selectedSubOutputUID ?? "" },
                                         set: { model.setSubDevice($0.isEmpty ? nil : $0) })) {
            Text("Không dùng").tag("")
            ForEach(devices.outputDevices.filter { $0.uid != devices.selectedOutputUID && !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }) {
                Text($0.name).tag($0.uid)
            }
        }
        .help("Thiết bị sub — khác loa chính. Đổi khi đang chạy sẽ khởi động lại (~1 s).")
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
        StripPanel(width: width, spacing: compact ? 4 : 6, highlight: model.page == .sub ? Console.sub : nil) {
            Scribble(title: "SUB", subtitle: devices.selectedSubOutput?.name ?? "chưa chọn", color: Console.sub)
                .onTapGesture { model.page = .sub }
            SubDevicePicker().labelsHidden().controlSize(.mini)
            if let s = engine.subStatus {
                Text(s).font(.system(size: 8)).foregroundStyle(.orange).lineLimit(compact ? 1 : 3).fixedSize(horizontal: false, vertical: true)
                    .help(s)
            }
            if compact {
                HStack(spacing: 3) {
                    LitButton(title: on ? "ON" : "OFF", lit: on, color: Console.sub, height: 20) { engine.sub.enabled.toggle() }
                    LitButton(title: engine.sub.invert ? "Ø180" : "Ø0", lit: engine.sub.invert, color: Console.sub, height: 20) { engine.sub.invert.toggle() }
                        .help("Đảo pha sub")
                }
            } else {
                LitButton(title: on ? "ON" : "OFF", lit: on, color: Console.sub, height: 20) { engine.sub.enabled.toggle() }
            }
            HStack(spacing: 3) {
                LitButton(title: "X-OVER", lit: engine.sub.source == .crossover, color: Console.sub, height: 18) { engine.sub.source = .crossover }
                    .help(SubOutSettings.SubSource.crossover.label + " — sub nhận phần trầm của tổng MAIN")
                LitButton(title: "AUX", lit: engine.sub.source == .aux, color: Console.sub, height: 18) { engine.sub.source = .aux }
                    .help(SubOutSettings.SubSource.aux.label + " — sub nhận tổng SUB send của các kênh")
            }
            if !compact {
                Text(engine.sub.source == .crossover ? String(format: "X-OVER %.0f Hz", engine.sub.crossoverHz) : "SUB send của kênh")
                    .font(.system(size: 8, weight: .semibold).monospacedDigit()).foregroundStyle(Console.label).lineLimit(1)
                LitButton(title: engine.sub.invert ? "Ø 180°" : "Ø 0°", lit: engine.sub.invert, color: Console.sub, height: 20) { engine.sub.invert.toggle() }
                LitButton(title: "EDIT", lit: model.page == .sub, color: Console.sub, height: 20) { model.page = .sub }
            }
            Spacer(minLength: 0)
            LitButton(title: "MUTE", lit: engine.sub.muted, color: .red, height: 20) { engine.sub.muted.toggle() }
            HStack(alignment: .bottom, spacing: 2) {
                Fader(id: "sub", value: $engine.sub.levelDb, taper: .channel, defaultValue: 0, color: Console.sub)
                FastVMeter(read: { engine.live.sub }, width: 8)
            }
            .frame(maxHeight: .infinity).frame(minHeight: StripStyle.faderMin(density))
            Text(Fmt.db(engine.sub.levelDb) + " dB").font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(engine.sub.muted ? .red : Console.value)
        }
        .opacity(on && engine.subActive ? 1 : 0.75)
    }
}

// MARK: - Main

struct MainStrip: View {
    var width: CGFloat = MixerLayout.mainBase
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(\.stripDensity) private var density

    var body: some View {
        @Bindable var engine = engine
        let compact = density == .compact
        StripPanel(width: width, spacing: compact ? 4 : 6, highlight: model.page == .main || model.page == .mainEQ ? Console.main : nil) {
            Scribble(title: "MAIN", subtitle: "LOA", color: Console.main).onTapGesture { model.page = .main }
            LitButton(title: engine.isMuted ? "MUTED ALL (Space)" : "MUTE ALL (Space)", lit: engine.isMuted, color: .red, height: compact ? 24 : 32) {
                engine.toggleMute()
            }
            .help("Tắt tất cả: loa chính, sub và monitor")
            HStack(spacing: 3) {
                LitButton(title: "MAIN OUT", lit: engine.mainOutMuted, color: .red, height: 20) { engine.mainOutMuted.toggle() }
                    .help("Mute riêng loa chính (sub, monitor vẫn chạy)")
                LitButton(title: "SUB OUT", lit: engine.sub.muted, color: .red, height: 20) { engine.sub.muted.toggle() }
                    .help("Mute riêng sub (loa chính vẫn chạy)")
            }
            LitButton(title: "PANIC (Esc)", lit: false, color: .red, height: 20) { engine.panicMute() }
                .help("Mute ngay lập tức")
            HStack(spacing: 3) {
                LitButton(title: "LIMIT", lit: model.page == .main, color: Console.main, height: 20) { model.page = .main }
                    .help("Limiter luôn bật — chỉnh attack/release ở trang MAIN")
                LitButton(title: "MAIN EQ", lit: model.page == .mainEQ, color: Console.main, height: 20) { model.page = .mainEQ }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 3) {
                Fader(id: "main", value: $engine.masterVolumeDb, taper: .master, color: Console.main)
                FastVMeter(read: { engine.live.output }, width: 9)
                FastVMeter(read: { engine.live.output }, width: 9)
            }
            .frame(maxHeight: .infinity).frame(minHeight: compact ? 100 : 150)
            Text(String(format: "%.1f dB", engine.masterVolumeDb)).font(.system(size: 13, weight: .bold).monospacedDigit())
                .foregroundStyle(engine.isMuted ? .orange : Console.value)
        }
    }
}
