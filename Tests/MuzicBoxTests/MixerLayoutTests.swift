import CoreGraphics
import Testing
@testable import MuzicBox
import MuzicBoxCore

/// Width split of the channel bank between full strips and collapsed slots (see Layout.swift).
@Suite struct MixerLayoutTests {
    private func layout(_ width: CGFloat, collapsed: Int = 0) -> MixerLayout {
        MixerLayout(size: CGSize(width: width, height: 792), consoleFraction: MixerLayout.defaultConsoleFraction,
                    screenCollapsed: false, collapsedChannels: collapsed)
    }

    @Test func noCollapsedChannelsKeepsTheOriginalSplit() {
        // 1420 pt: masters 3 × 104 + 132 + 3 × 4 = 456, separator + gaps 14 → 950 pt for 8 strips.
        let l = layout(1420)
        #expect(l.masterWidth == 104)
        #expect(l.mainWidth == 132)
        #expect(l.channelsViewport == 950)
        #expect(l.channelWidth == 115)
        #expect(l == MixerLayout(size: CGSize(width: 1420, height: 792), consoleFraction: MixerLayout.defaultConsoleFraction, screenCollapsed: false))
        // Narrow: strips stay at their minimum and the bank scrolls.
        let narrow = layout(880)
        #expect(narrow.channelWidth == MixerLayout.channelMin)
        #expect(narrow.bankWidth(collapsedChannels: 0) > narrow.channelsViewport)
    }

    @Test func collapsedSlotsGiveTheirRoomToFullStrips() {
        // Two sources, six slots at the default window width: full strips reach their maximum and the
        // slots take what is left, within 52…96 pt (× the console scale).
        let l = layout(1420, collapsed: 6)
        #expect(l.channelWidth > layout(1420).channelWidth)
        #expect(l.channelWidth >= MixerLayout.channelMax)
        #expect(l.collapsedWidth >= MixerLayout.collapsedMin)
        #expect(l.collapsedWidth <= (MixerLayout.collapsedMax * MixerLayout.maxScale).rounded(.down))
        #expect(l.bankWidth(collapsedChannels: 6) <= l.channelsViewport)
    }

    @Test func widthsStayInRangeForEveryCountAndWidth() {
        for width in stride(from: CGFloat(600), through: 3000, by: 37) {
            for collapsed in 0...MixerSettings.channelCount {
                let l = layout(width, collapsed: collapsed)
                let k = l.masterWidth / MixerLayout.masterBase
                #expect(l.channelWidth >= MixerLayout.channelMin)
                #expect(l.channelWidth <= (MixerLayout.channelMax * MixerLayout.maxScale).rounded(.down) + 4)
                #expect(l.collapsedWidth >= MixerLayout.collapsedMin)
                #expect(l.collapsedWidth <= (MixerLayout.collapsedMax * (k + 0.01)).rounded(.up))
                // Whenever the minimums fit, nothing scrolls.
                let full = CGFloat(MixerSettings.channelCount - collapsed), slots = CGFloat(collapsed)
                let minimum = full * MixerLayout.channelMin + slots * MixerLayout.collapsedMin + 7 * MixerLayout.spacing
                if minimum <= l.channelsViewport {
                    #expect(l.bankWidth(collapsedChannels: collapsed) <= l.channelsViewport)
                }
            }
        }
    }

    @Test func narrowWindowScrollsWithSlotsAtTheirMinimum() {
        let l = layout(880, collapsed: 6)
        #expect(l.channelWidth == MixerLayout.channelMin)
        #expect(l.collapsedWidth == MixerLayout.collapsedMin)
        #expect(l.bankWidth(collapsedChannels: 6) > l.channelsViewport)
    }

    @Test func allChannelsCollapsed() {
        let l = layout(1420, collapsed: 8)
        #expect(l.collapsedWidth >= MixerLayout.collapsedMin)
        #expect(l.bankWidth(collapsedChannels: 8) <= l.channelsViewport)
    }

    @Test func topBarTiers() {
        #expect(TopBarTier(width: 900) == .narrow)
        #expect(TopBarTier(width: 1100) == .regular)
        #expect(TopBarTier(width: 1440) == .wide)
    }

    @Test func topBarTiersFitWithTheRecordKey() {
        for tier in [TopBarTier.narrow, .regular, .wide] {
            let required = TopBarMetrics.requiredWidth(tier)
            #expect(required <= TopBarTier.minWidth(tier), "\(tier) needs \(required) pt")
            #expect(TopBarTier(width: TopBarTier.minWidth(tier)) == tier)
        }
        #expect(TopBarMetrics.windowMinWidth == 900)
        #expect(TopBarTier.minWidth(.narrow) < TopBarTier.minWidth(.regular))
        #expect(TopBarTier.minWidth(.regular) < TopBarTier.minWidth(.wide))
    }

    @Test func recordKeyFitsALongTake() {
        for tier in [TopBarTier.narrow, .regular, .wide] {
            let inner = TopBarMetrics.recordKeyWidth(tier) - (tier == .wide ? 6 + TopBarMetrics.keyCap("⌘R") : 0)
            let dot: CGFloat = tier == .narrow ? 0 : 13
            #expect(TopBarMetrics.mono("99:59", size: 12) + dot <= inner, "\(tier)")
        }
    }
}
