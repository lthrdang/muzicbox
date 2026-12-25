import Testing
@testable import MuzicBoxCore

struct WirelessLatencyTests {
    private func device(_ transport: AudioDevice.Transport, latency: UInt32, rate: Double = 48_000, outputs: Int = 2) -> AudioDevice {
        AudioDevice(id: 1, uid: "d", name: "d", manufacturer: "", transport: transport, inputChannels: 0, outputChannels: outputs,
                    nominalSampleRate: rate, availableSampleRates: [], bufferFrameSize: 128, bufferFrameSizeRange: nil,
                    inputLatencyFrames: 0, outputLatencyFrames: latency, inputSafetyOffset: 0, outputSafetyOffset: 0,
                    inputStreamLatency: 0, outputStreamLatency: 0, isHidden: false)
    }

    @Test func wirelessOutputsReportTheirOwnDelay() {
        #expect(device(.bluetooth, latency: 7167).wirelessLatencyWarning?.hasPrefix("Bluetooth trễ ~149 ms") == true)
        #expect(device(.airPlay, latency: 88_200, rate: 44_100).wirelessLatencyWarning?.hasPrefix("AirPlay trễ ~2000 ms") == true)
    }

    @Test func noFigureWhenTheDeviceReportsNone() {
        for d in [device(.bluetoothLE, latency: 0), device(.bluetooth, latency: 7167, rate: 0)] {
            #expect(d.wirelessLatencyWarning?.contains("có độ trễ cao") == true)
            #expect(d.wirelessLatencyWarning?.contains(" ms") == false)
        }
    }

    @Test func noWarningForWiredOutputsOrInputOnlyDevices() {
        for t in [AudioDevice.Transport.builtIn, .usb, .hdmi, .virtual, .unknown] {
            #expect(device(t, latency: 7167).wirelessLatencyWarning == nil)
        }
        #expect(device(.bluetooth, latency: 7167, outputs: 0).wirelessLatencyWarning == nil)
    }
}
