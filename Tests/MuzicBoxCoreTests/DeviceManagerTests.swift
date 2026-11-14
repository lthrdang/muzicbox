import CoreAudio
import Testing
@testable import MuzicBoxCore

@Suite struct DeviceManagerTests {
    @Test func enumeratesDevicesWithUIDs() {
        let devices = DeviceManager.fetchDevices()
        // A Mac always has at least one output device; every device must carry a UID.
        #expect(devices.contains { $0.hasOutput })
        #expect(devices.allSatisfy { !$0.uid.isEmpty })
        #expect(Set(devices.map(\.uid)).count == devices.count)
    }

    @Test func selectionFallsBackToDefaults() {
        let manager = DeviceManager(listen: false)
        #expect(manager.selectedOutput?.hasOutput == true)
        if !manager.inputDevices.isEmpty {
            #expect(manager.selectedInput?.hasInput == true)
        }
    }

    @Test func transportMapping() {
        #expect(AudioDevice.Transport(code: kAudioDeviceTransportTypeUSB) == .usb)
        #expect(AudioDevice.Transport(code: kAudioDeviceTransportTypeBuiltIn) == .builtIn)
        #expect(AudioDevice.Transport(code: 0) == .unknown)
    }

    @Test func fourCC() {
        #expect(CA.fourCC(0x75736220) == "usb ")
    }
}
