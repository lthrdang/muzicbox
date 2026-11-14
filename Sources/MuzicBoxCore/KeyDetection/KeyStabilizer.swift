import Foundation

/// Decides when a `KeyDetector` estimate is steady enough to drive the autotune key.
///
/// Pure value logic: the caller passes monotonic time explicitly.
/// - First lock: the same note set has had confidence ≥ `minConfidence` continuously for `lockSeconds`.
/// - A different note set replaces the lock only after holding for `changeSeconds`.
/// - A mode change within the locked note set (C major ↔ A minor) updates the lock after `lockSeconds`;
///   it does not change the notes the autotune uses, so it is not a key change.
/// - A missing or weak estimate for `dipGraceSeconds` or more breaks the continuity of the pending
///   candidate; it never clears the lock.
public struct KeyStabilizer: Sendable {
    public struct Lock: Equatable, Sendable {
        public var key: Int
        public var minor: Bool
        public init(key: Int, minor: Bool) {
            self.key = key
            self.minor = minor
        }
        /// Tonic of the major key with the same note set.
        public var noteSet: Int { minor ? (key + 3) % 12 : key }
    }

    /// Tuned against the synthetic tests: white noise stays below it, simple progressions clear it
    /// within a few seconds.
    public static let defaultMinConfidence: Float = 0.3

    public let minConfidence: Float
    public let lockSeconds: Double
    public let changeSeconds: Double
    public private(set) var locked: Lock?

    /// Note set seen with enough confidence without interruption, and since when.
    private var candidateSet: Int?
    private var candidateSince = 0.0
    /// Exact key/mode seen without interruption inside the candidate note set, and since when.
    private var candidateLock: Lock?
    private var candidateLockSince = 0.0
    /// Start of the current run of weak or missing estimates.
    private var weakSince: Double?
    static let dipGraceSeconds = 0.5

    public init(minConfidence: Float = KeyStabilizer.defaultMinConfidence, lockSeconds: Double = 6,
                changeSeconds: Double = 10) {
        self.minConfidence = minConfidence
        self.lockSeconds = lockSeconds
        self.changeSeconds = changeSeconds
    }

    /// Feed the latest estimate (nil = no evidence) at time `now` (seconds, monotonic).
    /// Returns the new lock when it changed.
    @discardableResult
    public mutating func update(_ estimate: KeyEstimate?, now: Double) -> Lock? {
        guard let e = estimate, e.confidence >= minConfidence else {
            // A dip shorter than `dipGraceSeconds` (a frame or two hovering at the threshold) does not
            // break continuity; a longer one restarts the pending candidate.
            let since = weakSince ?? now
            weakSince = since
            if now - since >= Self.dipGraceSeconds {
                candidateSet = nil
                candidateLock = nil
            }
            return nil
        }
        weakSince = nil
        let lock = Lock(key: e.key, minor: e.minor)
        if candidateSet != e.noteSet {
            candidateSet = e.noteSet
            candidateSince = now
        }
        if candidateLock != lock {
            candidateLock = lock
            candidateLockSince = now
        }
        let setHeld = now - candidateSince
        let modeHeld = now - candidateLockSince

        guard let current = locked else {
            guard setHeld >= lockSeconds else { return nil }
            locked = lock
            return lock
        }
        if current.noteSet != e.noteSet {
            guard setHeld >= changeSeconds else { return nil }
            locked = lock
            return lock
        }
        if current != lock && modeHeld >= lockSeconds {
            locked = lock
            return lock
        }
        return nil
    }

    /// Clears the lock and any pending candidate (the detector reset on silence: a new song).
    public mutating func reset() {
        locked = nil
        candidateSet = nil
        candidateLock = nil
        weakSince = nil
    }
}
