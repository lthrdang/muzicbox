import Foundation

/// The Mac's volume keys (F10/F11/F12 or the Touch Bar / keyboard media keys), as they arrive in an
/// `NSEvent.systemDefined` event (subtype 8, the key in `data1`).
public enum MediaKey: Equatable, Sendable {
    case volumeUp, volumeDown, mute

    /// NX_KEYTYPE_SOUND_UP = 0, NX_KEYTYPE_SOUND_DOWN = 1, NX_KEYTYPE_MUTE = 7.
    public init?(keyType: Int) {
        switch keyType {
        case 0: self = .volumeUp
        case 1: self = .volumeDown
        case 7: self = .mute
        default: return nil
        }
    }

    /// Decodes `data1` of a subtype-8 system-defined event: key type, key down (vs. up), auto-repeat.
    public static func decode(data1: Int) -> (key: MediaKey, down: Bool, isRepeat: Bool)? {
        guard let key = MediaKey(keyType: (data1 & 0xFFFF_0000) >> 16) else { return nil }
        let flags = data1 & 0xFFFF
        return (key, (flags & 0xFF00) >> 8 == 0x0A, flags & 0x1 != 0)
    }

    public static let masterRange: ClosedRange<Float> = -60...0
    public static let step: Float = 2
    public static let fineStep: Float = 0.5

    /// Next master level for a volume key: snaps to the step grid first (so −23.3 → −22 / −24),
    /// never above 0 dB, never below −60 dB.
    public static func nextMaster(_ db: Float, up: Bool, fine: Bool) -> Float {
        let s = fine ? fineStep : step
        let cur = db.isFinite ? min(masterRange.upperBound, max(masterRange.lowerBound, db)) : masterRange.lowerBound
        let grid = cur / s
        let snapped = (abs(grid - grid.rounded()) < 0.001) ? grid.rounded() : (up ? grid.rounded(.down) : grid.rounded(.up))
        let next = (snapped + (up ? 1 : -1)) * s
        return min(masterRange.upperBound, max(masterRange.lowerBound, next))
    }
}
