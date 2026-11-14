import CMuzicBoxDSP
import Foundation

/// What the UI shows for the feedback suppressor.
public struct FeedbackSnapshot: Equatable, Sendable {
    /// dBFS on `FeedbackSnapshot.points` log-spaced frequencies from `lowHz` to `highHz` (peak-hold smoothed).
    public var spectrum: [Float]
    public var notches: [NotchInfo]
    /// Current (ramped) depth of each notch, by slot.
    public var currentDb: [Float]
    public var fixed: [ChainSettings.FixedNotch]
    public var learning: Bool
    public var detections: Int
    public var maxedOut: Int
    public var fixedLimit: Int
    public var fixedLimitHits: Int
    public var clusters: [NotchBank.Cluster]
    /// Matches the generation of the last fixed-notch set sent from the main thread.
    public var fixedGeneration: Int

    public static let points = 360
    public static let lowHz = 40.0
    public static let highHz = 16_000.0
    public static let empty = FeedbackSnapshot(spectrum: [], notches: [], currentDb: [], fixed: [], learning: false,
                                               detections: 0, maxedOut: 0, fixedLimit: 8, fixedLimitHits: 0,
                                               clusters: [], fixedGeneration: 0)

    /// Frequency of spectrum point `i`.
    public static func frequency(ofPoint i: Int) -> Double {
        lowHz * exp(log(highHz / lowHz) * (Double(i) + 0.5) / Double(points))
    }
}

/// Runs the detector on its own serial queue (never the audio thread): drains the stage's analysis
/// ring every 5 ms, feeds the FFT detector, lets the notch bank decide, writes slot targets to the
/// C kernel, and publishes a snapshot to the main thread ~20×/s.
final class FeedbackSuppressor {
    private let queue = DispatchQueue(label: "local.muzicbox.feedback", qos: .userInitiated)
    private let kernel: UnsafeMutablePointer<LMFSStage>
    private let detector: FeedbackDetector
    private let bank: NotchBank
    private var params: ChainSettings.Feedback
    private var readPos: UInt64 = 0
    private var timer: DispatchSourceTimer?
    private var scratch = [Float](repeating: 0, count: 8192)
    private var display: [Float] = []
    private var lastPublish = DispatchTime.now()
    private var fixedGeneration = 0
    private let onSnapshot: @Sendable (FeedbackSnapshot) -> Void

    init(kernel: UnsafeMutablePointer<LMFSStage>, sampleRate: Double, params: ChainSettings.Feedback,
         fixed: [ChainSettings.FixedNotch], fixedGeneration: Int, onSnapshot: @escaping @Sendable (FeedbackSnapshot) -> Void) {
        self.kernel = kernel
        self.params = params
        self.onSnapshot = onSnapshot
        detector = FeedbackDetector(sampleRate: sampleRate, params: params)
        bank = NotchBank(params: params, framesPerSecond: sampleRate / Double(detector.hop))
        self.fixedGeneration = fixedGeneration
        apply(bank.setFixed(fixed, frame: 0))
    }

    func start() {
        queue.sync {
            readPos = lm_fs_write_pos(kernel)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
            t.setEventHandler { [weak self] in self?.poll() }
            t.resume()
            timer = t
        }
    }

    /// Synchronous: after this returns the kernel is no longer touched (safe to free the AU).
    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    func setParams(_ p: ChainSettings.Feedback) {
        queue.async { [self] in
            guard p != params else { return }
            params = p
            detector.params = p
            bank.params = p
        }
    }

    func setFixed(_ notches: [ChainSettings.FixedNotch], generation: Int) {
        queue.async { [self] in
            fixedGeneration = generation
            apply(bank.setFixed(notches, frame: detector.frameIndex))
        }
    }

    func setLearning(_ on: Bool) { queue.async { [self] in bank.learning = on } }
    func reset(includeFixed: Bool) { queue.async { [self] in apply(bank.reset(includeFixed: includeFixed)) } }
    func remove(slot: Int) { queue.async { [self] in apply(bank.remove(slot: slot)) } }

    // MARK: - Queue work

    private func poll() {
        let wp = lm_fs_write_pos(kernel)
        // If we fell behind by more than the ring holds, skip ahead (keep the newest audio).
        if wp &- readPos > UInt64(LM_FS_RING) { readPos = wp - UInt64(LM_FS_RING / 2) }
        while readPos < wp {
            let n = Int(min(UInt64(scratch.count), wp - readPos))
            scratch.withUnsafeMutableBufferPointer { buf in
                lm_fs_read(kernel, readPos, buf.baseAddress!, UInt32(n))
            }
            readPos += UInt64(n)
            let detections = scratch.withUnsafeBufferPointer { detector.push(UnsafeBufferPointer(rebasing: $0[0..<n])) }
            if params.enabled {
                for d in detections { apply(bank.handle(d, frame: detector.frameIndex)) }
            }
            apply(bank.tick(frame: detector.frameIndex))
        }
        let now = DispatchTime.now()
        if now.uptimeNanoseconds - lastPublish.uptimeNanoseconds >= 50_000_000 {
            lastPublish = now
            publish()
        }
    }

    private func apply(_ commands: [SlotCommand]) {
        for c in commands {
            switch c {
            case let .assign(slot, f, d, q): lm_fs_assign(kernel, Int32(slot), f, d, q)
            case let .depth(slot, d): lm_fs_set_target(kernel, Int32(slot), d)
            case let .clear(slot): lm_fs_set_target(kernel, Int32(slot), 0)
            }
        }
    }

    private func publish() {
        let fresh = detector.logSpectrum(points: FeedbackSnapshot.points, from: FeedbackSnapshot.lowHz,
                                         to: FeedbackSnapshot.highHz)
        if display.count != fresh.count { display = fresh }
        // Peak-hold display with ~30 dB/s fall.
        for i in display.indices { display[i] = max(fresh[i], display[i] - 1.5) }
        let snap = FeedbackSnapshot(
            spectrum: display,
            notches: bank.active,
            currentDb: (0..<LM_FS_SLOTS).map { lm_fs_current_db(kernel, Int32($0)) },
            fixed: bank.fixed,
            learning: bank.learning,
            detections: bank.detections,
            maxedOut: bank.maxedOut,
            fixedLimit: bank.fixedLimit,
            fixedLimitHits: bank.fixedLimitHits,
            clusters: NotchBank.clusters(of: bank.active),
            fixedGeneration: fixedGeneration
        )
        onSnapshot(snap)
    }
}
