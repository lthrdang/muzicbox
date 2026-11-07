import CoreAudio
import Foundation

/// A private (process-only, invisible to other apps) aggregate device combining the mic and the
/// speakers into one clock domain, so AVAudioEngine can run input and output on a single AUHAL.
///
/// - The output device is the main sub-device = master clock (speakers never get resampled).
/// - The mic gets drift compensation: Core Audio resamples it slightly to follow the output clock,
///   so the two clocks can't slowly drift apart (no clicks, no growing latency on long runs).
/// - Private aggregates disappear automatically if the process dies; we also destroy it on stop/quit.
public final class AggregateDevice {
    public static let uidPrefix = "local.livemic.aggregate."

    public let id: AudioDeviceID
    public let uid: String
    public let inputUID: String
    public let outputUID: String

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

    private init(id: AudioDeviceID, uid: String, inputUID: String, outputUID: String) {
        self.id = id
        self.uid = uid
        self.inputUID = inputUID
        self.outputUID = outputUID
    }

    /// `tapUID`: an app-audio process tap to add; its channels come after all sub-device inputs.
    /// `subUID`: an extra output device (sub out), last in the list, drift-compensated.
    public static func create(inputUID: String, outputUID: String, tapUID: String? = nil, subUID: String? = nil) throws -> AggregateDevice {
        let uid = uidPrefix + UUID().uuidString
        var subs: [[String: Any]] = [[kAudioSubDeviceUIDKey: outputUID, kAudioSubDeviceDriftCompensationKey: 0]]
        if inputUID != outputUID {
            subs.append([kAudioSubDeviceUIDKey: inputUID, kAudioSubDeviceDriftCompensationKey: 1])
        }
        if let subUID, subUID != outputUID, subUID != inputUID {
            subs.append([kAudioSubDeviceUIDKey: subUID, kAudioSubDeviceDriftCompensationKey: 1])
        }
        var description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MuzicBox (private)",
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceClockDeviceKey: outputUID,
            // Order matters for channel layout: output first (its outputs become aggregate outs 1-2),
            // then the mic (its inputs follow the output device's inputs, if it has any).
            kAudioAggregateDeviceSubDeviceListKey: subs,
        ]
        if let tapUID {
            description[kAudioAggregateDeviceTapListKey] = [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: 1]]
            description[kAudioAggregateDeviceTapAutoStartKey] = 1
        }
        var id = AudioDeviceID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
        guard status == noErr, id != kAudioObjectUnknown else { throw Failure.create(status) }
        return AggregateDevice(id: id, uid: uid, inputUID: inputUID, outputUID: outputUID)
    }

    /// The HAL publishes a new aggregate asynchronously; wait until it reports channels in both directions.
    public func waitUntilReady(timeout: TimeInterval = 2.0) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let alive = (CA.get(id, CA.address(kAudioDevicePropertyDeviceIsAlive), as: UInt32.self) ?? 0) != 0
            if alive,
               CA.channelCount(id, scope: kAudioObjectPropertyScopeInput) > 0,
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
