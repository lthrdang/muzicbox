import Testing
@testable import MuzicBoxCore

@Suite struct DeviceReturnTests {
    private let monitorLost = DeviceReturn(inputUID: nil, outputUID: "lg-monitor",
                                           fallbackInputUID: "mic", fallbackOutputUID: "mac-speakers", wasMuted: false)

    private func decide(_ watch: DeviceReturn, present: Set<String>,
                        input: String? = "mic", output: String? = "mac-speakers") -> DeviceReturn.Decision {
        watch.decide(present: present, selectedInputUID: input, selectedOutputUID: output)
    }

    @Test func waitsWhileTheLostOutputIsAway() {
        #expect(decide(monitorLost, present: ["mic", "mac-speakers"]) == .wait)
    }

    @Test func restartsWhenTheLostOutputIsBack() {
        #expect(decide(monitorLost, present: ["mic", "mac-speakers", "lg-monitor"]) == .restart)
    }

    @Test func waitsForBothDevicesWhenTheMicWasInUse() {
        let both = DeviceReturn(inputUID: "usb-mic", outputUID: "usb-speakers",
                                fallbackInputUID: "mic", fallbackOutputUID: "mac-speakers", wasMuted: true)
        #expect(decide(both, present: ["mic", "mac-speakers", "usb-speakers"]) == .wait)
        #expect(decide(both, present: ["mic", "mac-speakers", "usb-speakers", "usb-mic"]) == .restart)
    }

    @Test func abandonsWhenTheUserPickedAnotherDevice() {
        let present: Set<String> = ["mic", "mac-speakers", "lg-monitor", "headphones"]
        #expect(decide(monitorLost, present: present, output: "headphones") == .abandon)
        #expect(decide(monitorLost, present: present, input: "headphones") == .abandon)
    }
}
