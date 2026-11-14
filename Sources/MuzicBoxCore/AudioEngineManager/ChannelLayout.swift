import CoreAudio
import Foundation

/// The channel layout of the device the AUHAL runs on, as the HAL reports it: its members in stream
/// order with their input/output channel counts, then the taps (whose input channels follow every
/// member's inputs). For a plain device (no aggregate) it is just that device.
///
/// Offsets are always computed from this — never assumed from the order we asked for — because the HAL
/// decides which members are active and how many channels each one exposes.
public struct AggregateLayout: Equatable, Sendable {
    public struct Member: Equatable, Sendable {
        public var uid: String
        public var inputs: Int
        public var outputs: Int
        public init(uid: String, inputs: Int, outputs: Int) {
            self.uid = uid
            self.inputs = inputs
            self.outputs = outputs
        }
    }

    public struct Tap: Equatable, Sendable {
        public var uid: String
        public var channels: Int
        public init(uid: String, channels: Int) {
            self.uid = uid
            self.channels = channels
        }
    }

    public var members: [Member]
    public var taps: [Tap]

    public init(members: [Member], taps: [Tap] = []) {
        self.members = members
        self.taps = taps
    }

    public var totalInputs: Int { members.reduce(0) { $0 + $1.inputs } + taps.reduce(0) { $0 + $1.channels } }
    public var totalOutputs: Int { members.reduce(0) { $0 + $1.outputs } }

    /// First input channel of member `uid` (0-based), nil if it is not a member.
    public func inputBase(ofMember uid: String) -> Int? {
        var base = 0
        for m in members {
            if m.uid == uid { return base }
            base += m.inputs
        }
        return nil
    }

    public func outputBase(ofMember uid: String) -> Int? {
        var base = 0
        for m in members {
            if m.uid == uid { return base }
            base += m.outputs
        }
        return nil
    }

    public func member(_ uid: String) -> Member? { members.first { $0.uid == uid } }

    /// First input channel of tap `uid` (taps follow every member's inputs, in tap order).
    public func inputBase(ofTap uid: String) -> Int? {
        var base = members.reduce(0) { $0 + $1.inputs }
        for t in taps {
            if t.uid.caseInsensitiveCompare(uid) == .orderedSame { return base }
            base += t.channels
        }
        return nil
    }

    public func tap(_ uid: String) -> Tap? { taps.first { $0.uid.caseInsensitiveCompare(uid) == .orderedSame } }

    public var summary: String {
        var parts: [String] = []
        var inBase = 0, outBase = 0
        for m in members {
            parts.append("\(m.uid.split(separator: ":").first.map(String.init) ?? m.uid) in \(Self.range(inBase, m.inputs)) out \(Self.range(outBase, m.outputs))")
            inBase += m.inputs
            outBase += m.outputs
        }
        for t in taps {
            parts.append("tap \(t.uid.prefix(8)) in \(Self.range(inBase, t.channels))")
            inBase += t.channels
        }
        return parts.joined(separator: "; ")
    }

    static func range(_ base: Int, _ n: Int) -> String { n == 0 ? "–" : n == 1 ? "\(base + 1)" : "\(base + 1)–\(base + n)" }
}

/// Where one strip reads in the capture (channels 0 = inactive) and why it might not play.
public struct StripPlan: Equatable, Sendable {
    public var offset: Int
    public var channels: Int
    public var status: String?
    public init(offset: Int = 0, channels: Int = 0, status: String? = nil) {
        self.offset = offset
        self.channels = channels
        self.status = status
    }
    public static let off = StripPlan()
}

/// Pure routing: channel sources + the real layout → capture offsets for each strip and the output
/// offsets of the sub/monitor devices. No Core Audio calls (unit-tested with synthetic layouts).
public enum ChannelPlanner {
    /// - `interfaceUID`: the input device as it appears in the layout (nil = MIC OFF / not opened).
    /// - `tapUIDs`: tap UID for each app source key (`AppInputSource.key`).
    public static func strips(sources: [ChannelSource], micEnabled: Bool, interfaceUID: String?,
                              tapUIDs: [String: String], layout: AggregateLayout) -> [StripPlan] {
        sources.map { source in
            switch source {
            case .off:
                return .off
            case .interface(let first, let stereo):
                guard micEnabled else { return StripPlan(status: "MIC OFF") }
                guard let uid = interfaceUID, let base = layout.inputBase(ofMember: uid), let m = layout.member(uid) else {
                    return StripPlan(status: "Interface chưa có trong I/O")
                }
                let n = stereo ? 2 : 1
                guard first >= 0, first + n <= m.inputs else {
                    return StripPlan(status: "Interface chỉ có \(m.inputs) kênh vào (cần \(first + n))")
                }
                return StripPlan(offset: base + first, channels: n)
            case .app(let app):
                guard app != .off else { return .off }
                guard let tapUID = tapUIDs[app.key] else { return StripPlan(status: "Chưa có tap cho \(app.label)") }
                guard let base = layout.inputBase(ofTap: tapUID), let t = layout.tap(tapUID), t.channels > 0 else {
                    return StripPlan(status: "Tap app không xuất hiện trong thiết bị (\(layout.totalInputs) kênh vào)")
                }
                return StripPlan(offset: base, channels: min(2, t.channels))
            }
        }
    }

    /// Output offset/channel count (≤ 2) of an extra output member (sub, monitor), nil if absent.
    public static func outputs(of uid: String?, layout: AggregateLayout) -> (offset: Int, channels: Int)? {
        guard let uid, let base = layout.outputBase(ofMember: uid), let m = layout.member(uid), m.outputs > 0 else { return nil }
        return (base, min(2, m.outputs))
    }
}

extension AggregateLayout {
    /// Reads the layout of `device`. An aggregate reports its active members
    /// (kAudioAggregateDevicePropertyActiveSubDeviceList) and taps (kAudioAggregateDevicePropertySubTapList);
    /// each member's channels come from its stream configuration, each tap's from kAudioTapPropertyFormat.
    /// `expectedTaps` (ours, in creation order) fill in when the HAL does not list the taps.
    static func read(device: AudioDeviceID, uid: String, expectedTaps: [ProcessTap]) -> AggregateLayout {
        let ids = CA.getArray(device, CA.address(kAudioAggregateDevicePropertyActiveSubDeviceList), of: AudioObjectID.self)
        guard !ids.isEmpty else {
            return AggregateLayout(members: [Member(uid: uid, inputs: CA.channelCount(device, scope: kAudioObjectPropertyScopeInput),
                                                    outputs: CA.channelCount(device, scope: kAudioObjectPropertyScopeOutput))])
        }
        let members = ids.map { id in
            Member(uid: CA.getString(id, CA.address(kAudioDevicePropertyDeviceUID)) ?? "?\(id)",
                   inputs: CA.channelCount(id, scope: kAudioObjectPropertyScopeInput),
                   outputs: CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput))
        }
        var taps = CA.getArray(device, CA.address(kAudioAggregateDevicePropertySubTapList), of: AudioObjectID.self).compactMap { id -> Tap? in
            guard let tuid = CA.getString(id, CA.address(kAudioTapPropertyUID)) else { return nil }
            let fmt = CA.get(id, CA.address(kAudioTapPropertyFormat), as: AudioStreamBasicDescription.self)
            return Tap(uid: tuid, channels: Int(fmt?.mChannelsPerFrame ?? 2))
        }
        // Sub-tap objects may not answer the tap properties: then use our own taps (same order as the
        // tap list we created the aggregate with).
        let known = Set(expectedTaps.map { $0.uid.uppercased() })
        if taps.count != expectedTaps.count || !taps.allSatisfy({ known.contains($0.uid.uppercased()) }) {
            taps = expectedTaps.map { Tap(uid: $0.uid, channels: $0.channelCount ?? 2) }
        }
        return AggregateLayout(members: members, taps: taps)
    }
}
