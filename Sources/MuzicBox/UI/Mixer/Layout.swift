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
/// the mode switch are in every tier, PANIC in every Advanced tier. (SR / BUF is not in the bar at all: there is no room for it next to the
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
        self = width >= 1300 ? .wide : width >= 1060 ? .regular : .narrow
    }

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// What the top bar shows at a width: the tier's items, minus optional ones (dropped in
/// `dropOrder`) until the measured content fits.
struct TopBarContent: Equatable {
    var tier: TopBarTier
    /// Simple mode: no PANIC, scene, save, remote or setup keys.
    var mode: UIMode = .advanced
    var remoteShown: Bool
    var wordmark: Bool
    var sceneCaption: Bool
    var saveLabel: Bool
    var remoteLabel: Bool
    var modifiedTag: Bool
    var keyCaps: Bool
    var separators: Bool
    var route: Bool
    var modeLabel: Bool = false

    static let dropOrder: [WritableKeyPath<TopBarContent, Bool>] =
        [\.route, \.separators, \.keyCaps, \.modifiedTag, \.sceneCaption, \.remoteLabel, \.saveLabel, \.modeLabel, \.wordmark]

    static func full(_ tier: TopBarTier, remoteShown: Bool, mode: UIMode = .advanced) -> TopBarContent {
        let regular = tier != .narrow, wide = tier == .wide
        let advanced = mode == .advanced
        return TopBarContent(tier: tier, mode: mode, remoteShown: remoteShown && advanced, wordmark: regular,
                             sceneCaption: regular && advanced, saveLabel: regular && advanced, remoteLabel: regular && advanced,
                             modifiedTag: wide && advanced, keyCaps: wide, separators: wide, route: wide, modeLabel: regular)
    }

    init(tier: TopBarTier, mode: UIMode = .advanced, remoteShown: Bool, wordmark: Bool, sceneCaption: Bool, saveLabel: Bool,
         remoteLabel: Bool, modifiedTag: Bool, keyCaps: Bool, separators: Bool, route: Bool, modeLabel: Bool = false) {
        self.tier = tier
        self.mode = mode
        self.remoteShown = remoteShown
        self.wordmark = wordmark
        self.sceneCaption = sceneCaption
        self.saveLabel = saveLabel
        self.remoteLabel = remoteLabel
        self.modifiedTag = modifiedTag
        self.keyCaps = keyCaps
        self.separators = separators
        self.route = route
        self.modeLabel = modeLabel
    }

    init(width: CGFloat, remoteShown: Bool, mode: UIMode = .advanced) {
        self = Self.full(TopBarTier(width: width), remoteShown: remoteShown, mode: mode)
        for item in Self.dropOrder where TopBarMetrics.requiredWidth(self) > width {
            self[keyPath: item] = false
        }
    }
}

/// Content width of the top bar, measured with the bar's own fonts, in the widest state of the
/// fixed items: STOP and "ĐANG MỞ…", MUTED ALL, a take running, an unsaved scene, the scene picker
/// and the route at their minimum.
enum TopBarMetrics {
    static let windowMinWidth: CGFloat = 900
    static let trafficLights: CGFloat = 70
    static let iconKey: CGFloat = 30
    static let sceneMin: CGFloat = 44
    static let modeToggle = CGSize(width: 22, height: 12)

    static func startKeyWidth(_ tier: TopBarTier) -> CGFloat { tier == .narrow ? 56 : 80 }
    static func micWidth(_ tier: TopBarTier) -> CGFloat { tier == .narrow ? 68 : 84 }
    static func cpuWidth(_ tier: TopBarTier) -> CGFloat { tier == .narrow ? 50 : 58 }
    static func spacing(_ tier: TopBarTier) -> CGFloat { tier == .narrow ? 5 : 8 }
    static func recordKeyWidth(_ tier: TopBarTier, keyCap: Bool) -> CGFloat {
        switch tier {
        case .narrow: return 46
        case .regular, .wide: return keyCap ? 92 : 62
        }
    }

    static func modeSwitchWidth(label: Bool) -> CGFloat {
        label ? texts.modeLabel + 6 + modeToggle.width + 16 : iconKey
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

    private typealias M = TopBarMetrics

    private struct Texts {
        let wordmark = M.label("MUZICBOX", size: 18, tracking: 2.2)
        let stateNarrow = M.label("ĐANG MỞ…", size: 12, tracking: 0.6)
        let state = M.label("ĐANG MỞ…", size: 13, tracking: 1.5)
        let muteNarrow = M.label("MUTED ALL", size: 13, tracking: 0.6)
        let mute = M.label("MUTED ALL", size: 13, tracking: 1.2)
        let panicNarrow = M.label("PANIC", size: 13, tracking: 0.6)
        let panic = M.label("PANIC", size: 13, tracking: 1.2)
        let spaceCap = M.keyCap("Space")
        let escCap = M.keyCap("Esc")
        let scene = M.label("SCENE", size: 10, weight: .semibold, tracking: 0.9)
        let modified = M.label("ĐÃ SỬA", size: 10, tracking: 0.8)
        let save = M.label("LƯU…", size: 12, tracking: 0.8)
        let latency = max(M.label("TRỄ", size: 10, weight: .semibold, tracking: 0.9), M.mono("99.9 ms", size: 11))
        let drops = max(M.label("DROP", size: 10, weight: .semibold, tracking: 0.9), M.mono("9999", size: 11))
        let route = M.label("IN → OUT", size: 10, weight: .semibold, tracking: 0.9)
        let remoteShort = M.mono("8", size: 10)
        let remoteLong = M.mono("8 máy", size: 10)
        let modeLabel = M.label("NÂNG CAO", size: 12, tracking: 0.8)
    }

    private static let texts = Texts()

    static func requiredWidth(_ c: TopBarContent) -> CGFloat {
        let t = texts
        let narrow = c.tier == .narrow
        let advanced = c.mode == .advanced
        let separator: CGFloat = 5
        let keyPadding: CGFloat = narrow ? 14 : 20
        var items: [CGFloat] = []
        if c.wordmark { items.append(t.wordmark + 2) }
        items.append(startKeyWidth(c.tier))
        items.append(micWidth(c.tier))
        if c.separators { items.append(separator) }
        items.append(7 + (narrow ? 5 : 7) + (narrow ? t.stateNarrow : t.state) + keyPadding)
        items.append((narrow ? t.muteNarrow : t.mute) + (c.keyCaps ? 7 + t.spaceCap : 0) + keyPadding)
        if advanced { items.append((narrow ? t.panicNarrow : t.panic) + (c.keyCaps ? 7 + t.escCap : 0) + keyPadding) }
        items.append(recordKeyWidth(c.tier, keyCap: c.keyCaps))
        items.append(0)
        if advanced {
            if c.sceneCaption { items.append(t.scene) }
            items.append(sceneMin)
            items.append(c.modifiedTag ? t.modified + 8 : 7)
            items.append(c.saveLabel ? max(18, t.save + 6) + 10 : iconKey)
        }
        if c.separators { items.append(separator) }
        items.append(t.latency + cpuWidth(c.tier) + t.drops + (narrow ? 12 : 20))
        if c.route { items.append(t.route) }
        if c.remoteShown { items.append(16 + 5 + (c.remoteLabel ? t.remoteLong : t.remoteShort) + 12) }
        items.append(modeSwitchWidth(label: c.modeLabel))
        if advanced { items.append(iconKey) }
        items.append(iconKey)
        let padding = trafficLights + (narrow ? 4 : 8) + (narrow ? 8 : 12)
        return items.reduce(0, +) + spacing(c.tier) * CGFloat(items.count - 1) + padding
    }
}

/// Sizes of the screen / console split and of the strips for a given area.
///
/// Height: the console row gets `consoleFraction` of the area (user-draggable divider), clamped so the
/// row is at least `consoleMin` tall and the screen at least `screenMin`; with the screen collapsed the
/// row takes everything. Density breakpoints (strip row height): ≥ 420 full, ≥ 376 medium, else compact.
///
/// Width: masters (REV, ECHO, MON, SUB, MAIN) are pinned right at a fixed width; the 8 channel strips share
/// the rest, 108…160 pt each (below 108 they scroll). Past 160 pt the whole console scales together
/// (masters too, up to ×1.6) so wide and fullscreen windows have no empty gap.
///
/// Channels without a source are collapsed slots: the full strips take their 108…160 pt first and the
/// slots share what is left, 52…96 pt each (the bank scrolls when even the minimums do not fit).
struct MixerLayout: Equatable {
    static let defaultConsoleFraction = 0.57
    static let handleHeight: CGFloat = 14
    static let screenMin: CGFloat = 200
    static let consoleMin: CGFloat = 314
    /// Room under the channel strips for the horizontal scroller (17 pt when macOS always shows it).
    static let scrollerInset: CGFloat = 17
    static let spacing: CGFloat = 4
    /// Divider between channels and masters (2 pt line + 2 pt each side).
    static let separatorWidth: CGFloat = 6
    static let channelMin: CGFloat = 108
    static let channelMax: CGFloat = 160
    static let collapsedMin: CGFloat = 52
    static let collapsedMax: CGFloat = 96
    static let masterBase: CGFloat = 104
    /// The REV and ECHO return strips (fader, MUTE, short readouts).
    static let returnBase: CGFloat = 76
    static let mainBase: CGFloat = 132
    static let maxScale: CGFloat = 1.6

    /// Simple: no screen, no split handle and no MON master.
    let mode: UIMode
    let screenCollapsed: Bool
    let screenHeight: CGFloat
    let consoleHeight: CGFloat
    let channelWidth: CGFloat
    /// Width of a collapsed slot (a channel without a source).
    let collapsedWidth: CGFloat
    let masterWidth: CGFloat
    let returnWidth: CGFloat
    let mainWidth: CGFloat
    /// Visible width of the (horizontally scrolling) channel strips.
    let channelsViewport: CGFloat

    /// Height of the strips themselves.
    var rowHeight: CGFloat { consoleHeight - Self.scrollerInset }

    var density: StripDensity {
        rowHeight >= 420 ? .full : rowHeight >= 376 ? .medium : .compact
    }

    /// Knob diameter of the channel strips' 3-column knob grid (GAIN · PAN · Ø/MAIN; the send row has
    /// four smaller columns MON · SUB · REV · ECHO).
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
    ///   without the lights; compact = values only 2 × (12 − 3) + send captions 10 + meter 4;
    /// - 3 pt between the strip's items (9 gaps full, 8 medium / compact).
    static func channelKnob(width: CGFloat, rowHeight: CGFloat, density: StripDensity) -> CGFloat {
        let byWidth = knobColumn(width: width)
        let common: CGFloat = 12 + 32 + 22 + 20 + 18 + (density == .compact ? 12 : 24)
        let section: CGFloat, gaps: CGFloat, cap: CGFloat
        switch density {
        case .full: section = 38 + 14 + 4 + 28; gaps = 27; cap = 52
        case .medium: section = 38 + 14 + 4; gaps = 24; cap = 40
        case .compact: section = 18 + 10 + 4; gaps = 24; cap = 30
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

    var showsHandle: Bool { mode == .advanced }
    var showsMonitor: Bool { mode == .advanced }
    /// REV and ECHO returns, SUB, and MON in advanced mode.
    static func smallMasters(_ mode: UIMode) -> Int { mode == .advanced ? 4 : 3 }

    init(size: CGSize, consoleFraction: Double, screenCollapsed: Bool, bank: ChannelBank) {
        self.init(size: size, consoleFraction: consoleFraction, screenCollapsed: screenCollapsed,
                  collapsedChannels: bank.collapsedCount, hiddenChannels: bank.hiddenCount, mode: bank.mode)
    }

    init(size: CGSize, consoleFraction: Double, screenCollapsed: Bool, collapsedChannels: Int = 0, hiddenChannels: Int = 0,
         mode: UIMode = .advanced) {
        // Height
        self.mode = mode
        let usable = max(0, size.height - (mode == .advanced ? Self.handleHeight : 0))
        self.screenCollapsed = screenCollapsed || mode == .simple
        if self.screenCollapsed {
            consoleHeight = max(Self.consoleMin, usable)
            screenHeight = 0
        } else {
            let r = Self.consoleRange(area: size.height)
            let wanted = (size.height * CGFloat(consoleFraction)).rounded()
            consoleHeight = min(r.upperBound, max(r.lowerBound, wanted))
            screenHeight = max(0, usable - consoleHeight)
        }

        // Width
        let slots = max(1, MixerSettings.channelCount - max(0, hiddenChannels))
        let n = CGFloat(slots)
        let collapsed = CGFloat(min(slots, max(0, collapsedChannels)))
        let full = n - collapsed
        let fixed = Self.separatorWidth + 2 * Self.spacing
        let small = CGFloat(Self.smallMasters(mode))
        func masters(_ k: CGFloat) -> CGFloat {
            2 * (Self.returnBase * k).rounded(.down) + (small - 2) * (Self.masterBase * k).rounded(.down)
                + (Self.mainBase * k).rounded(.down) + small * Self.spacing
        }
        let natural = full * Self.channelMax + collapsed * Self.collapsedMax + (n - 1) * Self.spacing + fixed + masters(1)
        let k = size.width > natural ? min(size.width / natural, Self.maxScale) : 1
        masterWidth = (Self.masterBase * k).rounded(.down)
        returnWidth = (Self.returnBase * k).rounded(.down)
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
    func bankWidth(collapsedChannels: Int, hiddenChannels: Int = 0) -> CGFloat {
        let n = max(1, MixerSettings.channelCount - max(0, hiddenChannels))
        let c = min(n, max(0, collapsedChannels))
        return CGFloat(n - c) * channelWidth + CGFloat(c) * collapsedWidth + CGFloat(n - 1) * Self.spacing
    }

    /// Simple mode shrinks to its few channels so the masters sit next to them; Advanced keeps the masters pinned right.
    func bankViewport(_ bank: ChannelBank) -> CGFloat {
        guard mode == .simple else { return channelsViewport }
        return min(channelsViewport, bankWidth(collapsedChannels: bank.collapsedCount, hiddenChannels: bank.hiddenCount))
    }
}

/// Which channels the console row shows. Advanced: all 8, a channel without a source as a collapsed slot.
/// Simple: only channels with a source, then one "add" slot for the lowest free channel (none when all 8 are used).
struct ChannelBank: Equatable {
    let mode: UIMode
    let visible: [Int]
    let addChannel: Int?

    init(routing: [ChannelRouting], mode: UIMode) {
        self.mode = mode
        let all = Array(0..<MixerSettings.channelCount)
        let isOff = { (i: Int) in i >= routing.count || routing[i].source.isOff }
        switch mode {
        case .advanced:
            visible = all
            addChannel = nil
        case .simple:
            visible = all.filter { !isOff($0) }
            addChannel = all.first(where: isOff)
        }
        collapsedCount = mode == .advanced ? all.filter(isOff).count : (addChannel == nil ? 0 : 1)
    }

    let collapsedCount: Int
    var hiddenCount: Int { mode == .advanced ? 0 : MixerSettings.channelCount - visible.count - collapsedCount }
}
