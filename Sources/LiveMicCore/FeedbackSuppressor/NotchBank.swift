import Foundation

/// One active notch as the UI sees it.
public struct NotchInfo: Equatable, Identifiable, Sendable {
    public var slot: Int
    public var frequency: Float
    /// Target depth (≤ 0 dB).
    public var depthDb: Float
    public var q: Float
    public var isFixed: Bool
    public var hits: Int
    public var id: Int { slot }
}

/// What the audio-thread filter must do for one slot.
public enum SlotCommand: Equatable, Sendable {
    case assign(slot: Int, frequency: Float, depthDb: Float, q: Float)
    case depth(slot: Int, depthDb: Float)
    case clear(slot: Int)
}

/// Decides where notches go and how deep they are. Pure logic (no audio, no threads) so it can be
/// tested offline. Time is counted in detector frames.
///
/// - A detection near an existing notch deepens it by `stepDb` (down to −maxDepth).
/// - Otherwise a free slot gets a new notch at −stepDb. With no free slot, the oldest live notch is reused.
/// - Live notches release (+stepDb every 2 s) after `liveReleaseSeconds` without a hit. Fixed notches stay.
/// - In learning ("Ring out") mode new/hit notches become fixed.
public final class NotchBank {
    public static let slotCount = 12
    public private(set) var slots: [NotchInfo?] = Array(repeating: nil, count: NotchBank.slotCount)
    public var params: ChainSettings.Feedback
    public var learning = false
    /// Detector frames per second (sampleRate / hop).
    public let framesPerSecond: Double

    private var lastHit: [Int] = Array(repeating: 0, count: NotchBank.slotCount)
    private var lastRelease: [Int] = Array(repeating: 0, count: NotchBank.slotCount)
    private var assignedAt: [Int] = Array(repeating: 0, count: NotchBank.slotCount)
    public private(set) var detections = 0
    public private(set) var maxedOut = 0

    public init(params: ChainSettings.Feedback, framesPerSecond: Double) {
        self.params = params
        self.framesPerSecond = framesPerSecond
    }

    public var active: [NotchInfo] { slots.compactMap { $0 } }
    public var fixed: [ChainSettings.FixedNotch] {
        active.filter(\.isFixed).sorted { $0.frequency < $1.frequency }
            .map { ChainSettings.FixedNotch(frequency: $0.frequency, depthDb: $0.depthDb, q: $0.q) }
    }

    /// Reacts to one detection at detector frame `frame`.
    public func handle(_ d: FeedbackDetection, frame: Int) -> [SlotCommand] {
        detections += 1
        let f = d.frequency
        // Existing notch close enough (within its own −3 dB bandwidth, at least 3 Hz)?
        if let i = slots.indices.filter({ slots[$0] != nil })
            .min(by: { abs(slots[$0]!.frequency - f) < abs(slots[$1]!.frequency - f) }),
           var n = slots[i], abs(n.frequency - f) <= max(3, n.frequency / n.q) {
            lastHit[i] = frame
            n.hits += 1
            if learning { n.isFixed = true }
            let deeper = max(-params.maxDepthDb, n.depthDb - params.stepDb)
            if deeper == n.depthDb { maxedOut += 1 }
            n.depthDb = deeper
            slots[i] = n
            return [.depth(slot: i, depthDb: deeper)]
        }
        guard let i = freeSlot() else { return [] }
        let n = NotchInfo(slot: i, frequency: f, depthDb: -params.stepDb, q: params.q, isFixed: learning, hits: 1)
        slots[i] = n
        lastHit[i] = frame
        lastRelease[i] = frame
        assignedAt[i] = frame
        return [.assign(slot: i, frequency: f, depthDb: n.depthDb, q: n.q)]
    }

    /// Releases idle live notches. Call once per detector frame.
    public func tick(frame: Int) -> [SlotCommand] {
        let idle = Int(Double(params.liveReleaseSeconds) * framesPerSecond)
        let every = Int(2 * framesPerSecond)
        var out: [SlotCommand] = []
        for i in slots.indices {
            guard var n = slots[i], !n.isFixed else { continue }
            guard frame - lastHit[i] >= idle, frame - lastRelease[i] >= every else { continue }
            lastRelease[i] = frame
            n.depthDb += params.stepDb
            if n.depthDb >= -0.01 {
                slots[i] = nil
                out.append(.clear(slot: i))
            } else {
                slots[i] = n
                out.append(.depth(slot: i, depthDb: n.depthDb))
            }
        }
        return out
    }

    /// Replaces the fixed notches (e.g. from a preset). Live notches are kept where room allows.
    /// No-op when the set is unchanged, so echoing our own learned notches back costs nothing.
    public func setFixed(_ notches: [ChainSettings.FixedNotch], frame: Int) -> [SlotCommand] {
        guard notches != fixed else { return [] }
        // Diff, don't rebuild: notches that stay keep their filter running (no momentary loss of
        // protection); only removed ones are cleared and only new ones are assigned.
        var out: [SlotCommand] = []
        var remaining = Array(notches.prefix(Self.slotCount))
        for i in slots.indices {
            guard var n = slots[i], n.isFixed else { continue }
            if let j = remaining.firstIndex(where: { abs($0.frequency - n.frequency) < 0.01 && $0.q == n.q }) {
                if remaining[j].depthDb != n.depthDb {
                    n.depthDb = remaining[j].depthDb
                    slots[i] = n
                    out.append(.depth(slot: i, depthDb: n.depthDb))
                }
                remaining.remove(at: j)
            } else {
                slots[i] = nil
                out.append(.clear(slot: i))
            }
        }
        for n in remaining {
            guard let i = freeSlot(evictLive: true) else { break }
            slots[i] = NotchInfo(slot: i, frequency: n.frequency, depthDb: n.depthDb, q: n.q, isFixed: true, hits: 0)
            assignedAt[i] = frame
            lastHit[i] = frame
            out.append(.assign(slot: i, frequency: n.frequency, depthDb: n.depthDb, q: n.q))
        }
        return out
    }

    public func remove(slot: Int) -> [SlotCommand] {
        guard slots.indices.contains(slot), slots[slot] != nil else { return [] }
        slots[slot] = nil
        return [.clear(slot: slot)]
    }

    public func reset(includeFixed: Bool) -> [SlotCommand] {
        var out: [SlotCommand] = []
        for i in slots.indices where slots[i] != nil && (includeFixed || slots[i]?.isFixed == false) {
            slots[i] = nil
            out.append(.clear(slot: i))
        }
        if includeFixed { detections = 0; maxedOut = 0 }
        return out
    }

    private func freeSlot(evictLive: Bool = true) -> Int? {
        if let i = slots.firstIndex(where: { $0 == nil }) { return i }
        guard evictLive else { return nil }
        // Reuse the live notch that was hit longest ago.
        return slots.indices.filter { slots[$0]?.isFixed == false }.min { lastHit[$0] < lastHit[$1] }
    }
}
