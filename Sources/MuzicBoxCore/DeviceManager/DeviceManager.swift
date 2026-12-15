import CoreAudio
import Foundation
import Observation

/// Enumerates Core Audio devices and keeps the list current when devices are plugged/unplugged
/// or the system default changes. All work happens on the main queue.
@Observable
public final class DeviceManager {
    public private(set) var devices: [AudioDevice] = []
    public private(set) var defaultInputID: AudioDeviceID = kAudioObjectUnknown
    public private(set) var defaultOutputID: AudioDeviceID = kAudioObjectUnknown
    /// Increments on every hardware change; handy for logs / UI.
    public private(set) var changeCount = 0

    /// Selected devices are tracked by UID (stable across reconnects; AudioDeviceID is not).
    public var selectedInputUID: String? { didSet { countPick(oldValue, selectedInputUID) } }
    public var selectedOutputUID: String? { didSet { countPick(oldValue, selectedOutputUID) } }
    /// Counts main input/output changes made by the app or the user, not the automatic fallback in
    /// `refresh()` when a selected device disappears (sleep can drop several devices one by one).
    public private(set) var selectionPicks = 0
    @ObservationIgnored private var autoSelecting = false
    /// Sub out device (must differ from the main output). Kept even while unplugged.
    public var selectedSubOutputUID: String?
    /// Monitor out device (headphones / wedge; must differ from the main output and the sub). Kept even
    /// while unplugged.
    public var selectedMonitorOutputUID: String?

    public var inputDevices: [AudioDevice] { devices.filter { $0.hasInput && !$0.isHidden } }
    public var outputDevices: [AudioDevice] { devices.filter { $0.hasOutput && !$0.isHidden } }

    public var selectedInput: AudioDevice? { devices.first { $0.uid == selectedInputUID } }
    public var selectedOutput: AudioDevice? { devices.first { $0.uid == selectedOutputUID } }
    public var selectedSubOutput: AudioDevice? { devices.first { $0.uid == selectedSubOutputUID && $0.hasOutput } }
    public var selectedMonitorOutput: AudioDevice? { devices.first { $0.uid == selectedMonitorOutputUID && $0.hasOutput } }

    /// Called after every refresh (on main). Phase 1 uses it to rebuild the engine if a selected device vanished.
    @ObservationIgnored public var onDevicesChanged: (() -> Void)?

    @ObservationIgnored private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    public init(listen: Bool = true) {
        refresh()
        if listen { installListeners() }
    }

    deinit {
        for (address, block) in listeners {
            var a = address
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.main, block)
        }
    }

    /// Self-test only: devices treated as unplugged, to drive the real loss/return path without hardware.
    @ObservationIgnored public var simulatedUnplugged: Set<String> = [] {
        didSet { refresh() }
    }

    public func refresh() {
        devices = Self.fetchDevices().filter { !simulatedUnplugged.contains($0.uid) }
        defaultInputID = Self.defaultDevice(input: true)
        defaultOutputID = Self.defaultDevice(input: false)
        changeCount += 1

        autoSelecting = true
        // A chosen device that was unplugged stays chosen (it comes back by itself when plugged in
        // again); only no choice at all falls back to the system default.
        selectedInputUID = Self.resolveSelection(selectedInputUID, devices: devices, input: true,
                                                 fallback: devices.first { $0.id == defaultInputID }?.uid ?? inputDevices.first?.uid)
        selectedOutputUID = Self.resolveSelection(selectedOutputUID, devices: devices, input: false,
                                                  fallback: devices.first { $0.id == defaultOutputID }?.uid ?? outputDevices.first?.uid)
        autoSelecting = false
        onDevicesChanged?()
    }

    private func countPick(_ old: String?, _ new: String?) {
        if old != new && !autoSelecting { selectionPicks += 1 }
    }

    public static func fetchDevices() -> [AudioDevice] {
        let ids = CA.getArray(
            AudioObjectID(kAudioObjectSystemObject),
            CA.address(kAudioHardwarePropertyDevices),
            of: AudioDeviceID.self
        )
        // Our own private aggregate is an implementation detail — never list it.
        return ids.compactMap(AudioDevice.load).filter { !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }
    }

    public func device(uid: String?) -> AudioDevice? { devices.first { $0.uid == uid } }

    public var inputMissing: Bool { selectedInputUID != nil && selectedInput == nil }
    public var outputMissing: Bool { selectedOutputUID != nil && selectedOutput == nil }

    static func resolveSelection(_ selected: String?, devices: [AudioDevice], input: Bool, fallback: String?) -> String? {
        guard let selected else { return fallback }
        guard let device = devices.first(where: { $0.uid == selected }) else { return selected }
        return (input ? device.hasInput : device.hasOutput) ? selected : fallback
    }

    public static func defaultDevice(input: Bool) -> AudioDeviceID {
        let selector = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        return CA.get(AudioObjectID(kAudioObjectSystemObject), CA.address(selector), as: AudioDeviceID.self)
            ?? kAudioObjectUnknown
    }

    private func installListeners() {
        let selectors = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDefaultOutputDevice,
        ]
        for selector in selectors {
            var address = CA.address(selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.refresh()
            }
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block
            )
            if status == noErr { listeners.append((address, block)) }
        }
    }

    /// Plain-text dump for logs and `MuzicBox --list-devices`.
    public static func describe(_ devices: [AudioDevice]) -> String {
        let defIn = defaultDevice(input: true)
        let defOut = defaultDevice(input: false)
        var lines: [String] = []
        for d in devices {
            var tags: [String] = []
            if d.id == defIn { tags.append("default-in") }
            if d.id == defOut { tags.append("default-out") }
            if d.isHidden { tags.append("hidden") }
            lines.append("[\(d.id)] \(d.name) — \(d.manufacturer) (\(d.transport.rawValue))\(tags.isEmpty ? "" : " [" + tags.joined(separator: ", ") + "]")")
            lines.append("    uid: \(d.uid)")
            lines.append("    in: \(d.inputChannels) ch, out: \(d.outputChannels) ch")
            lines.append("    rate: \(AudioDevice.khz(d.nominalSampleRate)) (supports \(d.sampleRateSummary))")
            let range = d.bufferFrameSizeRange.map { "\($0.lowerBound)–\($0.upperBound)" } ?? "?"
            lines.append("    buffer: \(d.bufferFrameSize) frames (range \(range))")
            lines.append("    latency in/out: \(d.inputLatencyFrames)/\(d.outputLatencyFrames) frames, safety in/out: \(d.inputSafetyOffset)/\(d.outputSafetyOffset), stream in/out: \(d.inputStreamLatency)/\(d.outputStreamLatency)")
        }
        return lines.joined(separator: "\n")
    }
}
