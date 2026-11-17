import AppKit
import MuzicBoxCore
import SwiftUI

// Responsive layout of the mixer window. Everything is computed from the size of the area under the
// top bar (one GeometryReader in `MixerView`), so a resize only changes frames: strips keep their
// identity and the Core Animation meters are never re-created.

/// How much a strip shows, from the console row's height.
enum StripDensity: Int, Comparable {
    /// Short row: no processing lights, the three sends on one row, short faders, masters trimmed.
    case compact
    /// No processing lights (they are also on the editor's signal-chain bar).
    case medium
    /// Everything.
    case full

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

private struct StripDensityKey: EnvironmentKey {
    static let defaultValue = StripDensity.full
}

extension EnvironmentValues {
    var stripDensity: StripDensity {
        get { self[StripDensityKey.self] }
        set { self[StripDensityKey.self] = newValue }
    }
}

/// Top bar content by width: lower-priority readouts drop out first. START / STOP, MIC, MUTE ALL and
/// PANIC are in every tier. (SR / BUF is not in the bar at all: there is no room for it next to the
/// safety keys even at `wide`; it is on the SETUP page.)
enum TopBarTier: Int, Comparable {
    /// The keys, the state light, the scene picker and the health readouts only: no wordmark, no
    /// SCENE caption, no key-caps, icon-only save button.
    case narrow
    /// Adds the wordmark and the SCENE caption; still no IN → OUT route.
    case regular
    /// Everything: also the IN → OUT route, the Space / Esc key-caps and the separators.
    case wide

    init(width: CGFloat) {
        self = width >= Self.minWidth(.wide) ? .wide : width >= Self.minWidth(.regular) ? .regular : .narrow
    }

    private static let regularMin = max(1060, TopBarMetrics.requiredWidth(.regular).rounded(.up))
    private static let wideMin = max(1300, TopBarMetrics.requiredWidth(.wide).rounded(.up))

    static func minWidth(_ tier: TopBarTier) -> CGFloat {
        switch tier {
        case .narrow: return TopBarMetrics.windowMinWidth
        case .regular: return regularMin
        case .wide: return wideMin
        }
    }

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Worst-case content width of the top bar per tier, measured with the bar's own fonts: STOP and
/// "ĐANG MỞ…", MUTED ALL, a take running, an unsaved scene, the remote on, the scene picker and the
/// route at their minimum.
enum TopBarMetrics {
    static let windowMinWidth: CGFloat = 900
    static let trafficLights: CGFloat = 70
    static let iconKey: CGFloat = 30
    static let sceneMin: CGFloat = 84

    static func startKeyWidth(_ tier: TopBarTier) -> CGFloat { tier == .narrow ? 56 : 80 }
    static func micWidth(_ tier: TopBarTier) -> CGFloat { tier == .narrow ? 68 : 84 }
    static func cpuWidth(_ tier: TopBarTier) -> CGFloat { tier == .narrow ? 50 : 58 }
    static func recordKeyWidth(_ tier: TopBarTier) -> CGFloat {
        switch tier {
        case .narrow: return 46
        case .regular: return 76
        case .wide: return 104
        }
    }

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .bold, tracking: CGFloat = 0) -> CGFloat {
        measure(text, NSFont.systemFont(ofSize: size, weight: weight, width: .condensed), tracking: tracking)
    }

    static func mono(_ text: String, size: CGFloat) -> CGFloat {
        measure(text, NSFont.monospacedSystemFont(ofSize: size, weight: .medium), tracking: 0)
    }

    private static func measure(_ text: String, _ font: NSFont, tracking: CGFloat) -> CGFloat {
        ((text as NSString).size(withAttributes: [.font: font]).width + tracking * CGFloat(text.count)).rounded(.up)
    }

    static func keyCap(_ text: String) -> CGFloat { label(text.uppercased(), size: 10, tracking: 0.8) + 8 }

    static func requiredWidth(_ tier: TopBarTier) -> CGFloat {
        let narrow = tier == .narrow, wide = tier == .wide
        let separator: CGFloat = 5
        let keyPadding: CGFloat = narrow ? 14 : 20
        func safetyKey(_ title: String, cap: String) -> CGFloat {
            label(title, size: 13, tracking: narrow ? 0.6 : 1.2) + (wide ? 7 + keyCap(cap) : 0) + keyPadding
        }
        var items: [CGFloat] = []
        if !narrow { items.append(label("MUZICBOX", size: 18, tracking: 2.2) + 2) }
        items.append(startKeyWidth(tier))
        items.append(micWidth(tier))
        if wide { items.append(separator) }
        items.append(7 + (narrow ? 5 : 7) + label("ĐANG MỞ…", size: narrow ? 12 : 13, tracking: narrow ? 0.6 : 1.5) + keyPadding)
        items.append(safetyKey("MUTED ALL", cap: "Space"))
        items.append(safetyKey("PANIC", cap: "Esc"))
        items.append(recordKeyWidth(tier))
        items.append(0)
        if !narrow { items.append(label("SCENE", size: 10, weight: .semibold, tracking: 0.9)) }
        items.append(sceneMin)
        items.append(wide ? label("ĐÃ SỬA", size: 10, tracking: 0.8) + 8 : 7)
        items.append(narrow ? iconKey : max(18, label("LƯU…", size: 12, tracking: 0.8) + 6) + 10)
        if wide { items.append(separator) }
        let caption = { (text: String) in label(text, size: 10, weight: .semibold, tracking: 0.9) }
        let latency: CGFloat = max(caption("TRỄ"), mono("99.9 ms", size: 11))
        let drops: CGFloat = max(caption("DROP"), mono("9999", size: 11))
        let healthGaps: CGFloat = narrow ? 12 : 20
        items.append(latency + cpuWidth(tier) + drops + healthGaps)
        if wide { items.append(caption("IN → OUT")) }
        items.append(16 + 5 + mono(narrow ? "8" : "8 máy", size: 10) + 12)
        items.append(iconKey)
        items.append(iconKey)
        let spacing: CGFloat = narrow ? 5 : 8
        let padding = trafficLights + (narrow ? 4 : 8) + (narrow ? 8 : 12)
        return items.reduce(0, +) + spacing * CGFloat(items.count - 1) + padding
    }
}

/// Sizes of the screen / console split and of the strips for a given area.
///
/// Height: the console row gets `consoleFraction` of the area (user-draggable divider), clamped so the
/// row is at least `consoleMin` tall and the screen at least `screenMin`; with the screen collapsed the
/// row takes everything. Density breakpoints (strip row height): ≥ 420 full, ≥ 376 medium, else compact.
///
/// Width: masters (FX, MON, SUB, MAIN) are pinned right at a fixed width; the 8 channel strips share
/// the rest, 108…160 pt each (below 108 they scroll). Past 160 pt the whole console scales together
/// (masters too, up to ×1.6) so wide and fullscreen windows have no empty gap.
///
/// Channels without a source are collapsed slots: the full strips take their 108…160 pt first and the
/// slots share what is left, 52…96 pt each (the bank scrolls when even the minimums do not fit).
struct MixerLayout: Equatable {
    static let defaultConsoleFraction = 0.57
    static let handleHeight: CGFloat = 14
    static let screenMin: CGFloat = 200
    static let consoleMin: CGFloat = 300
    /// Room under the channel strips for the horizontal scroller.
    static let scrollerInset: CGFloat = 14
    static let spacing: CGFloat = 4
    /// Divider between channels and masters (2 pt line + 2 pt each side).
    static let separatorWidth: CGFloat = 6
    static let channelMin: CGFloat = 108
    static let channelMax: CGFloat = 160
    static let collapsedMin: CGFloat = 52
    static let collapsedMax: CGFloat = 96
    static let masterBase: CGFloat = 104
    static let mainBase: CGFloat = 132
    static let maxScale: CGFloat = 1.6

    let screenCollapsed: Bool
    let screenHeight: CGFloat
    let consoleHeight: CGFloat
    let channelWidth: CGFloat
    /// Width of a collapsed slot (a channel without a source).
    let collapsedWidth: CGFloat
    let masterWidth: CGFloat
    let mainWidth: CGFloat
    /// Visible width of the (horizontally scrolling) channel strips.
    let channelsViewport: CGFloat

    /// Height of the strips themselves.
    var rowHeight: CGFloat { consoleHeight - Self.scrollerInset }

    var density: StripDensity {
        rowHeight >= 420 ? .full : rowHeight >= 376 ? .medium : .compact
    }

    /// Knob diameter of the channel strips' 3-column knob grid (GAIN · PAN · Ø/MAIN, MON · SUB · FX).
    var channelKnob: CGFloat { Self.channelKnob(width: channelWidth, rowHeight: rowHeight, density: density) }

    /// Inner padding of a channel strip and gap between the knob grid's columns.
    static let channelPadding: CGFloat = 6
    static let knobGridGap: CGFloat = 2

    /// Width of one column of the channel strip's knob grid.
    static func knobColumn(width: CGFloat) -> CGFloat {
        ((width - 2 * channelPadding - 2 * knobGridGap) / 3).rounded(.down)
    }

    /// As wide as a grid column, but capped so the fader keeps its minimum height
    /// (+ a little slack); never below 22 pt. Per density the rest of the strip is a fixed height:
    /// - common: padding 12, scribble 32, source 22, MUTE/SOLO 20, fader readout 18, status 24 (compact 12);
    /// - knob section without the two knob rows: full = captions + values 2 × (10 + 12 − 3) (the value
    ///   tucks into the arc's open bottom), PRE row 14, input meter 4, processing lights 28; medium = same
    ///   without the lights; compact = values only 2 × (12 − 3) + meter 4;
    /// - 3 pt between the strip's items (9 gaps full, 8 medium / compact).
    static func channelKnob(width: CGFloat, rowHeight: CGFloat, density: StripDensity) -> CGFloat {
        let byWidth = knobColumn(width: width)
        let common: CGFloat = 12 + 32 + 22 + 20 + 18 + (density == .compact ? 12 : 24)
        let section: CGFloat, gaps: CGFloat, cap: CGFloat
        switch density {
        case .full: section = 38 + 14 + 4 + 28; gaps = 27; cap = 52
        case .medium: section = 38 + 14 + 4; gaps = 24; cap = 40
        case .compact: section = 18 + 4; gaps = 24; cap = 30
        }
        let fader: CGFloat = density == .compact ? 80 : 120
        let byHeight = ((rowHeight - common - section - gaps - fader - 6) / 2).rounded(.down)
        return max(22, min(byWidth, byHeight, cap))
    }

    /// Console heights the divider may set for an area of height `area`.
    static func consoleRange(area: CGFloat) -> ClosedRange<CGFloat> {
        let usable = max(0, area - handleHeight)
        return consoleMin...max(consoleMin, usable - screenMin)
    }

    init(size: CGSize, consoleFraction: Double, screenCollapsed: Bool, collapsedChannels: Int = 0) {
        // Height
        let usable = max(0, size.height - Self.handleHeight)
        self.screenCollapsed = screenCollapsed
        if screenCollapsed {
            consoleHeight = max(Self.consoleMin, usable)
            screenHeight = 0
        } else {
            let r = Self.consoleRange(area: size.height)
            let wanted = (size.height * CGFloat(consoleFraction)).rounded()
            consoleHeight = min(r.upperBound, max(r.lowerBound, wanted))
            screenHeight = max(0, usable - consoleHeight)
        }

        // Width
        let n = CGFloat(MixerSettings.channelCount)
        let collapsed = CGFloat(min(MixerSettings.channelCount, max(0, collapsedChannels)))
        let full = n - collapsed
        let fixed = Self.separatorWidth + 2 * Self.spacing
        func masters(_ k: CGFloat) -> CGFloat {
            3 * (Self.masterBase * k).rounded(.down) + (Self.mainBase * k).rounded(.down) + 3 * Self.spacing
        }
        let natural = full * Self.channelMax + collapsed * Self.collapsedMax + (n - 1) * Self.spacing + fixed + masters(1)
        let k = size.width > natural ? min(size.width / natural, Self.maxScale) : 1
        masterWidth = (Self.masterBase * k).rounded(.down)
        mainWidth = (Self.mainBase * k).rounded(.down)
        channelsViewport = max(0, size.width - fixed - masters(k))
        let room = channelsViewport - (n - 1) * Self.spacing
        let channelCap = (Self.channelMax * k).rounded(.down) + 4
        let collapsedCap = (Self.collapsedMax * k).rounded(.down)
        // Full strips first (the slots at their minimum), then the slots share the rest.
        let fullShare = full > 0 ? ((room - collapsed * Self.collapsedMin) / full).rounded(.down) : Self.channelMin
        channelWidth = max(Self.channelMin, min(fullShare, channelCap))
        let slotShare = collapsed > 0 ? ((room - full * channelWidth) / collapsed).rounded(.down) : Self.collapsedMin
        collapsedWidth = max(Self.collapsedMin, min(slotShare, collapsedCap))
    }

    /// Width of the whole channel bank (wider than `channelsViewport` = it scrolls).
    func bankWidth(collapsedChannels: Int) -> CGFloat {
        let n = MixerSettings.channelCount
        let c = min(n, max(0, collapsedChannels))
        return CGFloat(n - c) * channelWidth + CGFloat(c) * collapsedWidth + CGFloat(n - 1) * Self.spacing
    }
}
