import CMuzicBoxDSP
import Foundation

/// What the UI and the remote show for automatic key detection.
public struct KeySnapshot: Equatable, Sendable {
    public enum Status: String, Sendable {
        /// No channel has autotune + auto key on, or the engine is not running.
        case off
        /// Auto key is on but no channel listens to an app (nothing to analyse).
        case noSource
        /// Analysing; no lock yet (or the song changed and the previous lock was dropped).
        case listening
        /// `lockedKey` drives the autotune of the auto-key channels.
        case locked
    }

    public var status: Status
    /// Current best estimate, 0 = C … 11 = B (may differ from the lock while listening). Nil without enough music.
    public var key: Int?
    public var minor: Bool
    /// 0…1.
    public var confidence: Float
    /// The lock the autotune follows (nil while listening).
    public var lockedKey: Int?
    public var lockedMinor: Bool

    public init(status: Status, key: Int? = nil, minor: Bool = false, confidence: Float = 0,
                lockedKey: Int? = nil, lockedMinor: Bool = false) {
        self.status = status
        self.key = key
        self.minor = minor
        self.confidence = confidence
        self.lockedKey = lockedKey
        self.lockedMinor = lockedMinor
    }

    public static let off = KeySnapshot(status: .off)
    public static let noSource = KeySnapshot(status: .noSource)
    public static let listening = KeySnapshot(status: .listening)

    public var lock: KeyStabilizer.Lock? { lockedKey.map { KeyStabilizer.Lock(key: $0, minor: lockedMinor) } }

    // MARK: Labels

    /// Label parts of one key for the UI.
    public struct Label: Equatable, Sendable {
        /// `TuneScale.noteNames` entry of the tonic ("A", "F♯", "B♭").
        public var note: String
        public var minor: Bool
        /// User-facing mode name (like `TuneScale.label`): "trưởng" / "thứ".
        public var mode: String
        /// Note and mode, e.g. "A thứ".
        public var text: String { note + " " + mode }
    }

    public static func noteName(_ key: Int) -> String { TuneScale.noteNames[((key % 12) + 12) % 12] }
    /// User-facing (Vietnamese) mode name, same wording as `TuneScale.label`.
    public static func modeLabel(minor: Bool) -> String { minor ? "thứ" : "trưởng" }
    /// Developer (English) name for logs: "A minor".
    public static func logName(key: Int, minor: Bool) -> String { noteName(key) + (minor ? " minor" : " major") }

    public static func label(key: Int, minor: Bool) -> Label {
        Label(note: noteName(key), minor: minor, mode: modeLabel(minor: minor))
    }

    /// Label of the current estimate (nil without one).
    public var estimateLabel: Label? { key.map { Self.label(key: $0, minor: minor) } }
    /// Label of the lock (nil while listening).
    public var lockedLabel: Label? { lockedKey.map { Self.label(key: $0, minor: lockedMinor) } }
}

// MARK: - Lock → autotune settings

public enum AutoKey {
    /// Scale for a detected key: major → `.major`, minor → `.minor`; a pentatonic scale stays pentatonic
    /// (of the detected mode); `.chromatic` becomes major/minor.
    public static func scale(for lock: KeyStabilizer.Lock, current: TuneScale) -> TuneScale {
        if isPentatonic(current) { return lock.minor ? .minorPentatonic : .majorPentatonic }
        return lock.minor ? .minor : .major
    }

    /// `t` with key and scale following `lock` (everything else unchanged).
    public static func applying(_ lock: KeyStabilizer.Lock, to t: ChainSettings.AutoTune) -> ChainSettings.AutoTune {
        var out = t
        out.key = ((lock.key % 12) + 12) % 12
        out.scale = scale(for: lock, current: t.scale)
        return out
    }

    static func isPentatonic(_ s: TuneScale) -> Bool { s == .majorPentatonic || s == .minorPentatonic }

    /// Channels whose autotune runs (the first `maxTuneChannels` with autotune on) and has auto key on.
    public static func channels(in mixer: MixerSettings) -> [Int] {
        Array(mixer.tuneChannels.prefix(MixerSettings.maxTuneChannels)).filter { mixer.channels[$0].autotune.autoKey }
    }
}

extension MixerSettings {
    /// Equality for "is the preset modified?": on a channel where both scenes have auto key on, the key
    /// and the mode (chromatic/major/minor, or which pentatonic) are written by the detector, not by the
    /// user, so they are ignored. Whether the scale is pentatonic still counts: that is the user's choice
    /// and auto key keeps it.
    public func matchesIgnoringDetectedKey(_ other: MixerSettings) -> Bool {
        guard channels.count == other.channels.count else { return self == other }
        var o = other
        for i in channels.indices where channels[i].autotune.autoKey && o.channels[i].autotune.autoKey {
            o.channels[i].autotune.key = channels[i].autotune.key
            if AutoKey.isPentatonic(channels[i].autotune.scale) == AutoKey.isPentatonic(o.channels[i].autotune.scale) {
                o.channels[i].autotune.scale = channels[i].autotune.scale
            }
        }
        return self == o
    }
}

// MARK: - Analysis core (pure, injected clock)

/// Drains the key ring into a `KeyDetector`, updates a `KeyStabilizer` and builds snapshots. Not
/// thread-safe: one serial queue (or a test) owns it. Ring access is injected, time is passed in.
final class KeyTrackerCore {
    let detector: KeyDetector
    private(set) var stabilizer = KeyStabilizer()
    private(set) var readPos: UInt64 = 0
    /// Ring capacity in samples (skip ahead when the reader fell behind by more).
    let ringSize: UInt64
    private var scratch = [Float](repeating: 0, count: 4096)
    private var lastSecondsOfMusic = 0.0

    init(sampleRate: Double, ringSize: UInt64 = UInt64(MB_KEY_RING)) {
        detector = KeyDetector(sampleRate: sampleRate)
        self.ringSize = ringSize
    }

    /// Starts reading at `writePos` (older ring content is ignored).
    func start(at writePos: UInt64) { readPos = writePos }

    /// Reads everything written up to `writePos` (`read(from, dst, count)` copies ring samples), feeds the
    /// detector and updates the stabiliser at time `now` (seconds, monotonic).
    /// Returns true when the lock changed (a new lock, or dropped because the detector reset on silence).
    func drain(writePos: UInt64, now: Double, read: (UInt64, UnsafeMutablePointer<Float>, UInt32) -> Void) -> Bool {
        var changed = false
        if writePos < readPos { readPos = writePos }   // the ring restarted (not expected while running)
        // Fell behind by more than the ring holds: skip ahead (keep the newest audio).
        if writePos - readPos > ringSize { readPos = writePos - ringSize / 2 }
        while readPos < writePos {
            let n = Int(min(UInt64(scratch.count), writePos - readPos))
            let from = readPos
            scratch.withUnsafeMutableBufferPointer { buf in read(from, buf.baseAddress!, UInt32(n)) }
            readPos += UInt64(n)
            scratch.withUnsafeBufferPointer { detector.push(UnsafeBufferPointer(rebasing: $0[0..<n])) }
            // The detector forgets the song after a long silence (a new one is starting): drop the lock too.
            if detector.secondsOfMusic < lastSecondsOfMusic {
                if stabilizer.locked != nil { changed = true }
                stabilizer.reset()
            }
            lastSecondsOfMusic = detector.secondsOfMusic
        }
        if stabilizer.update(detector.estimate, now: now) != nil { changed = true }
        return changed
    }

    /// Re-detect: forget the song and the lock. Returns true when there was a lock.
    @discardableResult
    func reset() -> Bool {
        let had = stabilizer.locked != nil
        detector.reset()
        stabilizer.reset()
        lastSecondsOfMusic = 0
        return had
    }

    var snapshot: KeySnapshot {
        let e = detector.estimate
        let l = stabilizer.locked
        return KeySnapshot(status: l == nil ? .listening : .locked, key: e?.key, minor: e?.minor ?? false,
                           confidence: e?.confidence ?? 0, lockedKey: l?.key, lockedMinor: l?.minor ?? false)
    }
}

// MARK: - Tracker (serial queue + timer on the mixer's key ring)

/// Runs key detection on its own serial queue (never the audio thread): every ~100 ms drains the mixer's
/// key ring, feeds the detector and the stabiliser, and calls `onUpdate` (from that queue) about twice a
/// second with a snapshot, and immediately when the lock changes.
final class KeyTracker {
    struct Update: Sendable {
        var snapshot: KeySnapshot
        /// The lock changed (a new lock, or dropped on a new song / re-detect).
        var lockChanged: Bool
    }

    private let queue = DispatchQueue(label: "local.muzicbox.key", qos: .utility)
    private let mixer: UnsafeMutablePointer<MBMixer>
    private let core: KeyTrackerCore
    private var timer: DispatchSourceTimer?
    private var lastPublish: UInt64 = 0
    private let onUpdate: @Sendable (Update) -> Void

    static let pollMilliseconds = 100
    static let publishNanoseconds: UInt64 = 500_000_000

    /// `mixer` must be allocated (its key rate is the detector's sample rate) and stay so until `stop()`.
    init(mixer: UnsafeMutablePointer<MBMixer>, onUpdate: @escaping @Sendable (Update) -> Void) {
        self.mixer = mixer
        self.onUpdate = onUpdate
        core = KeyTrackerCore(sampleRate: mb_mixer_key_rate(mixer))
    }

    func start() {
        queue.sync {
            core.start(at: mb_mixer_key_write_pos(mixer))
            lastPublish = DispatchTime.now().uptimeNanoseconds
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + .milliseconds(Self.pollMilliseconds), repeating: .milliseconds(Self.pollMilliseconds),
                       leeway: .milliseconds(20))
            t.setEventHandler { [weak self] in self?.poll() }
            t.resume()
            timer = t
        }
    }

    /// Synchronous: after this returns the mixer is no longer touched (safe to deallocate it).
    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    /// The user asked to re-detect: forget the song and the lock (published at once).
    func reset() {
        queue.async { [self] in
            guard timer != nil else { return }
            core.reset()
            lastPublish = DispatchTime.now().uptimeNanoseconds
            onUpdate(Update(snapshot: core.snapshot, lockChanged: true))
        }
    }

    private func poll() {
        guard timer != nil else { return }   // stopped (a handler already queued must not touch the mixer)
        let m = mixer
        let changed = core.drain(writePos: mb_mixer_key_write_pos(m), now: Self.now()) { from, dst, count in
            mb_mixer_key_read(m, from, dst, count)
        }
        let t = DispatchTime.now().uptimeNanoseconds
        if changed || t &- lastPublish >= Self.publishNanoseconds {
            lastPublish = t
            onUpdate(Update(snapshot: core.snapshot, lockChanged: changed))
        }
    }

    /// Monotonic seconds.
    static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
}
