import CMuzicBoxDSP
import Foundation
import Observation

// MARK: - Errors

extension RecordingFileError: @unchecked Sendable {}

public enum RecordingError: Error, Equatable, CustomStringConvertible, Sendable {
    case engineNotRunning
    case noSources
    case unsupportedSampleRate(Double)
    case destinationNotWritable(path: String, errno: Int32)
    case destinationMissing(path: String)
    case diskLow(freeBytes: Int64)
    case ringUnavailable
    case busy
    case file(RecordingFileError)

    public var description: String {
        switch self {
        case .engineNotRunning: return "the engine is not running"
        case .noSources: return "no recordable source is selected"
        case .unsupportedSampleRate(let r): return "M4A does not support \(Int(r)) Hz (max 48000)"
        case .destinationNotWritable(let p, let e): return "destination not writable: \(p) (\(String(cString: strerror(e))))"
        case .destinationMissing(let p): return "destination missing: \(p)"
        case .diskLow(let free): return "low disk space: \(free / 1_000_000) MB free"
        case .ringUnavailable: return "could not allocate the recorder ring"
        case .busy: return "a take is still being finalized"
        case .file(let e): return e.description
        }
    }

    public var userMessage: String {
        switch self {
        case .engineNotRunning: return "Hãy bấm START trước khi ghi âm."
        case .noSources: return "Chưa chọn nguồn ghi."
        case .unsupportedSampleRate(let r): return RecordingFileError.invalidSampleRate(r).userMessage
        case .destinationNotWritable(let p, let e):
            return RecordingFileError.openFailed(path: p, errno: e).userMessage
                + " Hãy cho phép MuzicBox truy cập thư mục này (System Settings → Privacy & Security) hoặc chọn thư mục khác, rồi bấm GHI lại."
        case .destinationMissing: return "Không thấy thư mục lưu (ổ đĩa đã rút?) — đã dừng ghi."
        case .diskLow: return "Ổ đĩa sắp đầy — đã dừng ghi."
        case .ringUnavailable: return "Không ghi âm được."
        case .busy: return "Đang lưu bản ghi trước, thử lại sau giây lát."
        case .file(let e): return e.userMessage
        }
    }
}

// MARK: - Plan

public struct RecordingStem: Equatable, Sendable {
    public var source: RecordingSource
    public var name: String
    public var ringChannels: [UInt32]
    public var trimFrames: Int
    public var channelCount: Int { ringChannels.count }
}

/// Which ring channels feed which file. Strip widths come from the running engine (0 = inactive).
public struct RecordingPlan: Equatable {
    public var stems: [RecordingStem] = []
    public var skipped: [RecordingSource] = []
    public var armedMask: UInt32 = 0

    public init(sources: [RecordingSource], channelWidths: [Int], channelNames: [String], mixTrimFrames: Int) {
        for source in Array(Set(sources)).sorted() {
            switch source {
            case .mix:
                add(RecordingStem(source: .mix, name: RecordingNaming.mixStem,
                                  ringChannels: [mb_rec_mix_channel(0), mb_rec_mix_channel(1)],
                                  trimFrames: max(0, mixTrimFrames)))
            case .channel(let i):
                let width = channelWidths.indices.contains(i) ? min(channelWidths[i], 2) : 0
                guard width > 0, i < Int(MB_REC_STRIPS) else { skipped.append(source); continue }
                let name = channelNames.indices.contains(i) ? channelNames[i] : ""
                let channels = (0..<width).map { mb_rec_strip_channel(UInt32(i), UInt32($0)) }
                add(RecordingStem(source: source, name: RecordingNaming.channelStem(number: i + 1, name: name),
                                  ringChannels: channels, trimFrames: 0))
            }
        }
    }

    private mutating func add(_ stem: RecordingStem) {
        stems.append(stem)
        for c in stem.ringChannels { armedMask |= 1 << c }
    }

    public func bytesPerSecond(format: RecordingFormat, sampleRate: Double) -> Double {
        stems.reduce(0) { $0 + format.bytesPerSecond(channels: $1.channelCount, sampleRate: sampleRate) }
    }
}

// MARK: - Injected clock and file system

public struct RecordingClock {
    public var now: () -> Date
    public var uptime: () -> TimeInterval

    public init(now: @escaping () -> Date, uptime: @escaping () -> TimeInterval) {
        self.now = now
        self.uptime = uptime
    }

    public static let system = RecordingClock(now: { Date() }, uptime: { ProcessInfo.processInfo.systemUptime })
}

public protocol RecordingFileSystem {
    /// Creates the folder when needed and proves it is writable.
    func prepareDirectory(_ url: URL) -> RecordingError?
    func directoryExists(_ url: URL) -> Bool
    func availableBytes(at url: URL) -> Int64?
    func takeURLs(directory: URL, date: Date, stems: [String], format: RecordingFormat) -> [URL]
    func makeWriter(url: URL, format: RecordingFormat, channelCount: Int, sampleRate: Double) throws -> RecordingFileWriter
    func remove(_ url: URL)
}

public struct LocalRecordingFileSystem: RecordingFileSystem {
    public init() {}

    public func prepareDirectory(_ url: URL) -> RecordingError? {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { return .destinationNotWritable(path: url.path, errno: ENOTDIR) }
        } else {
            if let volume = Self.volumeRoot(of: url), !fm.fileExists(atPath: volume) {
                return .destinationMissing(path: url.path)
            }
            do {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                let code = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? Int(EACCES)
                return .destinationNotWritable(path: url.path, errno: Int32(truncatingIfNeeded: code))
            }
        }
        let probe = url.appendingPathComponent(".muzicbox-write-test-\(UUID().uuidString)").path
        let fd = open(probe, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { return .destinationNotWritable(path: url.path, errno: errno) }
        close(fd)
        unlink(probe)
        return nil
    }

    /// `/Volumes/<name>` for a path on an external volume.
    static func volumeRoot(of url: URL) -> String? {
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count >= 3, parts[0] == "/", parts[1] == "Volumes" else { return nil }
        return "/Volumes/" + parts[2]
    }

    public func directoryExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    public func availableBytes(at url: URL) -> Int64? { DiskSpace.availableBytes(at: url) }

    public func takeURLs(directory: URL, date: Date, stems: [String], format: RecordingFormat) -> [URL] {
        RecordingNaming.takeURLs(directory: directory, date: date, stems: stems, format: format)
    }

    public func makeWriter(url: URL, format: RecordingFormat, channelCount: Int, sampleRate: Double) throws -> RecordingFileWriter {
        try makeRecordingFileWriter(url: url, format: format, channelCount: channelCount, sampleRate: sampleRate)
    }

    public func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}

// MARK: - Take results

public struct RecordingProgress: Equatable, Sendable {
    /// Frames of the file timeline (audio plus inserted silence).
    public var frames: Int64 = 0
    public var bytes: Int64 = 0
    public var droppedFrames: UInt64 = 0
    public var droppedCycles: UInt64 = 0
    public var freeBytes: Int64?
    public var remainingSeconds: Double?
    public init() {}
}

public struct RecordingTake: Equatable, Identifiable, Sendable {
    public var id: Int
    public var startedAt: Date
    public var sampleRate: Double
    public var format: RecordingFormat
    public var tap: RecordingTapMode
    public var stems: [RecordingStem]
    /// Every file of the take (a split WAV adds `_part2` files).
    public var files: [URL]
    /// The files of each stem, in `stems` order.
    public var stemFiles: [[URL]] = []
    public var progress = RecordingProgress()
    /// Uptime between the ring start and the stop request.
    public var wallSeconds: Double = 0
    public var error: RecordingError?

    public var duration: TimeInterval { sampleRate > 0 ? Double(progress.frames) / sampleRate : 0 }
    public var droppedMilliseconds: Double { sampleRate > 0 ? Double(progress.droppedFrames) / sampleRate * 1000 : 0 }
}

// MARK: - Writer thread

/// Drains the recorder ring into one file per stem on its own serial queue. A timer wakes it every
/// 50 ms; the render thread never signals it. Every method is called from the main thread, and all
/// take state lives on `queue`.
public final class RecordingSession {
    public enum Event: Sendable {
        case progress(takeID: Int, RecordingProgress)
        case stopping(takeID: Int, RecordingError)
        /// The IO thread has not acknowledged the stop for `stallSeconds`.
        case stalled(takeID: Int)
        case finished(RecordingTake)
    }

    public static let pollMilliseconds = 50
    public static let diskCheckSeconds: TimeInterval = 5
    public static let progressSeconds: TimeInterval = 0.25
    public static let stallSeconds: TimeInterval = 2
    static let chunkFrames = 4096

    let recorder: UnsafeMutablePointer<MBRecorder>
    var keepsRecorderAlive = false
    var onEvent: ((Event) -> Void)?

    private let capacity: UInt32
    private let fileSystem: RecordingFileSystem
    private let clock: RecordingClock
    private let usesTimer: Bool
    private let queue = DispatchQueue(label: "local.muzicbox.recording", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var allocated = false
    private var take: ActiveTake?

    private static let idle = Int32(MBRecIdle.rawValue)

    /// `usesTimer` false: nothing drains until `pump()` (tests).
    init(fileSystem: RecordingFileSystem, clock: RecordingClock, ringCapacity: UInt32 = 0, usesTimer: Bool = true) {
        self.fileSystem = fileSystem
        self.clock = clock
        self.usesTimer = usesTimer
        capacity = ringCapacity
        recorder = .allocate(capacity: 1)
        mb_rec_init(recorder)
    }

    deinit {
        timer?.cancel()
        guard !keepsRecorderAlive else { return }
        mb_rec_halt(recorder)
        mb_rec_deallocate(recorder)
        recorder.deallocate()
    }

    /// Allocates the ring once. Call before the ring is attached to any IO.
    func prepareRing() -> Bool {
        queue.sync {
            if !allocated { allocated = mb_rec_allocate(recorder, capacity) }
            return allocated
        }
    }

    var isRingReady: Bool { queue.sync { allocated } }

    func start(id: Int, plan: RecordingPlan, settings: RecordingSettings, sampleRate: Double) -> Result<RecordingTake, RecordingError> {
        queue.sync { startOnQueue(id: id, plan: plan, settings: settings, sampleRate: sampleRate) }
    }

    /// Asks the IO thread to end the take; the next tick after its acknowledgement finalizes the files.
    func requestStop() {
        queue.async { [self] in
            guard let t = take, !t.stopping else { return }
            t.stopping = true
            t.stopUptime = clock.uptime()
            _ = mb_rec_stop(recorder)
        }
    }

    /// Finalizes the take at once. Only after the AUHAL is stopped (no IO cycle can run).
    func finishAfterIOStopped() -> RecordingTake? {
        queue.sync {
            guard let t = take else { return nil }
            if !t.stopping {
                t.stopping = true
                t.stopUptime = clock.uptime()
            }
            _ = mb_rec_stop(recorder)
            mb_rec_halt(recorder)
            drainRound(t)
            return finalize(t)
        }
    }

    /// One writer-thread wake, run synchronously (tests).
    func pump() { queue.sync { tick() } }

    // MARK: Queue-confined

    private func startOnQueue(id: Int, plan: RecordingPlan, settings: RecordingSettings,
                              sampleRate: Double) -> Result<RecordingTake, RecordingError> {
        guard take == nil, allocated, mb_rec_state(recorder) == Self.idle else { return .failure(allocated ? .busy : .ringUnavailable) }
        guard !plan.stems.isEmpty else { return .failure(.noSources) }
        let free = fileSystem.availableBytes(at: settings.destination)
        if let free, free < DiskSpace.minimumFreeBytes { return .failure(.diskLow(freeBytes: free)) }

        let date = clock.now()
        let urls = fileSystem.takeURLs(directory: settings.destination, date: date, stems: plan.stems.map(\.name),
                                       format: settings.format)
        var writers: [RecordingFileWriter] = []
        do {
            for (stem, url) in zip(plan.stems, urls) {
                writers.append(try fileSystem.makeWriter(url: url, format: settings.format, channelCount: stem.channelCount,
                                                         sampleRate: sampleRate))
            }
        } catch {
            discard(writers)
            return .failure(.file(error as? RecordingFileError ?? .invalidArgument(String(describing: error))))
        }
        guard mb_rec_arm(recorder, plan.armedMask, settings.tap.ringTap), mb_rec_start(recorder) else {
            discard(writers)
            return .failure(.ringUnavailable)
        }

        var info = RecordingTake(id: id, startedAt: date, sampleRate: sampleRate, format: settings.format, tap: settings.tap,
                                 stems: plan.stems, files: urls, stemFiles: urls.map { [$0] })
        info.progress.freeBytes = free
        let now = clock.uptime()
        let t = ActiveTake(info: info, writers: writers, destination: settings.destination,
                           bytesPerSecond: plan.bytesPerSecond(format: settings.format, sampleRate: sampleRate),
                           uptime: now)
        t.info.progress.remainingSeconds = free.flatMap { DiskSpace.remainingSeconds(freeBytes: $0, bytesPerSecond: t.bytesPerSecond) }
        take = t
        if usesTimer { startTimer() }
        return .success(t.info)
    }

    private func discard(_ writers: [RecordingFileWriter]) {
        for w in writers {
            try? w.close()
            w.urls.forEach { fileSystem.remove($0) }
        }
    }

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .milliseconds(Self.pollMilliseconds), repeating: .milliseconds(Self.pollMilliseconds),
                   leeway: .milliseconds(10))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        guard let t = take else { return }
        let acknowledged = mb_rec_state(recorder) == Self.idle
        drainRound(t)
        if t.stopping {
            if acknowledged {
                onEvent?(.finished(finalize(t)))
            } else if !t.reportedStall, clock.uptime() - (t.stopUptime ?? t.startUptime) >= Self.stallSeconds {
                t.reportedStall = true
                onEvent?(.stalled(takeID: t.info.id))
            }
            return
        }
        let now = clock.uptime()
        if now - t.lastDiskCheck >= Self.diskCheckSeconds {
            t.lastDiskCheck = now
            checkDisk(t)
            if t.stopping { return }
        }
        if now - t.lastProgress >= Self.progressSeconds {
            t.lastProgress = now
            refreshProgress(t)
            onEvent?(.progress(takeID: t.info.id, t.info.progress))
        }
    }

    private func checkDisk(_ t: ActiveTake) {
        guard fileSystem.directoryExists(t.destination) else {
            fail(t, .destinationMissing(path: t.destination.path))
            return
        }
        guard let free = fileSystem.availableBytes(at: t.destination) else { return }
        t.info.progress.freeBytes = free
        t.info.progress.remainingSeconds = DiskSpace.remainingSeconds(freeBytes: free, bytesPerSecond: t.bytesPerSecond)
        if free < DiskSpace.minimumFreeBytes { fail(t, .diskLow(freeBytes: free)) }
    }

    private func fail(_ t: ActiveTake, _ error: RecordingError) {
        guard t.info.error == nil else { return }
        t.info.error = error
        if !t.stopping {
            t.stopping = true
            t.stopUptime = clock.uptime()
        }
        _ = mb_rec_stop(recorder)
        onEvent?(.stopping(takeID: t.info.id, error))
    }

    private func refreshProgress(_ t: ActiveTake) {
        t.info.progress.frames = t.timeline
        t.info.progress.bytes = t.writers.reduce(0) { $0 + $1.bytesWritten }
        t.info.progress.droppedFrames = mb_rec_dropped_frames(recorder)
        t.info.progress.droppedCycles = mb_rec_dropped_cycles(recorder)
    }

    /// One consumer round of the PR1 contract: one `available` snapshot for every channel, silence at
    /// every gap position inside it, then advance.
    private func drainRound(_ t: ActiveTake) {
        let n = mb_rec_available(recorder)
        var gap = MBRecGap()
        while mb_rec_pop_gap(recorder, &gap) { t.pendingGaps.append(gap) }
        let base = mb_rec_read_pos(recorder)
        let end = base + UInt64(n)
        var cursor: UInt32 = 0
        while let g = t.pendingGaps.first, g.position <= end {
            let at = g.position > base ? UInt32(g.position - base) : 0
            if at > cursor {
                emitAudio(t, offset: cursor, count: at - cursor)
                cursor = at
            }
            emitSilence(t, frames: Int(g.length))
            t.pendingGaps.removeFirst()
        }
        if n > cursor { emitAudio(t, offset: cursor, count: n - cursor) }
        mb_rec_advance(recorder, n)
    }

    private func emitAudio(_ t: ActiveTake, offset: UInt32, count: UInt32) {
        var done: UInt32 = 0
        while done < count {
            let n = min(count - done, UInt32(Self.chunkFrames))
            for (i, stem) in t.info.stems.enumerated() {
                for (c, ring) in stem.ringChannels.enumerated() {
                    let got = mb_rec_read(recorder, ring, offset + done, t.scratch[i][c], n)
                    if got < n { (t.scratch[i][c] + Int(got)).update(repeating: 0, count: Int(n - got)) }
                }
            }
            append(t, frames: Int(n)) { i, c in UnsafePointer(t.scratch[i][c]) }
            done += n
        }
    }

    private func emitSilence(_ t: ActiveTake, frames: Int) {
        var left = frames
        while left > 0 {
            let n = min(left, Self.chunkFrames)
            append(t, frames: n) { _, _ in UnsafePointer(t.zeros) }
            left -= n
        }
    }

    /// Appends one chunk of the file timeline to every stem, after that stem's leading trim.
    private func append(_ t: ActiveTake, frames: Int, source: (Int, Int) -> UnsafePointer<Float>) {
        t.timeline += Int64(frames)
        for i in t.writers.indices {
            let skipped = min(t.skip[i], frames)
            t.skip[i] -= skipped
            let count = frames - skipped
            guard count > 0, !t.discarding else { continue }
            let channels = (0..<t.info.stems[i].channelCount).map { source(i, $0) + skipped }
            write(t, stem: i, channels: channels, frames: count)
        }
    }

    private func write(_ t: ActiveTake, stem i: Int, channels: [UnsafePointer<Float>], frames: Int) {
        do {
            try t.writers[i].append(planar: channels, frames: frames)
            t.emitted[i] += Int64(frames)
        } catch {
            t.discarding = true
            fail(t, .file(error as? RecordingFileError ?? .notWritable))
        }
    }

    /// Final gap, equal lengths (the trimmed MIX gets silence at its end), close every writer.
    private func finalize(_ t: ActiveTake) -> RecordingTake {
        var gap = MBRecGap()
        for g in t.pendingGaps { emitSilence(t, frames: Int(g.length)) }
        t.pendingGaps.removeAll()
        if mb_rec_take_final_gap(recorder, &gap) { emitSilence(t, frames: Int(gap.length)) }
        if !t.discarding {
            for i in t.writers.indices {
                var missing = t.timeline - t.emitted[i]
                while missing > 0 && !t.discarding {
                    let n = Int(min(missing, Int64(Self.chunkFrames)))
                    write(t, stem: i, channels: Array(repeating: UnsafePointer(t.zeros), count: t.info.stems[i].channelCount), frames: n)
                    missing -= Int64(n)
                }
            }
        }
        for w in t.writers {
            do { try w.close() } catch {
                if t.info.error == nil { t.info.error = .file(error as? RecordingFileError ?? .notWritable) }
            }
        }
        refreshProgress(t)
        t.info.stemFiles = t.writers.map(\.urls)
        t.info.files = t.info.stemFiles.flatMap { $0 }
        t.info.wallSeconds = (t.stopUptime ?? clock.uptime()) - t.startUptime
        take = nil
        timer?.cancel()
        timer = nil
        return t.info
    }
}

/// Everything one take needs on the writer queue; the scratch buffers are allocated once at start.
private final class ActiveTake {
    var info: RecordingTake
    let writers: [RecordingFileWriter]
    let destination: URL
    let bytesPerSecond: Double
    let startUptime: TimeInterval
    var stopUptime: TimeInterval?
    var lastDiskCheck: TimeInterval
    var lastProgress: TimeInterval
    var stopping = false
    var discarding = false
    var reportedStall = false
    var timeline: Int64 = 0
    var skip: [Int]
    var emitted: [Int64]
    var pendingGaps: [MBRecGap] = []
    let scratch: [[UnsafeMutablePointer<Float>]]
    let zeros: UnsafeMutablePointer<Float>

    init(info: RecordingTake, writers: [RecordingFileWriter], destination: URL, bytesPerSecond: Double, uptime: TimeInterval) {
        self.info = info
        self.writers = writers
        self.destination = destination
        self.bytesPerSecond = bytesPerSecond
        startUptime = uptime
        lastDiskCheck = uptime
        lastProgress = uptime
        skip = info.stems.map(\.trimFrames)
        emitted = Array(repeating: 0, count: info.stems.count)
        pendingGaps.reserveCapacity(Int(MB_REC_GAPS))
        scratch = info.stems.map { stem in
            (0..<stem.channelCount).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: RecordingSession.chunkFrames) }
        }
        zeros = .allocate(capacity: RecordingSession.chunkFrames)
        zeros.initialize(repeating: 0, count: RecordingSession.chunkFrames)
    }

    deinit {
        scratch.joined().forEach { $0.deallocate() }
        zeros.deallocate()
    }
}

// MARK: - Main-thread policy

public enum RecordingState: Equatable {
    case idle, recording, finalizing
    /// The engine is restarting; a new take starts when it runs again.
    case waitingForEngine
    case failed(RecordingError)
}

public struct RecordableSource: Identifiable, Equatable {
    public var source: RecordingSource
    public var label: String
    public var id: String { source.key }
}

/// What the running engine tells the recorder after every successful start.
public struct RecordingEngineContext {
    var io: UnsafeMutablePointer<MBIO>?
    var output: UnsafeMutablePointer<MBOutputStage>?
    public var sampleRate: Double
    public var bufferFrames: UInt32
    public var channelWidths: [Int]
    public var channelNames: [String]
    public var mixLatencyFrames: Int

    init(io: UnsafeMutablePointer<MBIO>? = nil, output: UnsafeMutablePointer<MBOutputStage>? = nil, sampleRate: Double,
         bufferFrames: UInt32, channelWidths: [Int], channelNames: [String], mixLatencyFrames: Int) {
        self.io = io
        self.output = output
        self.sampleRate = sampleRate
        self.bufferFrames = bufferFrames
        self.channelWidths = channelWidths
        self.channelNames = channelNames
        self.mixLatencyFrames = mixLatencyFrames
    }
}

/// Recording state for the UI, the menu bar and the web remote, and the take policy: REC never starts
/// the engine; an engine restart ends the take and starts a new one; STOP, a lost device, an engine
/// failure or an error end it for good.
@MainActor
@Observable
public final class RecordingController {
    public static let keptTakes = 10

    public private(set) var state: RecordingState = .idle
    public private(set) var settings: RecordingSettings
    public private(set) var progress = RecordingProgress()
    public private(set) var currentTake: RecordingTake?
    public private(set) var lastTakes: [RecordingTake] = []
    public private(set) var lastError: RecordingError?
    /// The user wants to record: an engine restart starts a new take.
    public private(set) var wantsRecording = false
    public private(set) var engineAvailable = false

    @ObservationIgnored public var log: @MainActor (String) -> Void = { _ in }
    /// The IO thread never acknowledged a stop: the engine restarts so its teardown finalizes the take.
    @ObservationIgnored public var onStopStalled: (@MainActor () -> Void)?
    /// Current channel names (a rename or preset load does not restart the engine).
    @ObservationIgnored public var channelNames: (@MainActor () -> [String])?
    let session: RecordingSession
    private let fileSystem: RecordingFileSystem
    @ObservationIgnored private var context: RecordingEngineContext?
    @ObservationIgnored private var mixer: UnsafeMutablePointer<MBMixer>?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var nextTakeID = 0

    public var isRecording: Bool { state == .recording }
    /// Settings are locked while a take runs or is being finalized.
    public var isLocked: Bool { state == .recording || state == .finalizing || state == .waitingForEngine }
    public var canStart: Bool { engineAvailable && !isLocked }
    public var sampleRate: Double { currentTake?.sampleRate ?? 0 }
    public var elapsed: TimeInterval { sampleRate > 0 ? Double(progress.frames) / sampleRate : 0 }
    public var bytesWritten: Int64 { progress.bytes }
    public var remainingSeconds: Double? { progress.remainingSeconds }
    public var droppedFrames: UInt64 { progress.droppedFrames }
    public var droppedMilliseconds: Double { sampleRate > 0 ? Double(progress.droppedFrames) / sampleRate * 1000 : 0 }

    public init(settings: RecordingSettings = RecordingSettings(), fileSystem: RecordingFileSystem = LocalRecordingFileSystem(),
                clock: RecordingClock = .system) {
        self.settings = settings
        self.fileSystem = fileSystem
        session = RecordingSession(fileSystem: fileSystem, clock: clock)
        connectSession()
    }

    init(settings: RecordingSettings, fileSystem: RecordingFileSystem, clock: RecordingClock, ringCapacity: UInt32, usesTimer: Bool) {
        self.settings = settings
        self.fileSystem = fileSystem
        session = RecordingSession(fileSystem: fileSystem, clock: clock, ringCapacity: ringCapacity, usesTimer: usesTimer)
        connectSession()
    }

    private func connectSession() {
        session.onEvent = Self.mainThreadForwarder(to: self)
    }

    private nonisolated static func mainThreadForwarder(to controller: RecordingController) -> (RecordingSession.Event) -> Void {
        { [weak controller] event in
            DispatchQueue.main.async { MainActor.assumeIsolated { controller?.handle(event) } }
        }
    }

    /// MIX plus every channel that has a source.
    public static func recordableSources(routing: [ChannelRouting], names: [String]) -> [RecordableSource] {
        var out = [RecordableSource(source: .mix, label: "Toàn bộ mix")]
        for i in routing.indices where !routing[i].source.isOff {
            let name = names.indices.contains(i) ? names[i].trimmingCharacters(in: .whitespaces) : ""
            out.append(RecordableSource(source: .channel(i), label: name.isEmpty ? "CH\(i + 1)" : "CH\(i + 1) · \(name)"))
        }
        return out
    }

    /// False (nothing changes) while locked.
    @discardableResult
    public func updateSettings(_ new: RecordingSettings) -> Bool {
        guard !isLocked else { return false }
        if new != settings { settings = new }
        return true
    }

    @discardableResult
    public func start() -> RecordingError? {
        guard !isLocked else { return .busy }
        wantsRecording = true
        log("Recording: START (\(settings.sources.map(\.key).joined(separator: ",")), \(settings.format.rawValue), \(settings.tap.rawValue)) → \(settings.destination.path)")
        return beginTake()
    }

    public func stop() {
        if wantsRecording { log("Recording: STOP") }
        wantsRecording = false
        if state == .waitingForEngine { state = .idle }
        guard state == .recording else { return }
        state = .finalizing
        session.requestStop()
    }

    public func clearError() {
        lastError = nil
        if case .failed = state { state = .idle }
    }

    // MARK: Engine lifecycle

    func attachMixer(_ m: UnsafeMutablePointer<MBMixer>) {
        mixer = m
        if session.isRingReady { attachRing() }
    }

    /// The engine runs again (first start or after a restart).
    func engineDidStart(_ ctx: RecordingEngineContext) {
        context = ctx
        engineAvailable = true
        if session.isRingReady { attachRing() }
        guard wantsRecording, state != .recording, state != .finalizing else { return }
        log("Recording: engine running again → new take at \(Int(ctx.sampleRate)) Hz")
        beginTake()
    }

    /// Called by the engine teardown once the AUHAL is stopped, before the IO and the output stage are freed.
    func engineDidStopIO() {
        if let take = session.finishAfterIOStopped() {
            finished(take)
            log(wantsRecording ? "Recording: engine stopping → take \(take.id) finalized; a new take starts when it runs again"
                               : "Recording: engine stopped → take \(take.id) finalized")
        }
        context = nil
        engineAvailable = false
    }

    /// STOP, a lost device or an engine failure: no new take after the teardown.
    func cancelAutoRestart(_ reason: String) {
        guard wantsRecording else { return }
        wantsRecording = false
        if state == .waitingForEngine { state = .idle }
        log("Recording: \(reason) — recording ends")
    }

    // MARK: Takes

    @discardableResult
    private func beginTake() -> RecordingError? {
        guard let ctx = context else { return failStart(.engineNotRunning) }
        if settings.format == .m4a && !AACFileWriter.supports(sampleRate: ctx.sampleRate) {
            return failStart(.unsupportedSampleRate(ctx.sampleRate))
        }
        let plan = RecordingPlan(sources: settings.sources, channelWidths: ctx.channelWidths,
                                 channelNames: channelNames?() ?? ctx.channelNames,
                                 mixTrimFrames: ctx.mixLatencyFrames)
        if !plan.skipped.isEmpty { log("Recording: skipped (no active input): \(plan.skipped.map(\.key).joined(separator: ", "))") }
        guard !plan.stems.isEmpty else { return failStart(.noSources) }
        if let e = fileSystem.prepareDirectory(settings.destination) { return failStart(e) }
        guard session.prepareRing() else { return failStart(.ringUnavailable) }
        attachRing()
        nextTakeID += 1
        switch session.start(id: nextTakeID, plan: plan, settings: settings, sampleRate: ctx.sampleRate) {
        case .failure(let e):
            return failStart(e)
        case .success(let take):
            currentTake = take
            progress = take.progress
            lastError = nil
            state = .recording
            beginActivity()
            if take.progress.freeBytes == nil {
                log("Recording: free space on \(settings.destination.path) is unknown — the low-disk check is inactive")
            }
            if settings.tap == .raw && plan.stems.contains(where: { $0.source == .mix }) {
                log("Recording: raw stems run ahead of MIX by each strip's autotune latency (not compensated)")
            }
            log("Recording: take \(take.id) started —\(take.files.map(\.lastPathComponent).joined(separator: ", "))"
                + " @ \(Int(take.sampleRate)) Hz, MIX trim \(ctx.mixLatencyFrames) frames")
            return nil
        }
    }

    private func failStart(_ e: RecordingError) -> RecordingError {
        wantsRecording = false
        lastError = e
        state = .failed(e)
        log("Recording: cannot start — \(e)")
        return e
    }

    private func attachRing() {
        let r = session.recorder
        session.keepsRecorderAlive = true
        if let mixer { mb_mixer_set_recorder(mixer, r) }
        if let io = context?.io { mb_io_set_recorder(io, r) }
        if let output = context?.output { mb_output_set_recorder(output, r) }
    }

    private func handle(_ event: RecordingSession.Event) {
        switch event {
        case .progress(let id, let p):
            guard id == currentTake?.id, isLocked else { return }
            progress = p
        case .stopping(let id, let error):
            guard id == currentTake?.id else { return }
            wantsRecording = false
            lastError = error
            state = .finalizing
            log("Recording: \(error) — stopping take \(id)")
        case .stalled(let id):
            guard id == currentTake?.id else { return }
            log("Recording: no stop acknowledgement for take \(id) within \(Int(RecordingSession.stallSeconds)) s → restarting the engine")
            onStopStalled?()
        case .finished(let take):
            finished(take)
        }
    }

    private func finished(_ take: RecordingTake) {
        if !lastTakes.contains(where: { $0.id == take.id }) {
            lastTakes.insert(take, at: 0)
            if lastTakes.count > Self.keptTakes { lastTakes.removeLast(lastTakes.count - Self.keptTakes) }
            log(String(format: "Recording: take %ld closed — %.1f s, %lld bytes, %llu dropped frames%@", take.id, take.duration,
                       take.progress.bytes, take.progress.droppedFrames, take.error.map { " — error: \($0)" } ?? ""))
        }
        guard take.id == currentTake?.id else { return }
        currentTake = nil
        progress = take.progress
        endActivity()
        if let e = take.error {
            wantsRecording = false
            lastError = e
            state = .failed(e)
        } else {
            state = wantsRecording ? .waitingForEngine : .idle
        }
    }

    private func beginActivity() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                         reason: "MuzicBox recording")
    }

    private func endActivity() {
        if let a = activity { ProcessInfo.processInfo.endActivity(a) }
        activity = nil
    }
}
