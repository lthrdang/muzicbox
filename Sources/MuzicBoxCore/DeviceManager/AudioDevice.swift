import CoreAudio
import Foundation

/// Snapshot of one Core Audio device. Value type, safe to pass to UI.
public struct AudioDevice: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let manufacturer: String
    public let transport: Transport
    public let inputChannels: Int
    public let outputChannels: Int
    public let nominalSampleRate: Double
    public let availableSampleRates: [ClosedRange<Double>]
    public let bufferFrameSize: UInt32
    public let bufferFrameSizeRange: ClosedRange<UInt32>?
    /// Device latency + safety offset, in frames, per direction (used in Phase 1 for the latency estimate).
    public let inputLatencyFrames: UInt32
    public let outputLatencyFrames: UInt32
    public let inputSafetyOffset: UInt32
    public let outputSafetyOffset: UInt32
    public let inputStreamLatency: UInt32
    public let outputStreamLatency: UInt32
    public let isHidden: Bool

    /// Hardware-side latency in frames for one direction: device latency + safety offset + stream latency.
    public var inputHardwareLatency: UInt32 { inputLatencyFrames + inputSafetyOffset + inputStreamLatency }
    public var outputHardwareLatency: UInt32 { outputLatencyFrames + outputSafetyOffset + outputStreamLatency }

    /// Warning for the UI when this output is wireless: its delay comes from the link (codec, radio, jitter
    /// buffer), so neither the buffer size nor turning the mic off lowers it. nil for any other transport.
    public var wirelessLatencyWarning: String? {
        guard transport.isWireless, hasOutput else { return nil }
        let ms = nominalSampleRate > 0 ? Double(outputHardwareLatency) / nominalSampleRate * 1000 : 0
        // Some devices report nothing: then say so without a figure rather than "0 ms".
        let delay = ms >= 1 ? String(format: "trễ ~%.0f ms", ms) : "có độ trễ cao"
        return "\(transport.rawValue) \(delay) do thiết bị, giảm buffer không bớt được. Hát/chơi game nên dùng tai nghe dây."
    }

    public var hasInput: Bool { inputChannels > 0 }
    public var hasOutput: Bool { outputChannels > 0 }

    public func supports(sampleRate: Double) -> Bool {
        availableSampleRates.contains { $0.contains(sampleRate) }
    }

    public var sampleRateSummary: String {
        let rates = availableSampleRates.map { r -> String in
            r.lowerBound == r.upperBound ? Self.khz(r.lowerBound) : "\(Self.khz(r.lowerBound))–\(Self.khz(r.upperBound))"
        }
        return rates.isEmpty ? "?" : rates.joined(separator: ", ")
    }

    static func khz(_ hz: Double) -> String {
        let k = hz / 1000
        return k == k.rounded() ? "\(Int(k))k" : String(format: "%.1fk", k)
    }

    public enum Transport: String, Sendable {
        case builtIn = "Built-in"
        case usb = "USB"
        case bluetooth = "Bluetooth"
        case bluetoothLE = "Bluetooth LE"
        case hdmi = "HDMI"
        case displayPort = "DisplayPort"
        case thunderbolt = "Thunderbolt"
        case aggregate = "Aggregate"
        case virtual = "Virtual"
        case airPlay = "AirPlay"
        case pci = "PCI"
        case firewire = "FireWire"
        case avb = "AVB"
        case continuityCapture = "Continuity"
        case unknown = "Unknown"

        public var isWireless: Bool { self == .bluetooth || self == .bluetoothLE || self == .airPlay }

        public init(code: UInt32) {
            switch code {
            case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
            case kAudioDeviceTransportTypeUSB: self = .usb
            case kAudioDeviceTransportTypeBluetooth: self = .bluetooth
            case kAudioDeviceTransportTypeBluetoothLE: self = .bluetoothLE
            case kAudioDeviceTransportTypeHDMI: self = .hdmi
            case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
            case kAudioDeviceTransportTypeThunderbolt: self = .thunderbolt
            case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: self = .aggregate
            case kAudioDeviceTransportTypeVirtual: self = .virtual
            case kAudioDeviceTransportTypeAirPlay: self = .airPlay
            case kAudioDeviceTransportTypePCI: self = .pci
            case kAudioDeviceTransportTypeFireWire: self = .firewire
            case kAudioDeviceTransportTypeAVB: self = .avb
            case kAudioDeviceTransportTypeContinuityCaptureWired,
                 kAudioDeviceTransportTypeContinuityCaptureWireless: self = .continuityCapture
            default: self = .unknown
            }
        }
    }
}

extension AudioDevice {
    /// Reads every property of `id` from the HAL. Returns nil if the device vanished or has no UID.
    static func load(_ id: AudioDeviceID) -> AudioDevice? {
        guard let uid = CA.getString(id, CA.address(kAudioDevicePropertyDeviceUID)) else { return nil }
        let name = CA.getString(id, CA.address(kAudioObjectPropertyName)) ?? "Unknown device"
        let maker = CA.getString(id, CA.address(kAudioObjectPropertyManufacturer)) ?? ""
        let transport = CA.get(id, CA.address(kAudioDevicePropertyTransportType), as: UInt32.self) ?? 0
        let rate = CA.get(id, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self) ?? 0
        let rates = CA.getArray(id, CA.address(kAudioDevicePropertyAvailableNominalSampleRates), of: AudioValueRange.self)
            .map { $0.mMinimum...max($0.mMinimum, $0.mMaximum) }
        let buf = CA.get(id, CA.address(kAudioDevicePropertyBufferFrameSize), as: UInt32.self) ?? 0
        let bufRange = CA.get(id, CA.address(kAudioDevicePropertyBufferFrameSizeRange), as: AudioValueRange.self)
            .map { UInt32($0.mMinimum)...UInt32(max($0.mMinimum, $0.mMaximum)) }
        let inScope = kAudioObjectPropertyScopeInput
        let outScope = kAudioObjectPropertyScopeOutput
        let hidden = (CA.get(id, CA.address(kAudioDevicePropertyIsHidden), as: UInt32.self) ?? 0) != 0

        return AudioDevice(
            id: id,
            uid: uid,
            name: name,
            manufacturer: maker,
            transport: .init(code: transport),
            inputChannels: CA.channelCount(id, scope: inScope),
            outputChannels: CA.channelCount(id, scope: outScope),
            nominalSampleRate: rate,
            availableSampleRates: rates,
            bufferFrameSize: buf,
            bufferFrameSizeRange: bufRange,
            inputLatencyFrames: CA.get(id, CA.address(kAudioDevicePropertyLatency, inScope), as: UInt32.self) ?? 0,
            outputLatencyFrames: CA.get(id, CA.address(kAudioDevicePropertyLatency, outScope), as: UInt32.self) ?? 0,
            inputSafetyOffset: CA.get(id, CA.address(kAudioDevicePropertySafetyOffset, inScope), as: UInt32.self) ?? 0,
            outputSafetyOffset: CA.get(id, CA.address(kAudioDevicePropertySafetyOffset, outScope), as: UInt32.self) ?? 0,
            inputStreamLatency: CA.streamLatency(id, scope: inScope),
            outputStreamLatency: CA.streamLatency(id, scope: outScope),
            isHidden: hidden
        )
    }
}

extension AudioDevice {
    /// kAudioDevicePropertyDeviceIsRunningSomewhere: the device does IO for some process (any direction).
    /// Used to verify MIC OFF (the mic device must not be running). nil = unreadable.
    public static func isRunningSomewhere(_ id: AudioDeviceID) -> Bool? {
        CA.isRunningSomewhere(id)
    }
}
