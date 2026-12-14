import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct DeviceSelectionTests {
    private func device(_ uid: String, inputs: Int, outputs: Int) -> AudioDevice {
        AudioDevice(id: 1, uid: uid, name: uid, manufacturer: "", transport: .usb, inputChannels: inputs, outputChannels: outputs,
                    nominalSampleRate: 48_000, availableSampleRates: [], bufferFrameSize: 128, bufferFrameSizeRange: nil,
                    inputLatencyFrames: 0, outputLatencyFrames: 0, inputSafetyOffset: 0, outputSafetyOffset: 0,
                    inputStreamLatency: 0, outputStreamLatency: 0, isHidden: false)
    }

    @Test func unpluggedChoiceStaysChosen() {
        let list = [device("builtin-mic", inputs: 1, outputs: 0)]
        #expect(DeviceManager.resolveSelection("dgm20", devices: list, input: true, fallback: "builtin-mic") == "dgm20")
    }

    @Test func noChoiceFallsBackToTheDefault() {
        let list = [device("builtin-mic", inputs: 1, outputs: 0)]
        #expect(DeviceManager.resolveSelection(nil, devices: list, input: true, fallback: "builtin-mic") == "builtin-mic")
    }

    @Test func presentChoiceIsKept() {
        let list = [device("dgm20", inputs: 2, outputs: 2), device("speakers", inputs: 0, outputs: 2)]
        #expect(DeviceManager.resolveSelection("dgm20", devices: list, input: true, fallback: "x") == "dgm20")
        #expect(DeviceManager.resolveSelection("speakers", devices: list, input: false, fallback: "x") == "speakers")
    }

    @Test func choiceWithoutTheNeededDirectionFallsBack() {
        let list = [device("speakers", inputs: 0, outputs: 2)]
        #expect(DeviceManager.resolveSelection("speakers", devices: list, input: true, fallback: nil) == nil)
    }

    @Test func simulatedUnplugMakesTheChoiceMissingAndBack() throws {
        let manager = DeviceManager(listen: false)
        let uid = try #require(manager.selectedOutputUID)
        manager.simulatedUnplugged = [uid]
        #expect(manager.selectedOutputUID == uid)
        #expect(manager.outputMissing)
        manager.simulatedUnplugged = []
        #expect(!manager.outputMissing)
        #expect(manager.selectedOutput?.uid == uid)
    }
}

@Suite @MainActor struct SleepWakeTests {
    @Test func sleepWhileStoppedChangesNothing() async {
        let e = AudioEngineManager(devices: DeviceManager(listen: false))
        e.isMuted = false
        e.prepareForSleep()
        #expect(!e.isMuted)
        await e.resumeAfterWake(delay: .zero)
        #expect(e.runState == .stopped)
    }
}
