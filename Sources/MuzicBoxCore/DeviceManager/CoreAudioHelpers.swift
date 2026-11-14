import CoreAudio
import Foundation

/// Thin, typed wrappers around `AudioObjectGetPropertyData`.
/// Main-thread / control-thread only — never call from the render thread.
enum CA {
    static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var a = address
        return AudioObjectHasProperty(object, &a)
    }

    /// Reads a fixed-size scalar/struct property.
    static func get<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, as _: T.Type) -> T? {
        var a = address
        guard AudioObjectHasProperty(object, &a) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { raw.deallocate() }
        let status = AudioObjectGetPropertyData(object, &a, 0, nil, &size, raw)
        guard status == noErr else { return nil }
        return raw.load(as: T.self)
    }

    /// Reads a variable-length array property.
    static func getArray<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, of _: T.Type) -> [T] {
        var a = address
        guard AudioObjectHasProperty(object, &a) else { return [] }
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            let status = AudioObjectGetPropertyData(object, &a, 0, nil, &size, buffer.baseAddress!)
            initialized = status == noErr ? Int(size) / MemoryLayout<T>.stride : 0
        }
    }

    /// Writes a fixed-size property. Returns the OSStatus.
    @discardableResult
    static func set<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> OSStatus {
        var a = address
        return withUnsafePointer(to: value) {
            AudioObjectSetPropertyData(object, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
    }

    /// Largest kAudioStreamPropertyLatency among the device's streams in one direction (frames).
    static func streamLatency(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> UInt32 {
        let streams = getArray(device, address(kAudioDevicePropertyStreams, scope), of: AudioStreamID.self)
        return streams.compactMap { get($0, address(kAudioStreamPropertyLatency), as: UInt32.self) }.max() ?? 0
    }

    static func getStringArray(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> [String] {
        var a = address
        guard AudioObjectHasProperty(object, &a) else { return [] }
        var value: Unmanaged<CFArray>?
        var size = UInt32(MemoryLayout<Unmanaged<CFArray>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0) }
        guard status == noErr, let v = value else { return [] }
        return (v.takeRetainedValue() as? [String]) ?? []
    }

    static func getString(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> String? {
        var a = address
        guard AudioObjectHasProperty(object, &a) else { return nil }
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0)
        }
        guard status == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    /// Total channel count for a scope, from kAudioDevicePropertyStreamConfiguration.
    static func channelCount(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope)
        guard AudioObjectHasProperty(device, &a) else { return 0 }
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func isRunningSomewhere(_ device: AudioDeviceID) -> Bool? {
        get(device, address(kAudioDevicePropertyDeviceIsRunningSomewhere), as: UInt32.self).map { $0 != 0 }
    }

    static func fourCC(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return String(bytes: bytes, encoding: .ascii) ?? "\(value)"
        }
        return "\(value)"
    }
}
