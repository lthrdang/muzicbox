import Testing
@testable import MuzicBoxCore

@Suite struct DeviceReturnTests {
    private let monitorLost = DeviceReturn(inputUID: nil, outputUID: "lg-monitor", selectionPicks: 3, wasMuted: false)

    private func decide(_ watch: DeviceReturn, present: Set<String>, picks: Int = 3) -> DeviceReturn.Decision {
        watch.decide(present: present, selectionPicks: picks)
    }

    @Test func waitsWhileTheLostOutputIsAway() {
        #expect(decide(monitorLost, present: ["mic", "mac-speakers"]) == .wait)
    }

    @Test func restartsWhenTheLostOutputIsBack() {
        #expect(decide(monitorLost, present: ["mic", "mac-speakers", "lg-monitor"]) == .restart)
    }

    @Test func waitsForBothDevicesWhenTheMicWasInUse() {
        let both = DeviceReturn(inputUID: "usb-mic", outputUID: "usb-speakers", selectionPicks: 0, wasMuted: true)
        #expect(decide(both, present: ["mic", "mac-speakers", "usb-speakers"], picks: 0) == .wait)
        #expect(decide(both, present: ["mic", "mac-speakers", "usb-speakers", "usb-mic"], picks: 0) == .restart)
    }

    @Test func abandonsWhenADeviceWasPicked() {
        #expect(decide(monitorLost, present: ["mic", "mac-speakers", "lg-monitor"], picks: 4) == .abandon)
    }
}

@Suite struct DeviceReturnMuteTests {
    private func watch(wasMuted: Bool) -> DeviceReturn {
        DeviceReturn(inputUID: nil, outputUID: "lg-monitor", selectionPicks: 0, wasMuted: wasMuted)
    }

    @Test(arguments: [false, true])
    func untouchedMuteComesBackAsItWas(wasMuted: Bool) {
        #expect(watch(wasMuted: wasMuted).muteAfterRestart == wasMuted)
    }

    @Test func muteAllPressedWhileWaitingComesBackSilent() {
        var w = watch(wasMuted: false)
        w.muteSet(false)
        w.muteSet(true)
        #expect(w.muteAfterRestart)
    }

    @Test func unmutePressedWhileWaitingComesBackLoud() {
        var w = watch(wasMuted: true)
        w.muteSet(false)
        #expect(!w.muteAfterRestart)
    }

    @Test(arguments: [false, true])
    func panicWhileWaitingComesBackSilent(wasMuted: Bool) {
        var w = watch(wasMuted: wasMuted)
        w.muteSet(false)
        w.muteSet(true)
        #expect(w.muteAfterRestart)
    }
}

/// Sleep drops devices one after another; the fallback `refresh()` makes must not count as a pick,
/// or the lost-device watch gives up and the engine never comes back after wake.
@Suite struct DeviceSelectionPickTests {
    @Test func countsOnlyRealChanges() {
        let devices = DeviceManager(listen: false)
        let start = devices.selectionPicks
        devices.selectedOutputUID = devices.selectedOutputUID
        #expect(devices.selectionPicks == start)
        devices.selectedOutputUID = "picked-speakers"
        #expect(devices.selectionPicks == start + 1)
    }

    @Test func automaticFallbackIsNotAPick() {
        let devices = DeviceManager(listen: false)
        devices.selectedOutputUID = "unplugged-speakers"
        devices.selectedInputUID = "unplugged-mic"
        let picks = devices.selectionPicks
        devices.refresh()   // neither UID exists: refresh falls back to the defaults
        #expect(devices.selectionPicks == picks)
    }
}
