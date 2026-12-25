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
        // 1420 pt: masters 2 × 76 (REV, ECHO) + 2 × 104 + 132 + 4 × 4 = 508, separator + gaps 14 → 898 pt for 8 strips.
        let l = layout(1420)
        #expect(l.masterWidth == 104 && l.returnWidth == 76)
        #expect(l.mainWidth == 132)
        #expect(l.channelsViewport == 898)
        #expect(l.channelWidth == 108)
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

    @Test func simpleModeHasNoScreenHandleOrMonitor() {
        let size = CGSize(width: 1420, height: 792)
        let advanced = MixerLayout(size: size, consoleFraction: MixerLayout.defaultConsoleFraction, screenCollapsed: false)
        let simple = MixerLayout(size: size, consoleFraction: MixerLayout.defaultConsoleFraction, screenCollapsed: false, mode: .simple)
        #expect(advanced.mode == .advanced && advanced.showsHandle && advanced.showsMonitor)
        #expect(!simple.showsHandle && !simple.showsMonitor)
        #expect(simple.screenCollapsed && simple.screenHeight == 0)
        #expect(simple.consoleHeight == size.height, "no split handle to leave room for")
        #expect(simple.channelsViewport == advanced.channelsViewport + simple.masterWidth + MixerLayout.spacing)
        #expect(simple.channelWidth >= advanced.channelWidth)
        // The Advanced split is kept for when the user switches back.
        let collapsed = MixerLayout(size: size, consoleFraction: 0.4, screenCollapsed: true)
        #expect(collapsed.consoleHeight == size.height - MixerLayout.handleHeight)
    }

    @Test func simpleModeWidthsStayInRange() {
        for width in stride(from: CGFloat(600), through: 3000, by: 37) {
            for collapsed in 0...MixerSettings.channelCount {
                let l = MixerLayout(size: CGSize(width: width, height: 700), consoleFraction: 0.5, screenCollapsed: false,
                                    collapsedChannels: collapsed, mode: .simple)
                #expect(l.channelWidth >= MixerLayout.channelMin)
                #expect(l.collapsedWidth >= MixerLayout.collapsedMin)
                #expect(l.masterWidth <= (MixerLayout.masterBase * MixerLayout.maxScale).rounded(.down))
            }
        }
    }

    @Test func topBarFitsInBothModesAtEveryWidth() {
        for mode in UIMode.allCases {
            for width in stride(from: TopBarMetrics.windowMinWidth, through: 2600, by: 10) {
                for remote in [false, true] {
                    let content = TopBarContent(width: width, remoteShown: remote, mode: mode)
                    #expect(TopBarMetrics.requiredWidth(content) <= width, "\(mode) \(width) pt, remote \(remote): \(content)")
                    #expect(content.mode == mode)
                }
            }
        }
    }

    @Test func simpleTopBarDropsTheAdvancedItems() {
        for tier in [TopBarTier.narrow, .regular, .wide] {
            let simple = TopBarContent.full(tier, remoteShown: true, mode: .simple)
            let advanced = TopBarContent.full(tier, remoteShown: true)
            #expect(!simple.remoteShown && !simple.sceneCaption && !simple.saveLabel && !simple.modifiedTag && !simple.remoteLabel)
            #expect(simple.route == advanced.route && simple.keyCaps == advanced.keyCaps && simple.modeLabel == advanced.modeLabel)
            #expect(TopBarMetrics.requiredWidth(simple) < TopBarMetrics.requiredWidth(advanced))
        }
        #expect(TopBarContent(width: 2000, remoteShown: false, mode: .simple).modeLabel)
        #expect(!TopBarContent.full(.narrow, remoteShown: false).modeLabel)
        #expect(TopBarMetrics.modeSwitchWidth(label: false) == TopBarMetrics.iconKey)
        #expect(TopBarMetrics.modeSwitchWidth(label: true) > TopBarMetrics.modeSwitchWidth(label: false))
    }

    @Test func simpleBankShowsSourcedChannelsAndOneAddSlot() {
        var routing = LaunchState.simpleRouting
        let start = ChannelBank(routing: routing, mode: .simple)
        #expect(start.visible == [0, 1] && start.addChannel == 2)
        #expect(start.collapsedCount == 1 && start.hiddenCount == 5)

        routing[2].source = .app(.allApps)
        let added = ChannelBank(routing: routing, mode: .simple)
        #expect(added.visible == [0, 1, 2] && added.addChannel == 3 && added.hiddenCount == 4)

        routing[1].source = .off
        let gap = ChannelBank(routing: routing, mode: .simple)
        #expect(gap.visible == [0, 2] && gap.addChannel == 1, "the lowest free channel is filled first")

        for i in routing.indices { routing[i].source = .interface(firstChannel: i, stereo: false) }
        let full = ChannelBank(routing: routing, mode: .simple)
        #expect(full.visible == Array(0..<8) && full.addChannel == nil && full.collapsedCount == 0 && full.hiddenCount == 0)
    }

    @Test func simpleModeLeavesNoGapBeforeTheMasters() {
        let bank = ChannelBank(routing: LaunchState.simpleRouting, mode: .simple)
        for width in [CGFloat(880), 1420, 1900, 2540] {
            let l = MixerLayout(size: CGSize(width: width, height: 792), consoleFraction: 0.57, screenCollapsed: false, bank: bank)
            #expect(l.bankViewport(bank) <= l.channelsViewport)
            #expect(l.bankViewport(bank) == 2 * l.channelWidth + l.collapsedWidth + 2 * MixerLayout.spacing)
        }
        let advanced = ChannelBank(routing: LaunchState.simpleRouting, mode: .advanced)
        let l = MixerLayout(size: CGSize(width: 2540, height: 792), consoleFraction: 0.57, screenCollapsed: false, bank: advanced)
        #expect(l.bankViewport(advanced) == l.channelsViewport)
    }

    @Test func compactStripFitsTheLowestConsole() {
        let l = MixerLayout(size: CGSize(width: 880, height: 532), consoleFraction: 0, screenCollapsed: false, collapsedChannels: 6)
        #expect(l.consoleHeight == MixerLayout.consoleMin && l.density == .compact)
        let fixed: CGFloat = 116 + 32 + 24
        #expect(fixed + 2 * l.channelKnob + StripStyle.faderMin(.compact) <= l.rowHeight)
        #expect(l.screenHeight >= MixerLayout.screenMin)
    }

    @Test func emptySpectrumNamesTheMissingStep() {
        #expect(SpectrumView.idleText(running: true, enabled: false) == "Bật Chống hú để xem phổ")
        #expect(SpectrumView.idleText(running: false, enabled: false) == "Bật Chống hú để xem phổ")
        #expect(SpectrumView.idleText(running: false, enabled: true) == "Bấm START để xem phổ")
        #expect(SpectrumView.idleText(running: true, enabled: true) == "Đang chờ dữ liệu…")
    }

    @Test func advancedBankIsUnchanged() {
        let routing = LaunchState.simpleRouting
        let bank = ChannelBank(routing: routing, mode: .advanced)
        #expect(bank.visible == Array(0..<8) && bank.addChannel == nil)
        #expect(bank.collapsedCount == 6 && bank.hiddenCount == 0)
        let size = CGSize(width: 1420, height: 792)
        #expect(MixerLayout(size: size, consoleFraction: 0.57, screenCollapsed: false, bank: bank)
                == MixerLayout(size: size, consoleFraction: 0.57, screenCollapsed: false, collapsedChannels: 6))
    }

    @Test func simpleBankWidthsStayInRangeForTwoToEightChannels() {
        for width in stride(from: CGFloat(900), through: 3000, by: 37) {
            var previous: CGFloat = .infinity
            for visible in 2...MixerSettings.channelCount {
                var routing = LaunchState.simpleRouting
                for i in 0..<visible { routing[i].source = .interface(firstChannel: i, stereo: false) }
                let bank = ChannelBank(routing: routing, mode: .simple)
                let l = MixerLayout(size: CGSize(width: width, height: 700), consoleFraction: 0.5, screenCollapsed: false, bank: bank)
                #expect(bank.visible.count == visible && bank.visible.count + bank.collapsedCount + bank.hiddenCount == 8)
                #expect(l.channelWidth >= MixerLayout.channelMin)
                #expect(l.channelWidth <= (MixerLayout.channelMax * MixerLayout.maxScale).rounded(.down) + 4)
                #expect(l.collapsedWidth >= MixerLayout.collapsedMin)
                #expect(l.channelWidth <= previous, "fewer strips never get narrower ones")
                previous = l.channelWidth
                let minimum = CGFloat(visible) * MixerLayout.channelMin + CGFloat(bank.collapsedCount) * MixerLayout.collapsedMin
                    + CGFloat(visible + bank.collapsedCount - 1) * MixerLayout.spacing
                if minimum <= l.channelsViewport {
                    #expect(l.bankWidth(collapsedChannels: bank.collapsedCount, hiddenChannels: bank.hiddenCount) <= l.channelsViewport)
                }
            }
        }
    }

    @Test func topBarTiers() {
        #expect(TopBarTier(width: 900) == .narrow)
        #expect(TopBarTier(width: 1100) == .regular)
        #expect(TopBarTier(width: 1440) == .wide)
    }

    @Test func topBarFitsWithTheRecordKeyAtEveryWidth() {
        #expect(TopBarMetrics.windowMinWidth == 900)
        for width in stride(from: TopBarMetrics.windowMinWidth, through: 2600, by: 20) {
            for remote in [false, true] {
                let content = TopBarContent(width: width, remoteShown: remote)
                let required = TopBarMetrics.requiredWidth(content)
                #expect(required <= width, "\(width) pt, remote \(remote): needs \(required) pt, \(content)")
                #expect(content.tier == TopBarTier(width: width))
            }
        }
    }

    @Test func topBarDropsOptionalItemsInOrder() {
        for tier in [TopBarTier.regular, .wide] {
            var content = TopBarContent.full(tier, remoteShown: true)
            var last = TopBarMetrics.requiredWidth(content)
            for item in TopBarContent.dropOrder where content[keyPath: item] {
                content[keyPath: item] = false
                let next = TopBarMetrics.requiredWidth(content)
                #expect(next < last, "\(tier) \(item)")
                last = next
            }
        }
        let narrow = TopBarContent.full(.narrow, remoteShown: true)
        #expect(TopBarContent.dropOrder.allSatisfy { !narrow[keyPath: $0] })
    }

    @Test func recordKeyFitsALongTake() {
        for (tier, cap) in [(TopBarTier.narrow, false), (.regular, false), (.regular, true), (.wide, false), (.wide, true)] {
            let inner = TopBarMetrics.recordKeyWidth(tier, keyCap: cap) - (cap ? 6 + TopBarMetrics.keyCap("⌘R") : 0)
            let dot: CGFloat = tier == .narrow ? 0 : 13
            #expect(TopBarMetrics.mono("99:59", size: 12) + dot <= inner, "\(tier) cap \(cap)")
        }
    }
}
