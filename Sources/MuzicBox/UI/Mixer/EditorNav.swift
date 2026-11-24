import AppKit
import MuzicBoxCore
import SwiftUI

// Navigation of the editor ("màn hình"): the header row (context selector, channel chips, title)
// and the signal-chain bar. `AppModel.page` stays the source of truth; the context is derived from it.

// MARK: - Header

/// 40 pt row at the top of the editor. Mixer contexts: `KÊNH · FX · MON · SUB · MAIN`, the channel
/// chips (channel context), then the title and a secondary line. System pages: the title, the
/// THIẾT LẬP tabs and a `Về mixer` key.
struct EditorHeader: View {
    static let height: CGFloat = 40
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices

    var body: some View {
        let context = model.page.context
        HStack(spacing: 10) {
            if context == .system {
                system
            } else {
                SegmentedKeys(items: MixerContext.mixer.map { ($0.title, $0) },
                              selection: Binding(get: { context }, set: { model.open($0) }))
                    .fixedSize()
                if context == .channel {
                    channelChips
                    channelTitle
                } else {
                    busTitle(context)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(Console.stripSelected)
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Console.edge).frame(height: 1) }
    }

    // MARK: Channel context

    /// Chips 1…8: lit in the source colour when selected, underlined in it otherwise, dim without a source.
    private var channelChips: some View {
        HStack(spacing: 3) {
            ForEach(0..<MixerSettings.channelCount, id: \.self) { c in
                let source = engine.channelRouting[c].source
                let color = StripStyle.color(source)
                let selected = c == model.selectedChannel
                Button { model.select(c) } label: {
                    Text("\(c + 1)").font(Console.monoFont(11, weight: .semibold))
                        .foregroundStyle(selected ? Console.keyText : source.isOff ? Console.disabled : Console.value)
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 2).fill(selected ? color : source.isOff ? Console.strip : Console.s3))
                        .overlay(alignment: .bottom) {
                            if !selected && !source.isOff { Rectangle().fill(color).frame(height: 2).padding(.horizontal, 1).padding(.bottom, 1) }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.edge, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)
                .help("CH \(c + 1) · \(engine.mixer.channels[c].name)" + (source.isOff ? " — chưa chọn nguồn" : " — \(source.label)"))
            }
        }
        .fixedSize()
    }

    @ViewBuilder private var channelTitle: some View {
        let i = model.selectedChannel
        let source = engine.channelRouting[i].source
        title("CH \(i + 1) · \(engine.mixer.channels[i].name)")
        if source.isOff {
            secondary("chưa chọn nguồn")
        } else if let status = StripStyle.status(engine, i) {
            (Text(source.label + " · ").foregroundStyle(Console.label) + Text(status.0).foregroundStyle(status.1))
                .font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
        } else {
            secondary(source.label + (engine.isRunning ? " · đang phát" : ""))
        }
    }

    // MARK: Bus contexts

    @ViewBuilder private func busTitle(_ context: MixerContext) -> some View {
        switch context {
        case .fx:
            title("FX")
            secondary("Reverb · Echo → Return → MAIN")
        case .monitor:
            title("MONITOR")
            secondary("Bus MON → thiết bị monitor")
        case .sub:
            title("SUB OUT")
            secondary(engine.sub.source.label)
        default:
            title("MAIN")
            secondary("Tổng → loa")
        }
    }

    // MARK: System pages

    @ViewBuilder private var system: some View {
        if model.page == .presets {
            title("SCENE")
            if model.presetModified {
                Circle().fill(Console.warn).frame(width: 7, height: 7).help("Scene đã sửa (chưa lưu)")
            }
        } else {
            title("THIẾT LẬP")
            SegmentedKeys(items: [("Thiết bị & kết nối", MixerPage.setup), ("Ghi âm", MixerPage.record), ("Chẩn đoán", MixerPage.debug)],
                          selection: Binding(get: { model.page }, set: { model.page = $0 }))
                .fixedSize()
        }
        Spacer(minLength: 0)
        ConsoleKey("Về mixer") { model.backToMixer() }
            .help("Quay lại trang mixer đang dùng trước đó")
    }

    private func title(_ text: String) -> some View {
        Text(text).font(Console.labelFont(15, weight: .bold)).tracking(1.5).textCase(.uppercase)
            .foregroundStyle(Console.value).lineLimit(1).fixedSize().layoutPriority(1)
    }

    private func secondary(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(Console.label).lineLimit(1).truncationMode(.tail)
    }
}

// MARK: - Signal chain

/// One block of the signal-chain bar.
struct ChainBlock: Identifiable {
    let id: String
    let name: String
    let readout: String
    var color: Color = Console.label
    /// The bypass LED: nil = no LED (end caps, level stages).
    var enabled: Bool?
    /// Toggles the block; nil with an LED = an indicator only (always on, or a state like PFL).
    var toggle: (() -> Void)?
    /// Why the block cannot be turned on right now (the 2-channel limit of CHỐNG HÚ / TUNE).
    var locked: String?
    /// The page the block opens; nil = a plain label.
    var page: MixerPage?
}

/// 46 pt bar under the header (mixer contexts): the blocks of the context in signal order. The LED
/// bypasses a block without leaving the page; the rest of the block opens its page.
struct SignalChainBar: View {
    static let height: CGFloat = 46
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine
    @Environment(DeviceManager.self) private var devices
    @Environment(\.editorWidth) private var width

    var body: some View {
        let blocks = self.blocks
        // Nine channel blocks do not fit a 900 pt window at full padding.
        let compact = width < 1060
        HStack(spacing: compact ? 1 : 4) {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { n, block in
                if n > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Console.disabled).frame(width: compact ? 8 : 12)
                }
                ChainBlockView(block: block, selected: block.page == model.page, compact: compact) {
                    if let page = block.page { model.page = page }
                }
                // The last block (destination) gives way first when the bar is tight.
                .layoutPriority(n == blocks.count - 1 ? 0 : 1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, compact ? 6 : 10)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(Console.strip)
        .clipped()
        .overlay(alignment: .bottom) { Rectangle().fill(Console.edge).frame(height: 1) }
    }

    private var blocks: [ChainBlock] {
        switch model.page.context {
        case .channel: return channelBlocks
        case .fx: return fxBlocks
        case .monitor: return monitorBlocks
        case .sub: return subBlocks
        case .main: return mainBlocks
        case .system: return []
        }
    }

    private var channelBlocks: [ChainBlock] {
        let i = model.selectedChannel
        let ch = engine.mixer.channels[i]
        let source = engine.channelRouting[i].source
        let engine = engine
        func set(_ path: WritableKeyPath<ChannelSettings, Bool>) -> () -> Void {
            { engine.mixer.channels[i][keyPath: path].toggle() }
        }
        // The same rule and message as the pages' own switches: at most 2 channels each.
        let fbLocked = limitReason(engine, channel: i, users: engine.mixer.feedbackChannels,
                                   max: MixerSettings.maxFeedbackChannels, what: "Chống hú")
        let tuneLocked = limitReason(engine, channel: i, users: engine.mixer.tuneChannels,
                                     max: MixerSettings.maxTuneChannels, what: "Autotune")
        let notches = engine.isRunning && ch.feedback.enabled ? engine.channelNotches[i].count : ch.notches.count
        var outs: [String] = []
        if ch.sends.main { outs.append("MAIN") }
        if ch.sends.monDb > -90 { outs.append("MON") }
        if ch.sends.subDb > -90 { outs.append("SUB") }
        if ch.sends.revDb > -90 { outs.append("REV") }
        if ch.sends.echoDb > -90 { outs.append("ECHO") }
        return [
            ChainBlock(id: "source", name: "NGUỒN", readout: source.isOff ? "chưa chọn" : source.label),
            ChainBlock(id: "hpf", name: "HPF", readout: String(format: "%.0f Hz", ch.highPass.frequency), color: Console.hpf,
                       enabled: ch.highPass.enabled, toggle: set(\.highPass.enabled), page: .input),
            ChainBlock(id: "gate", name: "GATE", readout: String(format: "%.0f dB", ch.gate.thresholdDb), color: Console.gate,
                       enabled: ch.gate.enabled, toggle: set(\.gate.enabled), page: .input),
            ChainBlock(id: "preamp", name: "PRE COMP",
                       readout: String(format: "%@ %.0f %%", ch.preampComp.fast ? "FAST" : "OPTO", ch.preampComp.amountPercent),
                       color: Console.preamp, enabled: ch.preampComp.enabled, toggle: set(\.preampComp.enabled), page: .preamp),
            ChainBlock(id: "feedback", name: "CHỐNG HÚ", readout: "\(notches) notch", color: Console.feedback,
                       enabled: ch.feedback.enabled, toggle: { engine.mixer.setFeedback(!ch.feedback.enabled, channel: i) },
                       locked: fbLocked, page: .feedback),
            ChainBlock(id: "tune", name: "TUNE",
                       readout: ch.autotune.enabled
                           ? (ch.autotune.autoKey ? "AUTO " : "") + TuneScale.noteNames[min(11, max(0, ch.autotune.key))] + " " + Self.short(ch.autotune.scale)
                           : "tắt",
                       color: Console.tune, enabled: ch.autotune.enabled,
                       toggle: { engine.mixer.setAutotune(!ch.autotune.enabled, channel: i) }, locked: tuneLocked, page: .tune),
            ChainBlock(id: "eq", name: "EQ", readout: "4 band", color: Console.eq,
                       enabled: ch.eq.enabled, toggle: set(\.eq.enabled), page: .eq),
            ChainBlock(id: "comp", name: "COMP", readout: String(format: "%.1f : 1", ch.compressor.ratio), color: Console.comp,
                       enabled: ch.compressor.enabled, toggle: set(\.compressor.enabled), page: .comp),
            ChainBlock(id: "fader", name: "FADER", readout: outs.isEmpty ? "—" : outs.joined(separator: " · ")),
        ]
    }

    /// "Trưởng (major)" → "trưởng".
    private static func short(_ scale: TuneScale) -> String {
        let label = scale.label
        return (label.firstIndex(of: "(").map { String(label[..<$0]) } ?? label).trimmingCharacters(in: .whitespaces).lowercased()
    }

    private var fxBlocks: [ChainBlock] {
        let r = engine.mixer.reverb, e = engine.mixer.echo
        let engine = engine
        func level(_ muted: Bool, _ db: Float) -> String { muted ? "MUTE" : Fmt.db(db) + " dB" }
        return [
            ChainBlock(id: "reverb", name: "REVERB", readout: r.preset?.label ?? "Tùy chỉnh", color: Console.reverb,
                       enabled: r.enabled, toggle: { engine.mixer.reverb.enabled.toggle() }, page: .reverb),
            ChainBlock(id: "revReturn", name: "REV RETURN", readout: level(r.returnMuted, r.returnDb), color: Console.reverb, page: .reverb),
            ChainBlock(id: "echo", name: "ECHO", readout: String(format: "%.0f ms · fb %.0f %%", e.timeMs, e.feedbackPercent),
                       color: Console.delay, enabled: e.enabled, toggle: { engine.mixer.echo.enabled.toggle() }, page: .echo),
            ChainBlock(id: "echoReturn", name: "ECHO RETURN", readout: level(e.returnMuted, e.returnDb), color: Console.delay, page: .echo),
            ChainBlock(id: "main", name: "MAIN", readout: "vào tổng"),
        ]
    }

    private var monitorBlocks: [ChainBlock] {
        let soloed = engine.channelRouting.indices.filter { engine.channelRouting[$0].solo }
        return [
            ChainBlock(id: "send", name: "MON SEND", readout: "\(MixerSettings.channelCount) kênh"),
            ChainBlock(id: "pfl", name: "PFL", readout: soloed.isEmpty ? "không solo" : soloed.map { "CH \($0 + 1)" }.joined(separator: ", "),
                       color: Console.solo, enabled: !soloed.isEmpty, page: .monitor),
            ChainBlock(id: "master", name: "MON MASTER", readout: engine.monitorMuted ? "MUTE" : Fmt.db(engine.monitorLevelDb) + " dB",
                       color: Console.mon, page: .monitor),
            ChainBlock(id: "device", name: "THIẾT BỊ", readout: devices.selectedMonitorOutput?.name ?? "chưa chọn"),
        ]
    }

    private var subBlocks: [ChainBlock] {
        let s = engine.sub
        let engine = engine
        return [
            s.source == .crossover ? ChainBlock(id: "source", name: "MAIN", readout: "sau master")
                                   : ChainBlock(id: "source", name: "SUB SEND", readout: "\(MixerSettings.channelCount) kênh"),
            ChainBlock(id: "subsonic", name: "SUBSONIC", readout: String(format: "%.0f Hz", s.subsonicHz), color: Console.sub,
                       enabled: s.subsonicOn, toggle: { engine.sub.subsonicOn.toggle() }, page: .sub),
            ChainBlock(id: "xover", name: "X-OVER", readout: String(format: "%.0f Hz", s.crossoverHz), color: Console.sub, page: .sub),
            ChainBlock(id: "eq", name: "EQ", readout: "2 band", color: Console.sub, page: .sub),
            ChainBlock(id: "phase", name: "Ø · DELAY", readout: String(format: "%@ · %.1f ms", s.invert ? "180°" : "0°", s.delayMs),
                       color: Console.sub, page: .sub),
            ChainBlock(id: "level", name: "LEVEL", readout: s.muted ? "MUTE" : Fmt.db(s.levelDb) + " dB", color: Console.sub,
                       enabled: s.enabled, toggle: { engine.sub.enabled.toggle() }, page: .sub),
            ChainBlock(id: "device", name: "THIẾT BỊ", readout: devices.selectedSubOutput?.name ?? "chưa chọn"),
        ]
    }

    private var mainBlocks: [ChainBlock] {
        let engine = engine
        return [
            ChainBlock(id: "sum", name: "KÊNH + FX", readout: "tổng stereo"),
            ChainBlock(id: "eq", name: "MAIN EQ", readout: "4 band", color: Console.eq,
                       enabled: engine.mainEQ.enabled, toggle: { engine.mainEQ.enabled.toggle() }, page: .mainEQ),
            ChainBlock(id: "limiter", name: "LIMITER", readout: "luôn bật", color: Console.comp, enabled: true, page: .main),
            ChainBlock(id: "master", name: "MASTER", readout: String(format: "%.1f dB", engine.masterVolumeDb)),
            ChainBlock(id: "out", name: "LOA", readout: devices.selectedOutput?.name ?? "chưa chọn"),
        ]
    }
}

/// A chain block: [LED] NAME over a mono readout. Selected = `s3` with a 3 pt underline in the
/// section colour. Blocks without a page are plain labels.
private struct ChainBlockView: View {
    let block: ChainBlock
    let selected: Bool
    let compact: Bool
    let open: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 2)
        HStack(spacing: compact ? 4 : 7) {
            if let on = block.enabled { led(on) }
            if block.page != nil {
                Button(action: open) { label.contentShape(Rectangle()) }
                    .buttonStyle(.plain).focusable(false)
            } else {
                label
            }
        }
        .padding(.leading, block.enabled == nil ? (compact ? 5 : 9) : (compact ? 2 : 4))
        .padding(.trailing, compact ? 5 : 9)
        .frame(height: 36)
        .background(shape.fill(selected ? Console.s3 : Color.clear))
        .overlay(alignment: .bottom) {
            if selected { Rectangle().fill(block.color).frame(height: 3).padding(.horizontal, 1).padding(.bottom, 1) }
        }
        .overlay(shape.strokeBorder(selected ? Console.edge : Color.clear, lineWidth: 1))
        .clipShape(shape)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(block.name).font(Console.labelFont(compact ? 12 : 13, weight: .bold)).tracking(compact ? 0.6 : 1.1)
                .foregroundStyle(block.page == nil ? Console.label : selected ? Console.value : Console.text2)
                .lineLimit(1).fixedSize()
            Text(block.readout).font(Console.monoFont(10)).foregroundStyle(Console.text2)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: block.page == nil ? 170 : nil, alignment: .leading)
        }
        .frame(height: 36)
    }

    /// The bypass LED (a 20 pt wide click target).
    @ViewBuilder private func led(_ on: Bool) -> some View {
        let lockedOff = block.locked != nil && !on
        let dot = Circle()
            .fill(on ? block.color : Console.well)
            .overlay(Circle().strokeBorder(on ? Color.white.opacity(0.35) : Console.s4, lineWidth: 1))
            .shadow(color: on ? block.color.opacity(0.8) : .clear, radius: 3)
            .frame(width: 9, height: 9)
            .frame(width: compact ? 16 : 20, height: 36)
            .contentShape(Rectangle())
        if let toggle = block.toggle {
            Button(action: toggle) { dot }
                .buttonStyle(.plain).focusable(false)
                .disabled(lockedOff)
                .opacity(lockedOff ? 0.4 : 1)
                .help(lockedOff ? block.locked ?? "" : (on ? "Đang bật — bấm để bypass" : "Đang bypass — bấm để bật"))
        } else {
            dot
        }
    }
}
