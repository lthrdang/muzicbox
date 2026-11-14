import CoreAudio
import Foundation

/// A private (process-only, invisible to other apps) aggregate device combining the mic and the
/// speakers into one clock domain, so AVAudioEngine can run input and output on a single AUHAL.
///
/// - The output device is the main sub-device = master clock (speakers never get resampled).
/// - The mic gets drift compensation: Core Audio resamples it slightly to follow the output clock,
///   so the two clocks can't slowly drift apart (no clicks, no growing latency on long runs).
/// - Private aggregates disappear automatically if the process dies; we also destroy it on stop/quit.
/// - MIC OFF: the mic is not a sub-device at all (`inputUID` nil), so nothing can open it.
public final class AggregateDevice {
    public static let uidPrefix = "local.muzicbox.aggregate."

    public let id: AudioDeviceID
    public let uid: String
    /// nil = no mic in the aggregate (MIC OFF).
    public let inputUID: String?
    public let outputUID: String
    /// Whether the aggregate is expected to have input channels (a mic and/or a tap).
    public let expectsInput: Bool

    public enum Failure: LocalizedError {
        case create(OSStatus)
        case notReady

        public var errorDescription: String? {
            switch self {
            case .create(let s): return "Không tạo được Aggregate Device (OSStatus \(s) '\(CA.fourCC(UInt32(bitPattern: s)))')."
            case .notReady: return "Aggregate Device không sẵn sàng sau khi tạo."
            }
        }
    }

    private init(id: AudioDeviceID, uid: String, inputUID: String?, outputUID: String, expectsInput: Bool) {
        self.id = id
        self.uid = uid
        self.inputUID = inputUID
        self.outputUID = outputUID
        self.expectsInput = expectsInput
    }

    /// `inputUID`: the mic device, nil when MIC is OFF (then it is left out entirely).
    /// `tapUID`: an app-audio process tap to add; its channels come after all sub-device inputs.
    /// `subUID`: an extra output device (sub out), last in the list, drift-compensated.
    public static func create(inputUID: String?, outputUID: String, tapUID: String? = nil, subUID: String? = nil) throws -> AggregateDevice {
        try create(inputUID: inputUID, outputUID: outputUID, tapUIDs: tapUID.map { [$0] } ?? [], subUID: subUID, monitorUID: nil)
    }

    /// Mixer form: any number of taps (one per distinct app source, in channel order) and an optional
    /// monitor output device after the sub. Every member except the output is drift-compensated.
    public static func create(inputUID: String?, outputUID: String, tapUIDs: [String], subUID: String?,
                              monitorUID: String?) throws -> AggregateDevice {
        let uid = uidPrefix + UUID().uuidString
        let desc = description(uid: uid, inputUID: inputUID, outputUID: outputUID, tapUIDs: tapUIDs, subUID: subUID,
                               monitorUID: monitorUID)
        var id = AudioDeviceID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &id)
        guard status == noErr, id != kAudioObjectUnknown else { throw Failure.create(status) }
        return AggregateDevice(id: id, uid: uid, inputUID: inputUID, outputUID: outputUID,
                               expectsInput: inputUID != nil || !tapUIDs.isEmpty)
    }

    /// The dictionary passed to AudioHardwareCreateAggregateDevice (separate so tests can check it).
    static func description(uid: String, inputUID: String?, outputUID: String, tapUID: String?, subUID: String?) -> [String: Any] {
        description(uid: uid, inputUID: inputUID, outputUID: outputUID, tapUIDs: tapUID.map { [$0] } ?? [], subUID: subUID,
                    monitorUID: nil)
    }

    static func description(uid: String, inputUID: String?, outputUID: String, tapUIDs: [String], subUID: String?,
                            monitorUID: String?) -> [String: Any] {
        var subs: [[String: Any]] = [[kAudioSubDeviceUIDKey: outputUID, kAudioSubDeviceDriftCompensationKey: 0]]
        var listed: Set<String> = [outputUID]
        // A device is listed once even when it plays several roles (e.g. the interface = mic + monitor
        // headphones): channel offsets come from the real layout afterwards, not from this order.
        for member in [inputUID, subUID, monitorUID].compactMap({ $0 }) where !listed.contains(member) {
            subs.append([kAudioSubDeviceUIDKey: member, kAudioSubDeviceDriftCompensationKey: 1])
            listed.insert(member)
        }
        var description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MuzicBox (private)",
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceClockDeviceKey: outputUID,
            // Order matters for channel layout: output first (its outputs become aggregate outs 1-2),
            // then the mic, sub and monitor; taps' inputs come after every device's inputs.
            kAudioAggregateDeviceSubDeviceListKey: subs,
        ]
        if !tapUIDs.isEmpty {
            description[kAudioAggregateDeviceTapListKey] = tapUIDs.map { [kAudioSubTapUIDKey: $0, kAudioSubTapDriftCompensationKey: 1] }
            // No tap auto-start: with it the aggregate's IO only runs while a tapped app is playing, so
            // with no app audio the whole mixer (mic included) stands still. Our AUHAL starts the IO.
            description[kAudioAggregateDeviceTapAutoStartKey] = 0
        }
        return description
    }

    /// The HAL publishes a new aggregate asynchronously; wait until it reports output channels, and
    /// input channels too when some are expected (mic and/or tap). MIC OFF without a tap has none.
    public func waitUntilReady(timeout: TimeInterval = 2.0) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let alive = (CA.get(id, CA.address(kAudioDevicePropertyDeviceIsAlive), as: UInt32.self) ?? 0) != 0
            if alive,
               !expectsInput || CA.channelCount(id, scope: kAudioObjectPropertyScopeInput) > 0,
               CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput) > 0 {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure.notReady
    }

    /// UIDs of the sub-devices as the HAL sees them (for the debug log).
    public var subDeviceUIDs: [String] {
        CA.getStringArray(id, CA.address(kAudioAggregateDevicePropertyFullSubDeviceList))
    }

    /// Whether drift compensation is actually on for the mic sub-device.
    public var inputDriftCompensationEnabled: Bool? {
        guard let inputUID else { return nil }
        return driftCompensationEnabled(uid: inputUID)
    }

    /// Whether drift compensation is actually on for the sub-device `uid`.
    public func driftCompensationEnabled(uid: String) -> Bool? {
        let inputUID = uid
        // Sub-device properties live on the aggregate's owned sub-device objects.
        let subs = CA.getArray(id, CA.address(kAudioObjectPropertyOwnedObjects), of: AudioObjectID.self)
        for sub in subs where CA.getString(sub, CA.address(kAudioDevicePropertyDeviceUID)) == inputUID {
            if let v = CA.get(sub, CA.address(kAudioSubDevicePropertyDriftCompensation), as: UInt32.self) {
                return v != 0
            }
        }
        return nil
    }

    public func destroy() {
        AudioHardwareDestroyAggregateDevice(id)
    }
}
