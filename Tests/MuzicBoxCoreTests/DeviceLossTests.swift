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

@Suite struct SleepWatchTests {
    @Test func wakeAfterActiveSleepResumesOnce() {
        var w = SleepWatch()
        w.willSleep(engineActive: true)
        let wake = w.sleeps
        let r1 = w.takeResume(wakeOf: wake)
        #expect(r1)
        let r2 = w.takeResume(wakeOf: wake)
        #expect(!r2)
    }

    @Test func sleepWhileStoppedOwesNothing() {
        var w = SleepWatch()
        w.willSleep(engineActive: false)
        let r3 = w.takeResume(wakeOf: w.sleeps)
        #expect(!r3)
    }

    @Test func sleepingAgainDuringTheWakeDelaySupersedesThatWake() {
        var w = SleepWatch()
        w.willSleep(engineActive: true)
        let firstWake = w.sleeps
        w.willSleep(engineActive: false)
        let r4 = w.takeResume(wakeOf: firstWake)
        #expect(!r4)
        let r5 = w.takeResume(wakeOf: w.sleeps)
        #expect(r5)
    }

    @Test func userStartOrStopCancelsTheResume() {
        var w = SleepWatch()
        w.willSleep(engineActive: true)
        w.cancel()
        let r6 = w.takeResume(wakeOf: w.sleeps)
        #expect(!r6)
    }
}

@Suite struct EngineLifecycleTests {
    @Test func wakeStartsWhenTheOutputIsBack() {
        #expect(EngineLifecycle.wakeAction(engineStopped: true, outputMissing: false) == .start)
    }

    @Test func wakeWaitsForAMissingOutput() {
        #expect(EngineLifecycle.wakeAction(engineStopped: true, outputMissing: true) == .waitForOutput)
    }

    @Test func wakeLeavesAnEngineTheUserAlreadyStarted() {
        #expect(EngineLifecycle.wakeAction(engineStopped: false, outputMissing: false) == .none)
    }

    @Test func failedUserStartReleasesTheTaps() {
        #expect(!EngineLifecycle.keepTapsOnFailure(userStart: true, superseded: false))
    }

    @Test func failedAutomaticRestartKeepsTheTaps() {
        #expect(EngineLifecycle.keepTapsOnFailure(userStart: false, superseded: false))
        #expect(EngineLifecycle.keepTapsOnFailure(userStart: true, superseded: true))
    }

    @Test func micRejoinsOnlyWhenRunningMissingAndBack() {
        #expect(EngineLifecycle.micShouldRejoin(running: true, micMissing: true, inputPresent: true))
        #expect(!EngineLifecycle.micShouldRejoin(running: false, micMissing: true, inputPresent: true))
        #expect(!EngineLifecycle.micShouldRejoin(running: true, micMissing: false, inputPresent: true))
        #expect(!EngineLifecycle.micShouldRejoin(running: true, micMissing: true, inputPresent: false))
    }
}
