import Testing
@testable import MuzicBox
import MuzicBoxCore

@Suite struct RemoveChannelSelectionTests {
    private func routing(_ used: [Int]) -> [ChannelRouting] {
        (0..<MixerSettings.channelCount).map { ChannelRouting(source: used.contains($0) ? .app(.allApps) : .off) }
    }

    @Test(arguments: [([0, 1, 5], 1, 0), ([0, 4, 5], 5, 4), ([2, 4, 6], 4, 2), ([0, 3], 0, 3)])
    func selectsTheNearestUsedChannel(_ used: [Int], _ removed: Int, _ expected: Int) {
        #expect(AppModel.channelToSelect(afterRemoving: removed, routing: routing(used)) == expected)
    }

    @Test func nothingToSelectAfterTheLastChannel() {
        #expect(AppModel.channelToSelect(afterRemoving: 2, routing: routing([2])) == nil)
    }

    @Test(arguments: [([0, 1], 1, 1), ([1, 5], 0, 1), ([1, 5], 4, 5), ([], 3, 3)])
    func hiddenChannelIsNeverShownWhileAnotherIsUsed(_ used: [Int], _ picked: Int, _ expected: Int) {
        #expect(AppModel.shownChannel(picked: picked, routing: routing(used)) == expected)
    }

    @Test func simpleModeHidesARemovedChannelAndOffersItsNumberAgain() {
        let bank = ChannelBank(routing: routing([1]), mode: .simple)
        #expect(bank.visible == [1] && bank.addChannel == 0)
    }
}
