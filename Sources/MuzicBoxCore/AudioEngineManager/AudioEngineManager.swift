import AVFoundation
import AudioToolbox
import CMuzicBoxDSP
import CoreAudio
import Foundation
import Observation
import os

public enum InputChannelMode: Int32, CaseIterable, Identifiable, Sendable {
    case left = 0, right = 1, mix = 2
    public var id: Int32 { rawValue }
    public var label: String {
        switch self {
        case .left: return "Kênh 1 (L)"
        case .right: return "Kênh 2 (R)"
        case .mix: return "Trộn L+R"
        }
    }
}

/// One channel strip's meters and dynamics (refreshed with `LiveMeters`).
public struct StripMeters: Equatable, Sendable {
    /// Post-trim (clip = the source itself at full scale).
    public var input = MeterReading.silent
    /// Post-fader, post-balance.
    public var output = MeterReading.silent
    public var compressorReductionDb: Float = 0
    public var preampReductionDb: Float = 0
    public var gateOpen = true
    public init() {}
}

/// Mixer bus meters. `reverb` / `echo` are the send sums into each effect, `reverbReturn` /
/// `echoReturn` what comes back into MAIN, `monitor` the monitor device output (post level/limiter).
public struct BusMeters: Equatable, Sendable {
    public var main = MeterReading.silent
    public var mon = MeterReading.silent
    public var sub = MeterReading.silent
    public var reverb = MeterReading.silent
    public var reverbReturn = MeterReading.silent
    public var echo = MeterReading.silent
    public var echoReturn = MeterReading.silent
    public var monitor = MeterReading.silent
    public init() {}
}

/// The newest meter values, refreshed at the meter rate (30 Hz) but NOT observed: views that animate
/// meters read them on their own display timer, so meters never trigger SwiftUI updates.
public struct LiveMeters: Sendable {
    /// MAIN after the master/output stage.
    public var output = MeterReading.silent
    /// The sub device output.
    public var sub = MeterReading.silent
    public var cpuLoad: Float = 0
    public var cpuPeak: Float = 0
    /// Every strip (index = channel − 1).
    public var channels = [StripMeters](repeating: StripMeters(), count: MixerSettings.channelCount)
    public var buses = BusMeters()
}

public struct MeterReading: Equatable, Sendable {
    public var peakDb: Float
    public var rmsDb: Float
    /// Peak-hold marker (held ~1.5 s, then falls) — filled in by the engine's meter poller.
    public var holdDb: Float = MeterReading.floorDb
    /// A clip happened within the last ~2 s.
    public var clipped = false
    public static let floorDb: Float = -90
    public static let silent = MeterReading(peakDb: floorDb, rmsDb: floorDb)

    init(peak: Float, rms: Float) {
        peakDb = Self.toDb(peak)
        rmsDb = Self.toDb(rms)
    }

    init(peakDb: Float, rmsDb: Float) {
        self.peakDb = peakDb
        self.rmsDb = rmsDb
    }

    static func toDb(_ lin: Float) -> Float { lin > 0 ? max(floorDb, 20 * log10f(lin)) : floorDb }
}

public struct EngineStats: Equatable, Sendable {
    /// Fraction of the buffer period the processing chain takes (1.0 = 100 % = dropout).
    public var cpuLoad: Float = 0
    public var cpuPeak: Float = 0
    /// Gaps/overlaps in the input timeline seen by our input stage (= audible dropouts).
    public var discontinuities: UInt64 = 0
    /// kAudioDeviceProcessorOverload notifications from the HAL (= the IO thread missed its deadline).
    public var overloads: UInt64 = 0
    /// Render cycles where our chain took longer than one buffer period.
    public var overBudget: UInt64 = 0
    /// Source clips summed over every active strip.
    public var inputClips: UInt64 = 0
    public var outputClips: UInt64 = 0
    /// Input read or engine render failures inside the IO callback.
    public var ioErrors: UInt64 = 0
    public var renderCycles: UInt64 = 0
    public var configChanges = 0
    public var restarts = 0
}

/// What is actually running, read back from the hardware after start.
public struct SessionInfo: Equatable, Sendable {
    public var inputName: String
    public var outputName: String
    public var usesAggregate: Bool
    public var driftCompensation: Bool?
    public var sampleRate: Double
    public var bufferFrames: UInt32
    public var inputHardwareFrames: UInt32
    public var outputHardwareFrames: UInt32
    public var inputChannels: UInt32
    public var outputChannels: UInt32
    /// Latency added on the main path (limiter look-ahead + the slowest strip, i.e. one with autotune),
    /// in frames. Strips without autotune are that much earlier than a tuned strip (no delay compensation).
    public var dspLatencyFrames: UInt32 = 0

    /// Round trip: one input buffer + one output buffer + hardware/driver latency on both sides.
    public var estimatedLatencyFrames: UInt32 { 2 * bufferFrames + inputHardwareFrames + outputHardwareFrames + dspLatencyFrames }
    public var estimatedLatencyMs: Double { sampleRate > 0 ? Double(estimatedLatencyFrames) / sampleRate * 1000 : 0 }
    public func ms(_ frames: UInt32) -> Double { sampleRate > 0 ? Double(frames) / sampleRate * 1000 : 0 }
}

/// Owns the audio: the C mixer (8 strips + buses, run inside the IO callback) and the AVAudioEngine
/// graph that finishes MAIN (reverb and echo returns, main PEQ, limiter, master). Main-thread only; the
/// audio thread only ever sees the C kernels.
///
///   capture → mb_mixer_process ─ MAIN ──→ inputNode ──────────────────────────────────────┐
///                              ─ REVERB → source → (+ echo → reverb) → FDN → reverb return ┤→ bus → main PEQ → limiter → master
///                              ─ ECHO ─→ source → delay ─┬→ echo return ─────────────────┘
///                                                        └→ echo → reverb send
///                              ─ SUB ──→ sub (aux mode)          (crossover mode: from MAIN after master)
///                              ─ MON ──→ monitor stage → monitor device
@MainActor
@Observable
public final class AudioEngineManager {
    public enum RunState: Equatable {
        case stopped, starting, running
        case failed(String)
    }

    public nonisolated static let bufferSizes: [UInt32] = [64, 128, 256, 512]
    public static let preferredSampleRate: Double = 48_000
    public static let channelCount = MixerSettings.channelCount

    public private(set) var runState: RunState = .stopped
    public var isRunning: Bool { runState == .running }
    public var isBusy: Bool { runState == .starting }

    // MARK: Parameters (pushed to the kernels immediately)

    /// The app always launches muted. MUTE also silences the monitor and the sub (panic).
    public var isMuted = true {
        didSet {
            if let k = outputUnit?.kernel { mb_output_set_muted(k, isMuted) }
            mb_monitor_set_panic(monitorKernel, isMuted)
            pushSub()
            deviceReturn?.muteSet(isMuted)
        }
    }
    public var masterVolumeDb: Float = -30 {
        didSet { if let k = outputUnit?.kernel { mb_output_set_volume_db(k, masterVolumeDb) } }
    }
    public static let faderRange: ClosedRange<Float> = -90...10

    // MARK: Mixer (scene + routing)

    /// The scene (what a preset stores), applied live. Only what changed is pushed: a slider tick on
    /// one channel touches only that channel's kernels.
    public var mixer = MixerSettings() {
        didSet { mixerChanged(from: oldValue) }
    }
    /// Per channel: source, fader, mute, solo. Not in presets (the app persists it via `onRoutingChange`).
    /// A source change on a running engine restarts it (taps/aggregate may change); prefer `setSource`.
    public var channelRouting = ChannelRouting.defaults() {
        didSet { routingChanged(from: oldValue) }
    }
    @ObservationIgnored public var onRoutingChange: (([ChannelRouting]) -> Void)?
    /// Strip is part of the running I/O (has a source that resolved to capture channels).
    public private(set) var channelActive = [Bool](repeating: false, count: AudioEngineManager.channelCount)
    /// Capture channels of each running strip: 0 inactive, 1 mono, 2 stereo.
    public private(set) var channelWidths = [Int](repeating: 0, count: AudioEngineManager.channelCount)
    /// Recording (takes follow the engine: a restart ends the take and starts a new one).
    public let recording: RecordingController
    /// Why a channel isn't delivering audio (tap failed, interface channel missing, MIC OFF…), nil when fine.
    public private(set) var channelStatus = [String?](repeating: nil, count: AudioEngineManager.channelCount)
    /// Per-strip dynamics (gate, GR, tune readouts) at ~10 Hz.
    public private(set) var stripDynamics = [DynamicsReadout](repeating: .idle, count: AudioEngineManager.channelCount)
    /// Per-strip feedback analyzer snapshot (spectrum ~20×/s) — only the feedback page should read it.
    public private(set) var channelFeedback = [FeedbackSnapshot](repeating: .empty, count: AudioEngineManager.channelCount)
    /// Per-strip notches, published only when they change.
    public private(set) var channelNotches = [[NotchInfo]](repeating: [], count: AudioEngineManager.channelCount)
    /// "Ring out / Learn" per channel: notches placed while on become fixed (saved with the preset).
    public var learning = [Bool](repeating: false, count: AudioEngineManager.channelCount) {
        didSet {
            for i in learning.indices where i < oldValue.count && learning[i] != oldValue[i] {
                analysis[i]?.suppressor.setLearning(learning[i])
                record(learning[i] ? "CH \(i + 1) ring out: learning STARTED"
                                   : "CH \(i + 1) ring out: learning stopped (\(mixer.channels[i].notches.count) fixed notches)")
            }
        }
    }

    // MARK: Auto key

    /// Detected key of the music (app-source channels) that drives the autotune of every channel with
    /// `autotune.enabled && autotune.autoKey`. `.off` when no such channel or the engine is stopped,
    /// `.noSource` when no channel listens to an app. Refreshed ~2×/s while listening.
    public private(set) var keySnapshot = KeySnapshot.off

    // MARK: Main bus

    /// MAIN bus EQ (4-band Yamaha-style PEQ) on the whole mix, before the limiter.
    /// System tuning: not part of presets; the app stores it on its own (`onSystemChange`).
    public var mainEQ = PEQ() {
        didSet { if let e = mainEQNode { BusEffects.configure(e, mainEQ) }; if mainEQ != oldValue { onSystemChange?() } }
    }
    /// Mutes only the main L/R out (the sub keeps playing). MUTE (`isMuted`) silences everything.
    public var mainOutMuted = false {
        didSet { mb_sub_set_main_muted(subKernel, mainOutMuted) }
    }
    @ObservationIgnored public var onSystemChange: (() -> Void)?
    private var mainEQNode: AVAudioUnitEQ?

    // MARK: Sub out

    /// Sub tuning (live). The device is `DeviceManager.selectedSubOutputUID`; changing it needs a restart.
    /// `sub.source`: crossover from MAIN or the mixer's SUB aux bus.
    public var sub = SubOutSettings() {
        didSet { pushSub(); if sub != oldValue { onSubChange?(sub); onSystemChange?() } }
    }
    @ObservationIgnored public var onSubChange: ((SubOutSettings) -> Void)?
    public private(set) var subMeter = MeterReading.silent
    /// The sub device is part of the running I/O.
    public private(set) var subActive = false
    /// Why the sub isn't playing (device missing, same as main…), nil when fine or none selected.
    public private(set) var subStatus: String?
    private let subKernel: UnsafeMutablePointer<MBSubStage> = {
        let k = UnsafeMutablePointer<MBSubStage>.allocate(capacity: 1)
        mb_sub_init(k)
        return k
    }()
    private var subHold = PeakHold()

    // MARK: Monitor out

    /// Monitor master (the MON bus → `DeviceManager.selectedMonitorOutputUID`). Not in presets.
    public var monitorLevelDb: Float = 0 {
        didSet { mb_monitor_set_level(monitorKernel, monitorLevelDb); if monitorLevelDb != oldValue { onMonitorChange?() } }
    }
    public var monitorMuted = false {
        didSet { mb_monitor_set_muted(monitorKernel, monitorMuted); if monitorMuted != oldValue { onMonitorChange?() } }
    }
    @ObservationIgnored public var onMonitorChange: (() -> Void)?
    public private(set) var monitorMeter = MeterReading.silent
    public private(set) var monitorActive = false
    /// Why the monitor isn't playing (device missing, same as main/sub…), nil when fine or none selected.
    public private(set) var monitorStatus: String?
    private let monitorKernel: UnsafeMutablePointer<MBMonitorStage> = {
        let k = UnsafeMutablePointer<MBMonitorStage>.allocate(capacity: 1)
        mb_monitor_init(k)
        mb_monitor_set_panic(k, true)   // follows isMuted (starts muted)
        return k
    }()
    private var monitorHold = PeakHold()

    // MARK: Inputs

    /// MIC OFF ("mic eject"): the input device is never opened — it is not a sub-device of the aggregate
    /// and the AUHAL input element is enabled only when a tap needs it — so the macOS mic indicator stays
    /// off and no mic permission is needed. Interface channels then show `MIC OFF` and process nothing.
    /// With MIC ON the input device is still only opened when some channel uses the interface.
    /// Takes effect on (re)start; use `setMicEnabled` to switch a running engine. Persisted by the app layer.
    public var micEnabled = true
    /// Why MIC OFF may not be fully honoured (an aggregate member with its own inputs), nil when fine.
    public private(set) var micStatus: String?
    /// Takes effect on (re)start; the UI calls `applyRouting()` after changing it.
    public var bufferSize: UInt32 = 128
    /// Self-test only: run even without mic permission (macOS then delivers silence as input).
    public var requiresMicPermission = true

    // MARK: Readouts

    /// Fresh values for animated meters (unobserved, 30 Hz). The observed readouts below change at
    /// ~10 Hz — enough for numbers and text, and cheap for SwiftUI.
    @ObservationIgnored public private(set) var live = LiveMeters()
    @ObservationIgnored private var pollCount = 0
    public private(set) var outputMeter = MeterReading.silent
    public private(set) var stats = EngineStats()
    public private(set) var session: SessionInfo?
    /// The capture/output layout of the running I/O (debug, self-test).
    public private(set) var layout: AggregateLayout?
    public private(set) var log: [String] = []
    public private(set) var runningSince: Date?

    // MARK: Internals

    private let devices: DeviceManager
    private var engine: AVAudioEngine?
    private var hardware: HardwareIO?
    private var busFX: BusEffects?
    private var deviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var aggregate: AggregateDevice?
    private var outputUnit: OutputStageUnit?
    private var reverbUnit: ReverbStageUnit?
    private var reverbReturnUnit: GainStageUnit?
    private var echoReturnUnit: GainStageUnit?
    private var echoToReverbUnit: GainStageUnit?
    /// The mixer is permanent (~1.3 MB, allocated once); its buffers/kernels are (re)allocated per run.
    private let mixerKernel: UnsafeMutablePointer<MBMixer> = {
        let m = UnsafeMutablePointer<MBMixer>.allocate(capacity: 1)
        mb_mixer_init(m)
        return m
    }()
    private var taps: [ProcessTap] = []
    /// Taps carried over a restart, waiting to be reused by `startEngine`.
    private var keptTaps: [ProcessTap] = []
    private var tapUIDByKey: [String: String] = [:]
    private var analysis: [Int: StripAnalysis] = [:]
    /// Key detection (one tracker while running with an auto-key channel and an app source).
    private var keyTracker: KeyTracker?
    @ObservationIgnored private var keyTrackerGeneration = 0
    /// Auto-key channels at the last update (a channel joining gets the current lock at once).
    @ObservationIgnored private var autoKeyChannels: [Int] = []
    /// Key-source flags as last pushed to the strips (the C default is off).
    @ObservationIgnored private var keySourceFlags = [Bool](repeating: false, count: AudioEngineManager.channelCount)
    private var stripInHold = [PeakHold](repeating: PeakHold(), count: AudioEngineManager.channelCount)
    private var stripOutHold = [PeakHold](repeating: PeakHold(), count: AudioEngineManager.channelCount)
    private var busHold = [PeakHold](repeating: PeakHold(), count: 7)
    @ObservationIgnored var suppressRoutingRestart = false
    private var ioDevice = AudioDeviceID(kAudioObjectUnknown)
    private var activeInputUID: String?
    /// Running without the chosen mic because it is unplugged (it rejoins when it comes back).
    public private(set) var micMissing = false
    private var sleepWatch = SleepWatch()
    private var keptTapTask: Task<Void, Never>?
    private var rediscoverTask: Task<Void, Never>?
    static let keptTapGrace: Duration = .seconds(10)
    static let micMissingStatus = "Không thấy mic — đã rút? Các kênh app vẫn chạy; cắm lại là tự nhận."
    private var activeOutputUID: String?
    private var meterTimer: Timer?
    /// Meters at full rate (30 Hz) only while something shows them (mixer window, menu-bar panel, a web
    /// client); otherwise 2 Hz. Audio, feedback suppression and protection are unaffected.
    public var fastMeters = true {
        didSet {
            guard fastMeters != oldValue else { return }
            record(fastMeters ? "Meters: 30 Hz (a UI is showing them)" : "Meters: 2 Hz (no UI is showing them)")
            startMeterTimer()
        }
    }
    private var overloadListener: AudioObjectPropertyListenerBlock?
    private var overloads: UInt64 = 0
    private var carried = EngineStats()  // counters from previous engine instances (auto-restarts)
    private var restartTask: Task<Void, Never>?
    private var deviceReturn: DeviceReturn?
    private var deviceReturnTask: Task<Void, Never>?
    static let deviceReturnSettle: Duration = .milliseconds(1500)
    private var recentRestarts: [Date] = []
    private var generation = 0
    private var outputHold = PeakHold()
    private let logger = Logger(subsystem: "local.muzicbox.MuzicBox", category: "engine")

    /// One feedback suppressor (detector thread) per FS strip.
    private final class StripAnalysis {
        let suppressor: FeedbackSuppressor
        var fixedGeneration: Int
        init(suppressor: FeedbackSuppressor, fixedGeneration: Int) {
            self.suppressor = suppressor
            self.fixedGeneration = fixedGeneration
        }
    }

    public init(devices: DeviceManager, recording: RecordingController? = nil) {
        self.devices = devices
        self.recording = recording ?? RecordingController()
        devices.onDevicesChanged = { [weak self] in
            MainActor.assumeIsolated { self?.devicesChanged() }
        }
        self.recording.log = { [weak self] in self?.record($0) }
        self.recording.onStopStalled = { [weak self] in self?.restartForStalledRecording() }
        self.recording.channelNames = { [weak self] in self?.mixer.channels.map(\.name) ?? [] }
        self.recording.attachMixer(mixerKernel)
        // The kernels are permanent: give them the defaults now so a start only has to allocate.
        pushMixer(old: nil)
        pushAllRouting()
        pushSub()
        mb_monitor_set_level(monitorKernel, monitorLevelDb)
        mb_monitor_set_muted(monitorKernel, monitorMuted)
    }

    func strip(_ i: Int) -> UnsafeMutablePointer<MBStrip> { mb_mixer_strip(mixerKernel, Int32(i))! }

    // MARK: - Transport

    public func toggleRunning() async {
        if runState == .running || runState == .starting { stop() } else { await start() }
    }

    public func toggleMute() { isMuted.toggle() }

    /// Emergency mute (Esc). The output stage fades to silence within 5 ms (monitor and sub too).
    public func panicMute() {
        if !isMuted { record("Emergency MUTE") }
        isMuted = true
    }

    public func start() async { await start(user: true) }

    private func start(user: Bool) async {
        guard runState != .running, runState != .starting else { return }
        if user { sleepWatch.cancel() }
        cancelDeviceReturn()
        carried = EngineStats()
        recentRestarts.removeAll()
        await startEngine(user: user)
    }

    public func stop() {
        learning = [Bool](repeating: false, count: Self.channelCount)
        restartTask?.cancel()
        cancelDeviceReturn()
        sleepWatch.cancel()
        generation += 1
        recording.cancelAutoRestart("engine STOP")
        teardown()
        runState = .stopped
        record("Stopped")
    }

    /// Before system sleep: suspend muted, keeping the app taps (apps stay silent through the wake) and the
    /// recording (it goes on in a new take). After wake the devices are read again and the engine starts,
    /// still muted.
    public func prepareForSleep() {
        let active = runState == .running || runState == .starting
        sleepWatch.willSleep(engineActive: active)
        guard active else { return }
        isMuted = true
        restartTask?.cancel()
        cancelDeviceReturn()
        generation += 1
        teardown(keepTaps: true)
        runState = .stopped
        record("System sleep — muted and suspended, app taps kept")
    }

    public func resumeAfterWake(delay: Duration = .seconds(2)) async {
        devices.refresh()
        let wakeOf = sleepWatch.sleeps
        if sleepWatch.resumeOwed { try? await Task.sleep(for: delay) }
        devices.refresh()
        if deviceReturn != nil { rediscoverDevices() }
        guard sleepWatch.takeResume(wakeOf: wakeOf) else { return }
        switch EngineLifecycle.wakeAction(engineStopped: runState == .stopped, outputMissing: devices.outputMissing) {
        case .none:
            return
        case .waitForOutput:
            let uid = devices.selectedOutputUID ?? "?"
            record("System wake — output \(uid) not back yet, app taps released, waiting for it")
            destroyTaps()
            recording.cancelAutoRestart("output missing after wake")
            runState = .failed("Chưa thấy loa sau khi máy thức — sẽ tự chạy lại (MUTE) khi loa sẵn sàng.")
            deviceReturn = DeviceReturn(inputUID: nil, outputUID: uid, selectionPicks: devices.selectionPicks, wasMuted: true)
            rediscoverDevices()
        case .start:
            record("System wake — devices read again, starting muted")
            await start(user: false)
        }
    }

    /// After wake the HAL can bring devices back without a notification: read the list again every
    /// second while a lost device is awaited (up to 60 s).
    private func rediscoverDevices() {
        rediscoverTask?.cancel()
        rediscoverTask = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.deviceReturn != nil else { return }
                self.devices.refresh()
            }
        }
    }

    /// Call after the user changes device or buffer size: restarts only if currently running.
    public func applyRouting() async {
        guard runState == .running else { return }
        record("Configuration changed → restarting")
        teardown(keepTaps: true)
        await startEngine()
    }

    public func resetStats() {
        carried = EngineStats()
        // Live counters belong to the audio thread; subtract their current values instead of zeroing.
        carried.inputClips = 0 &- stripInputClips()
        if let o = outputUnit?.kernel { carried.outputClips = 0 &- mb_output_clips(o) }
        if let io = hardware?.io {
            carried.renderCycles = 0 &- mb_io_cycles(io)
            carried.discontinuities = 0 &- mb_io_discontinuities(io)
            carried.overBudget = 0 &- mb_io_over_budget(io)
            carried.ioErrors = 0 &- (mb_io_input_errors(io) &+ mb_io_render_errors(io))
        }
        overloads = 0
        stats = EngineStats()
        record("Counters reset")
    }

    // MARK: - Sources

    /// Changes one channel's source. A running engine restarts so taps and the aggregate are rebuilt
    /// (~1 s gap); interface-to-interface changes restart too (the strip's capture offset is set
    /// before the AUHAL starts — not real-time safe to change while it runs).
    public func setSource(_ source: ChannelSource, channel: Int) async {
        guard channelRouting.indices.contains(channel), channelRouting[channel].source != source else { return }
        suppressRoutingRestart = true
        channelRouting[channel].source = source
        suppressRoutingRestart = false
        record("CH \(channel + 1) source: \(source.label)")
        if runState == .running || runState == .starting {
            restartTask?.cancel()
            teardown(keepTaps: true)
            await startEngine()
        } else {
            channelStatus[channel] = nil
        }
    }

    @discardableResult
    public func setFeedback(_ on: Bool, channel: Int) -> Bool {
        mixer.setFeedback(on, channel: channel, routing: channelRouting)
    }

    @discardableResult
    public func setAutotune(_ on: Bool, channel: Int) -> Bool {
        mixer.setAutotune(on, channel: channel, routing: channelRouting)
    }

    /// Clears a channel's source and processing. The I/O stops before the strip is reset: a live mic must
    /// not lose its fader level or feedback suppressor first. Its MUTE is kept for the next source.
    public func removeChannel(_ channel: Int) async {
        guard channelRouting.indices.contains(channel), !channelRouting[channel].source.isOff else { return }
        let restarts = runState == .running || runState == .starting
        if restarts {
            restartTask?.cancel()
            teardown(keepTaps: true)
        }
        if learning[channel] { learning[channel] = false }
        suppressRoutingRestart = true
        channelRouting[channel] = ChannelRouting(muted: channelRouting[channel].muted)
        suppressRoutingRestart = false
        mixer.channels[channel] = MixerSettings.blankChannel(channel)
        channelStatus[channel] = nil
        record("CH \(channel + 1) removed")
        if restarts { await startEngine() }
    }

    /// MIC ON/OFF; restarts a running engine so the mic joins/leaves the I/O (~1 s gap, like a source change).
    public func setMicEnabled(_ on: Bool) async {
        guard on != micEnabled else { return }
        micEnabled = on
        record(on ? "MIC ON — opening the mic device again" : "MIC OFF — the mic device is not opened (apps/sub/speakers only)")
        if runState == .running || runState == .starting {
            restartTask?.cancel()
            teardown(keepTaps: true)
            await startEngine()
        }
    }

    // MARK: - Start / teardown

    private func startEngine(user: Bool = false) async {
        keptTapTask?.cancel()
        runState = .starting
        generation += 1
        let myGeneration = generation

        do {
            let routing = channelRouting
            // The input device is opened only with MIC ON and when some channel uses the interface;
            // otherwise it is nil from here on, so nothing below can open it.
            let wantsInterface = micEnabled && routing.contains { $0.source.usesInterface }
            let input: AudioDevice?
            if wantsInterface {
                if let d = devices.selectedInput {
                    input = d
                } else if devices.inputMissing {
                    input = nil
                } else {
                    throw Failure("Chưa chọn input (mic).")
                }
            } else {
                input = nil
            }
            micMissing = wantsInterface && input == nil
            guard let output = devices.selectedOutput else {
                throw Failure(devices.outputMissing ? "Không thấy loa đã chọn — đã rút? Chọn loa khác trong THIẾT LẬP."
                                                    : "Chưa chọn output (loa).")
            }
            guard input == nil || !requiresMicPermission || MicPermission.current == .granted else {
                throw Failure("Chưa có quyền micro (System Settings → Privacy & Security → Microphone).")
            }
            _ = StageUnits.register
            channelStatus = [String?](repeating: nil, count: Self.channelCount)

            let inName = input?.name ?? (micEnabled ? "no channel uses the interface (mic not opened)" : "MIC OFF")
            record("Start: \(inName) → \(output.name), buffer \(bufferSize)")
            record("Channel sources: " + routing.enumerated().filter { !$0.element.source.isOff }
                .map { "CH \($0.offset + 1) \($0.element.source.label)" }.joined(separator: ", "))

            // 1. Unify the sample rate at 48 kHz when every device in use supports it.
            await unifySampleRate([input, output].compactMap { $0 })

            // 2a. One process tap per distinct app source (channels with the same source share it).
            //     A failure only disables the channels using it.
            var tapErrors: [String: String] = [:]
            let appSources = routing.compactMap(\.source.appSource).reduce(into: [AppInputSource]()) { if !$0.contains($1) { $0.append($1) } }
            let tappedApps = Set(appSources.compactMap { s -> String? in if case .app(let id, _) = s { return id } else { return nil } })
            for src in appSources {
                let users = routing.indices.filter { routing[$0].source.appSource == src }.map { "CH \($0 + 1)" }.joined(separator: ", ")
                // "All apps" leaves out the apps other channels tap on their own (heard once, not twice).
                let excluded = src == .allApps ? tappedApps : []
                var lastError: String?
                // Same source as before a restart: reuse its tap (the app stayed muted through the gap).
                if let k = keptTaps.firstIndex(where: { $0.source == src && $0.excluded == excluded }) {
                    let tap = keptTaps.remove(at: k)
                    taps.append(tap)
                    tapUIDByKey[src.key] = tap.uid
                    record("\(users): keeping tap [\(tap.id)] for \(src.label)")
                    continue
                }
                // Right after an aggregate is torn down (restart), the HAL can refuse a new tap for a
                // moment (returns noErr but no object) — retry briefly.
                for attempt in 0..<15 {
                    do {
                        let tap = try ProcessTap.create(src, excludingBundleIDs: excluded)
                        taps.append(tap)
                        tapUIDByKey[src.key] = tap.uid
                        record("\(users): tap [\(tap.id)] for \(src.label)" + (excluded.isEmpty ? "" : " (except \(excluded.sorted().joined(separator: ", ")))")
                               + (attempt > 0 ? " (attempt \(attempt + 1))" : ""))
                        lastError = nil
                        break
                    } catch {
                        lastError = error.localizedDescription
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
                if let e = lastError {
                    tapErrors[src.key] = e
                    record("\(users): \(e)")
                }
                // Superseded by a newer start: drop only the taps this run made (kept ones belong to it).
                guard myGeneration == generation else {
                    taps.forEach { $0.destroy() }
                    taps = []
                    tapUIDByKey = [:]
                    return
                }
            }

            // 2b. Sub out device (must be a different device than the main output).
            subStatus = nil
            var subDevice: AudioDevice?
            if let uid = devices.selectedSubOutputUID {
                if let d = devices.selectedSubOutput {
                    if d.uid == output.uid {
                        subStatus = "Sub phải là thiết bị khác ngõ ra chính."
                    } else {
                        subDevice = d
                        setRateIfSupported(d)
                    }
                } else {
                    subStatus = "Không thấy thiết bị sub (\(Self.shortUID(uid))) — đã rút?"
                }
                if let s = subStatus { record("SUB: \(s)") }
            }

            // 2c. Monitor device (different from the main output and from the sub).
            monitorStatus = nil
            var monitorDevice: AudioDevice?
            if let uid = devices.selectedMonitorOutputUID {
                if let d = devices.selectedMonitorOutput {
                    if d.uid == output.uid {
                        monitorStatus = "Monitor phải là thiết bị khác ngõ ra chính."
                    } else if d.uid == subDevice?.uid {
                        monitorStatus = "Monitor phải là thiết bị khác sub."
                    } else {
                        monitorDevice = d
                        setRateIfSupported(d)
                    }
                } else {
                    monitorStatus = "Không thấy thiết bị monitor (\(Self.shortUID(uid))) — đã rút?"
                }
                if let s = monitorStatus { record("MONITOR: \(s)") }
            }

            // 2d. One clock domain: the output device directly, otherwise a private aggregate (always one
            //     with taps, a sub or a monitor device: they join it). The mic joins only when opened.
            let needsAggregate = !taps.isEmpty || subDevice != nil || monitorDevice != nil || (input != nil && input?.id != output.id)
            if !needsAggregate {
                ioDevice = output.id
                record(input == nil ? "No input, no tap/sub/monitor → using the speakers directly (output only)"
                                    : "Input and output are the same device → using it directly")
            } else {
                let agg = try AggregateDevice.create(inputUID: input?.uid, outputUID: output.uid, tapUIDs: taps.map(\.uid),
                                                     subUID: subDevice?.uid, monitorUID: monitorDevice?.uid)
                aggregate = agg
                try await agg.waitUntilReady()
                ioDevice = agg.id
                setNominalRate(agg.id, Self.preferredSampleRate)
                record("Aggregate [\(agg.id)] sub-devices: \(agg.subDeviceUIDs.joined(separator: ", "))")
                for (label, d) in [("mic", input), ("sub", subDevice), ("monitor", monitorDevice)] {
                    guard let d, d.uid != output.uid else { continue }
                    record("Drift compensation for \(label): \(agg.driftCompensationEnabled(uid: d.uid).map { $0 ? "ON" : "OFF" } ?? "unreadable")")
                }
            }
            guard myGeneration == generation else { return }
            // Inputs are captured only for the interface and/or taps; otherwise the AUHAL is output-only.
            let captureInput = input != nil || !taps.isEmpty
            micStatus = !micEnabled && captureInput ? Self.micOffWarning(output: output, sub: subDevice, monitor: monitorDevice) : nil
            if let w = micStatus { record("MIC OFF: \(w)") }
            if micMissing {
                micStatus = Self.micMissingStatus
                record("Mic \(devices.selectedInputUID ?? "?") not present — running without it; it rejoins when plugged in")
            }

            // 3. IO buffer size (set on the device; the AUHAL follows it).
            let bufStatus = CA.set(ioDevice, CA.address(kAudioDevicePropertyBufferFrameSize), bufferSize)
            if bufStatus != noErr { record("Could not set buffer \(bufferSize) (OSStatus \(bufStatus))") }

            // 4. Where every strip reads and where sub/monitor write, from the real layout.
            let layout = AggregateLayout.read(device: ioDevice, uid: aggregate?.uid ?? output.uid, expectedTaps: taps)
            self.layout = layout
            record("Layout: \(layout.summary)")
            let halIn = CA.channelCount(ioDevice, scope: kAudioObjectPropertyScopeInput)
            if captureInput && halIn != layout.totalInputs {
                record("Layout warning: the HAL reports \(halIn) inputs, the members add up to \(layout.totalInputs)")
            }
            var plans = ChannelPlanner.strips(sources: routing.map(\.source), micEnabled: micEnabled, interfaceUID: input?.uid,
                                              tapUIDs: tapUIDByKey, layout: layout)
            for i in plans.indices {
                if let src = routing[i].source.appSource, let e = tapErrors[src.key] { plans[i] = StripPlan(status: e) }
                if micMissing, micEnabled, routing[i].source.usesInterface { plans[i] = StripPlan(status: Self.micMissingStatus) }
                if plans[i].channels > 0, captureInput, plans[i].offset + plans[i].channels > halIn {
                    plans[i] = StripPlan(status: "Kênh \(plans[i].offset + 1) không có trong thiết bị (\(halIn) kênh vào)")
                }
            }

            // 5. Mixer + hardware I/O on our device.
            let rate = CA.get(ioDevice, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self) ?? Self.preferredSampleRate
            guard mb_mixer_allocate(mixerKernel, HardwareIO.maxFrames, rate) else { throw Failure("Không cấp phát được mixer.") }
            for (i, p) in plans.enumerated() {
                _ = mb_mixer_set_source(mixerKernel, Int32(i), UInt32(p.offset), UInt32(p.channels))
            }
            channelActive = plans.map { $0.channels > 0 }
            channelWidths = plans.map { min($0.channels, 2) }
            channelStatus = plans.map(\.status)
            for (i, p) in plans.enumerated() where !routing[i].source.isOff {
                record("CH \(i + 1) [\(mixer.channels[i].name)] \(routing[i].source.label): "
                       + (p.channels > 0 ? "inputs \(AggregateLayout.range(p.offset, p.channels))" : (p.status ?? "off")))
            }
            let hardware = try HardwareIO(device: ioDevice, enableInput: captureInput, mixer: mixerKernel)
            if hardware.sampleRate != rate {
                guard mb_mixer_allocate(mixerKernel, HardwareIO.maxFrames, hardware.sampleRate) else { throw Failure("Không cấp phát được mixer.") }
                guard mb_io_set_mixer(hardware.io, mixerKernel) else { throw Failure("Không cấp phát được buffer mixer I/O.") }
            }
            // The sub stage always runs (it also does MAIN OUT mute); its outputs exist only with a sub device.
            mb_sub_reset(subKernel, hardware.sampleRate)
            mb_io_set_sub(hardware.io, subKernel, 0, 0)
            if let subDevice {
                if let o = ChannelPlanner.outputs(of: subDevice.uid, layout: layout), o.offset + o.channels <= Int(hardware.deviceOutputChannels) {
                    mb_io_set_sub(hardware.io, subKernel, UInt32(o.offset), UInt32(o.channels))
                    subActive = true
                    record("SUB: \(subDevice.name) = outputs \(AggregateLayout.range(o.offset, o.channels))")
                } else {
                    subStatus = "Thiết bị sub chưa xuất hiện trong aggregate (\(hardware.deviceOutputChannels) kênh ra)."
                    record("SUB: \(subStatus!)")
                }
            }
            mb_monitor_reset(monitorKernel, hardware.sampleRate)
            mb_io_set_monitor(hardware.io, monitorKernel, 0, 0)
            if let monitorDevice {
                if let o = ChannelPlanner.outputs(of: monitorDevice.uid, layout: layout), o.offset + o.channels <= Int(hardware.deviceOutputChannels) {
                    mb_io_set_monitor(hardware.io, monitorKernel, UInt32(o.offset), UInt32(o.channels))
                    monitorActive = true
                    record("MONITOR: \(monitorDevice.name) = outputs \(AggregateLayout.range(o.offset, o.channels))")
                } else {
                    monitorStatus = "Thiết bị monitor chưa xuất hiện trong aggregate (\(hardware.deviceOutputChannels) kênh ra)."
                    record("MONITOR: \(monitorStatus!)")
                }
            }
            self.hardware = hardware
            let stereo = AVAudioFormat(standardFormatWithSampleRate: hardware.sampleRate, channels: 2)!
            record("I/O: device \(ioDevice), \(hardware.deviceInputChannels) in / \(hardware.deviceOutputChannels) out @ \(Int(hardware.sampleRate)) Hz, "
                   + "\(channelActive.filter { $0 }.count) active channels" + (micEnabled ? "" : ", MIC OFF"))

            // 6. AVAudioEngine in manual-rendering realtime mode, driven by the AUHAL callback.
            let engine = AVAudioEngine()
            self.engine = engine
            try engine.enableManualRenderingMode(.realtime, format: stereo, maximumFrameCount: HardwareIO.maxFrames)
            try hardware.bind(engine: engine, micFormat: stereo)

            let outAV = try await AVAudioUnit.instantiate(with: StageUnits.outputDescription, options: [])
            let revSrcAV = try await AVAudioUnit.instantiate(with: StageUnits.busSourceDescription, options: [])
            let echoSrcAV = try await AVAudioUnit.instantiate(with: StageUnits.busSourceDescription, options: [])
            let reverbAV = try await AVAudioUnit.instantiate(with: StageUnits.reverbDescription, options: [])
            let revRetAV = try await AVAudioUnit.instantiate(with: StageUnits.gainDescription, options: [])
            let echoRetAV = try await AVAudioUnit.instantiate(with: StageUnits.gainDescription, options: [])
            let echoToRevAV = try await AVAudioUnit.instantiate(with: StageUnits.gainDescription, options: [])
            guard myGeneration == generation else { return }
            guard let outStage = outAV.auAudioUnit as? OutputStageUnit,
                  let revSrc = revSrcAV.auAudioUnit as? AppSourceUnit, let echoSrc = echoSrcAV.auAudioUnit as? AppSourceUnit,
                  let reverbStage = reverbAV.auAudioUnit as? ReverbStageUnit,
                  let revRet = revRetAV.auAudioUnit as? GainStageUnit, let echoRet = echoRetAV.auAudioUnit as? GainStageUnit,
                  let echoToRev = echoToRevAV.auAudioUnit as? GainStageUnit else {
                throw Failure("Không nạp được DSP stage nội bộ.")
            }
            outputUnit = outStage
            reverbUnit = reverbStage
            reverbReturnUnit = revRet
            echoReturnUnit = echoRet
            echoToReverbUnit = echoToRev
            if reverbStage.kernel.pointee.reverb == nil { record("REVERB: kernel allocation failed, the reverb stays silent") }
            // The sources read the mixer buses of the same cycle (the mixer ran before the engine).
            mb_app_set_source(revSrc.kernel, hardware.reverbView)
            mb_app_set(revSrc.kernel, 0, 0, false)
            mb_app_set_source(echoSrc.kernel, hardware.echoView)
            mb_app_set(echoSrc.kernel, 0, 0, false)
            let fx = BusEffects()
            busFX = fx
            pushParameters()

            // MAIN bus (input node) ───────────────────────────────────────────────────────┐ in 0
            // REVERB → source → reverbIn ─→ FDN (100 % wet) → reverb return ────────────────┤ in 1
            // ECHO → source → delay (100 % wet) ─┬→ echo return ───────────────────────────┤ in 2 → bus → main PEQ → limiter → master → out
            //                                    └→ echo → reverb send → reverbIn
            // Both split paths are plain effects at one format and meet again at `bus`, as the engine requires.
            let bus = AVAudioMixerNode()
            let reverbIn = AVAudioMixerNode()
            let mainEQ = BusEffects.makePEQ()
            BusEffects.configure(mainEQ, self.mainEQ)
            mainEQNode = mainEQ
            [bus, reverbIn, revSrcAV, echoSrcAV, reverbAV, revRetAV, echoRetAV, echoToRevAV, fx.delay, mainEQ, fx.limiter, outAV]
                .forEach(engine.attach)
            engine.connect(engine.inputNode, to: bus, fromBus: 0, toBus: 0, format: stereo)
            engine.connect(revSrcAV, to: reverbIn, fromBus: 0, toBus: 0, format: stereo)
            engine.connect(echoToRevAV, to: reverbIn, fromBus: 0, toBus: 1, format: stereo)
            engine.connect(reverbIn, to: reverbAV, format: stereo)
            engine.connect(reverbAV, to: revRetAV, format: stereo)
            engine.connect(revRetAV, to: bus, fromBus: 0, toBus: 1, format: stereo)
            engine.connect(echoSrcAV, to: fx.delay, format: stereo)
            engine.connect(fx.delay, to: [AVAudioConnectionPoint(node: echoRetAV, bus: 0), AVAudioConnectionPoint(node: echoToRevAV, bus: 0)],
                           fromBus: 0, format: stereo)
            engine.connect(echoRetAV, to: bus, fromBus: 0, toBus: 2, format: stereo)
            record("FX graph: delay output feeds \(engine.outputConnectionPoints(for: fx.delay, outputBus: 0).count) nodes (echo return, echo → reverb)")
            engine.connect(bus, to: mainEQ, format: stereo)
            engine.connect(mainEQ, to: fx.limiter, format: stereo)
            engine.connect(fx.limiter, to: outAV, format: stereo)
            engine.connect(outAV, to: engine.mainMixerNode, format: stereo)
            engine.mainMixerNode.outputVolume = 1

            engine.prepare()
            try engine.start()
            try hardware.start()
            releaseUnusedKeptTaps()
            updateAnalysis()
            updateKeyTracking()

            activeInputUID = input?.uid
            activeOutputUID = output.uid
            installObservers()
            session = readSession(input: input, output: output, inChannels: hardware.deviceInputChannels,
                                  outChannels: hardware.deviceOutputChannels)
            record("DSP latency: \(fx.latencyBreakdown); slowest strip (autotune) \(String(format: "%.2f", maxStripLatency() * 1000)) ms")
            if let s = session {
                record(String(format: "Running: %.0f Hz, buffer %u, estimated latency %.2f ms",
                              s.sampleRate, s.bufferFrames, s.estimatedLatencyMs))
            }
            runningSince = Date()
            runState = .running
            let mixLatency = fx.mainLatency + mainEQ.auAudioUnit.latency
            if EngineLifecycle.micShouldRejoin(running: true, micMissing: micMissing, inputPresent: devices.selectedInput != nil) {
                record("Mic \(devices.selectedInputUID ?? "?") came back while starting — restarting with it")
                scheduleRestart()
            }
            recording.engineDidStart(RecordingEngineContext(
                io: hardware.io, output: outStage.kernel, sampleRate: hardware.sampleRate,
                bufferFrames: session?.bufferFrames ?? bufferSize, channelWidths: channelWidths,
                channelNames: mixer.channels.map(\.name), mixLatencyFrames: Int((mixLatency * hardware.sampleRate).rounded())))
            // The HAL starts some IO a moment after AudioOutputUnitStart returns: check the mic after ~1 s.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.generation == myGeneration, self.runState == .running else { return }
                self.record(self.micUsageLine())
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            record("ERROR: \(message)")
            // A failed START by the user releases the taps at once; a failed automatic restart keeps them
            // (no burst from the apps) and releases them if the engine is still down after a grace period.
            let keep = EngineLifecycle.keepTapsOnFailure(userStart: user, superseded: myGeneration != generation)
            teardown(keepTaps: keep)
            if myGeneration == generation {
                recording.cancelAutoRestart("engine failed")
                runState = .failed(message)
                if keep { releaseKeptTapsLater("a failed restart") }
            }
        }
    }

    /// `keepTaps`: a restart keeps the app taps (and so keeps those apps muted) — `startEngine` reuses
    /// the ones still wanted and drops the rest. STOP and a failed user START release them (apps play normally).
    private func teardown(keepTaps: Bool = false) {
        meterTimer?.invalidate()
        meterTimer = nil
        removeOverloadListener()

        // Keep counters across auto-restarts (read before the kernels go away).
        carried = currentStats()
        overloads = 0
        removeDeviceListeners()
        stopAnalysis()   // detector threads off before anything they read can change
        stopKeyTracking()   // the key tracker reads the mixer's key ring: off before the mixer is freed
        hardware?.dispose()  // stop the hardware callback before tearing down the engine
        recording.engineDidStopIO()
        hardware = nil
        engine?.stop()
        engine = nil
        mb_mixer_deallocate(mixerKernel)   // after the AUHAL stopped: nothing renders any more
        outputUnit = nil
        reverbUnit = nil
        reverbReturnUnit = nil
        echoReturnUnit = nil
        echoToReverbUnit = nil
        busFX = nil
        mainEQNode = nil
        channelActive = [Bool](repeating: false, count: Self.channelCount)
        channelWidths = [Int](repeating: 0, count: Self.channelCount)
        subActive = false
        subMeter = .silent
        monitorActive = false
        monitorMeter = .silent
        live = LiveMeters()
        stripDynamics = [DynamicsReadout](repeating: .idle, count: Self.channelCount)
        channelFeedback = [FeedbackSnapshot](repeating: .empty, count: Self.channelCount)
        channelNotches = [[NotchInfo]](repeating: [], count: Self.channelCount)
        aggregate?.destroy()
        aggregate = nil
        if keepTaps {
            keptTaps += taps   // muted taps live on; startEngine reuses them
            taps = []
            tapUIDByKey = [:]
        } else {
            destroyTaps()   // after the aggregate that contains them
        }
        ioDevice = AudioDeviceID(kAudioObjectUnknown)
        micStatus = nil
        micMissing = false
        activeInputUID = nil
        activeOutputUID = nil
        session = nil
        layout = nil
        runningSince = nil
        outputMeter = .silent
    }

    private func destroyTaps() {
        keptTapTask?.cancel()
        keptTapTask = nil
        (taps + keptTaps).forEach { $0.destroy() }
        taps = []
        keptTaps = []
        tapUIDByKey = [:]
    }

    /// Taps kept from the previous run that this run doesn't use: released once the new I/O plays
    /// (an app that left every channel becomes audible again only then).
    private func releaseKeptTapsLater(_ why: String) {
        keptTapTask?.cancel()
        guard !keptTaps.isEmpty else { return }
        keptTapTask = Task { [weak self] in
            try? await Task.sleep(for: Self.keptTapGrace)
            guard !Task.isCancelled, let self, self.runState != .running, self.runState != .starting else { return }
            self.destroyTaps()
            self.record("Engine still down \(Self.keptTapGrace) after \(why) — app taps released")
        }
    }

    private func releaseUnusedKeptTaps() {
        keptTaps.forEach { $0.destroy() }
        keptTaps = []
    }

    // MARK: - Pushing parameters

    /// Channels allowed to run the feedback suppressor / autotune: the first two that enable it.
    private static func allowed(_ indices: [Int], max: Int) -> Set<Int> { Set(indices.prefix(max)) }

    private func mixerChanged(from old: MixerSettings) {
        guard mixer != old else { return }
        // (Assigning inside didSet does not re-enter it.)
        if mixer.channels.count != Self.channelCount { mixer = mixer.normalized() }
        pushMixer(old: old)
        // Learned notches / FS parameters to the running detectors; FS on/off starts/stops them.
        for i in mixer.channels.indices {
            let ch = mixer.channels[i], previous = old.channels.indices.contains(i) ? old.channels[i] : nil
            if let a = analysis[i] {
                if previous?.feedback != ch.feedback { a.suppressor.setParams(ch.feedback) }
                if previous?.notches != ch.notches {
                    a.fixedGeneration += 1
                    a.suppressor.setFixed(ch.notches, generation: a.fixedGeneration)
                }
            }
        }
        updateAnalysis()
        updateLatency()
        updateKeyTracking()
    }

    /// `old` nil = push everything.
    private func pushMixer(old: MixerSettings?) {
        let fs = Self.allowed(mixer.feedbackChannels, max: MixerSettings.maxFeedbackChannels)
        let tune = Self.allowed(mixer.tuneChannels, max: MixerSettings.maxTuneChannels)
        let oldFS = old.map { Self.allowed($0.feedbackChannels, max: MixerSettings.maxFeedbackChannels) }
        let oldTune = old.map { Self.allowed($0.tuneChannels, max: MixerSettings.maxTuneChannels) }
        for i in mixer.channels.indices {
            let previous = old.flatMap { $0.channels.indices.contains(i) ? $0.channels[i] : nil }
            let fsAllowed = fs.contains(i), tuneAllowed = tune.contains(i)
            let oldFSAllowed = oldFS.map { $0.contains(i) }, oldTuneAllowed = oldTune.map { $0.contains(i) }
            guard previous != mixer.channels[i] || oldFSAllowed != fsAllowed || oldTuneAllowed != tuneAllowed else { continue }
            StripPush.push(strip(i), mixer.channels[i], old: previous, fsAllowed: fsAllowed, tuneAllowed: tuneAllowed,
                           oldFSAllowed: oldFSAllowed, oldTuneAllowed: oldTuneAllowed)
        }
        if old?.reverb != mixer.reverb || old?.echo != mixer.echo || old?.limiter != mixer.limiter {
            pushEffects()
        }
    }

    private func pushEffects() {
        busFX?.apply(echo: mixer.echo, limiter: mixer.limiter)
        let r = mixer.reverb, e = mixer.echo
        if let k = reverbUnit?.kernel {
            var p = r.kernelParams
            mb_reverb_stage_set_params(k, &p)
            mb_reverb_stage_set_enabled(k, r.enabled)
        }
        if let k = reverbReturnUnit?.kernel { mb_gain_set(k, r.returnDb, r.returnsSilence) }
        if let k = echoReturnUnit?.kernel { mb_gain_set(k, e.returnDb, e.returnsSilence) }
        if let k = echoToReverbUnit?.kernel { mb_gain_set(k, e.toReverbDb, !e.feedsReverb) }
    }

    private func routingChanged(from old: [ChannelRouting]) {
        if channelRouting.count != Self.channelCount { channelRouting = ChannelRouting.normalized(channelRouting) }
        guard channelRouting != old else { return }
        for i in channelRouting.indices where i >= old.count || channelRouting[i] != old[i] {
            StripPush.push(strip(i), routing: channelRouting[i])
        }
        onRoutingChange?(channelRouting)
        let sourcesChanged = channelRouting.map(\.source) != old.map(\.source)
        if sourcesChanged { updateKeyTracking() }   // key sources follow the app-source channels
        guard sourcesChanged, !suppressRoutingRestart, runState == .running || runState == .starting else { return }
        record("Channel source changed → restarting")
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            guard let self else { return }
            self.teardown(keepTaps: true)
            await self.startEngine()
        }
    }

    private func pushAllRouting() {
        for i in channelRouting.indices { StripPush.push(strip(i), routing: channelRouting[i]) }
        pushKeySources()
    }

    private func pushSub() {
        let s = sub
        // MUTE (panic) silences the sub too: in aux mode it does not pass the master/output stage.
        mb_sub_set(subKernel, s.enabled, s.crossoverHz, s.mainHighPass, s.subsonicOn, s.subsonicHz, s.invert, s.delayMs,
                   s.levelDb, s.muted || isMuted)
        mb_sub_set_eq(subKernel, 0, s.eq1.frequency, s.eq1.gainDb, s.eq1.q)
        mb_sub_set_eq(subKernel, 1, s.eq2.frequency, s.eq2.gainDb, s.eq2.q)
        mb_sub_set_aux(subKernel, s.source == .aux)
    }

    private func pushParameters() {
        pushMixer(old: nil)
        pushAllRouting()
        pushSub()
        pushEffects()
        mb_monitor_set_level(monitorKernel, monitorLevelDb)
        mb_monitor_set_muted(monitorKernel, monitorMuted)
        mb_monitor_set_panic(monitorKernel, isMuted)
        if let k = outputUnit?.kernel {
            mb_output_set_volume_db(k, masterVolumeDb)
            mb_output_set_muted(k, isMuted)
        }
    }

    /// The slowest strip's latency (seconds): autotune is the only strip kernel with delay.
    private func maxStripLatency() -> TimeInterval {
        let tune = Self.allowed(mixer.tuneChannels, max: MixerSettings.maxTuneChannels)
        return tune.filter { channelActive[$0] }.map { TimeInterval(mb_tune_latency(mb_strip_tune(strip($0)))) }.max() ?? 0
    }

    private func updateLatency() {
        guard let fx = busFX, var info = session else { return }
        let seconds = fx.mainLatency + maxStripLatency() + (mainEQNode?.auAudioUnit.latency ?? 0)
        let frames = UInt32((seconds * info.sampleRate).rounded())
        if frames != info.dspLatencyFrames { info.dspLatencyFrames = frames; session = info }
    }

    /// MIC OFF with a tap needs the AUHAL input element; every aggregate member that has its own input
    /// streams (a USB interface used as output, a sub/monitor device with inputs) is then captured too,
    /// and Core Audio may start those inputs (an interface's built-in mic → indicator on). There is no
    /// public per-sub-device switch to exclude a member's inputs, so this is reported instead of hidden.
    nonisolated static func micOffWarning(output: AudioDevice, sub: AudioDevice?, monitor: AudioDevice? = nil) -> String? {
        var seen = Set<String>()
        let withInputs = [output, sub, monitor].compactMap { $0 }.filter { $0.hasInput && seen.insert($0.uid).inserted }.map(\.name)
        guard !withInputs.isEmpty else { return nil }
        return "\(withInputs.joined(separator: ", ")) có ngõ vào riêng — khi dùng tap app, macOS có thể vẫn mở ngõ vào đó (đèn mic có thể sáng)."
    }

    /// Verification of MIC OFF: whether the selected mic device is running in any process
    /// (kAudioDevicePropertyDeviceIsRunningSomewhere; expected 0 with MIC OFF unless another app uses it).
    public func micUsageLine() -> String {
        guard let mic = devices.selectedInput else { return "Mic check: no mic device selected" }
        let running = AudioDevice.isRunningSomewhere(mic.id).map { $0 ? "1" : "0" } ?? "?"
        var line = "Mic check: \(mic.name) IsRunningSomewhere = \(running)"
            + " — MIC \(micEnabled ? "ON" : "OFF")" + (micEnabled ? "" : " (expected 0 unless another app uses the mic)")
        if mic.uid == devices.selectedOutputUID { line += " (same device as the speakers: 1 while playing)" }
        // IsRunningSomewhere counts every app; these say whether MuzicBox itself captures (a tap counts
        // as input too) and who else does.
        let own = ProcessTap.ownProcessIsRunningInput().map { $0 ? "1" : "0" } ?? "?"
        let others = ProcessTap.processesRunningInput()
        line += "; MuzicBox IsRunningInput = \(own)" + (taps.isEmpty ? "" : " (includes app taps)")
            + "; processes capturing: \(others.isEmpty ? "none" : others.joined(separator: ", "))"
        return line
    }

    // MARK: - Hardware helpers

    /// `devices`: the output, plus the mic when it is opened (a MIC OFF start never touches the mic's rate).
    private func unifySampleRate(_ devices: [AudioDevice]) async {
        let rate = Self.preferredSampleRate
        guard devices.allSatisfy({ $0.supports(sampleRate: rate) }) else {
            record("Not every device supports 48 kHz — left as is (\(devices.map { "\($0.nominalSampleRate)" }.joined(separator: " / ")))")
            return
        }
        for device in devices where device.nominalSampleRate != rate {
            setNominalRate(device.id, rate)
        }
        // Rate changes are asynchronous in the HAL.
        for _ in 0..<50 {
            if devices.allSatisfy({ CA.get($0.id, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self) == rate }) { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        record("Warning: sample rate not at 48 kHz after 1 s")
    }

    private func setRateIfSupported(_ d: AudioDevice) {
        if d.supports(sampleRate: Self.preferredSampleRate), d.nominalSampleRate != Self.preferredSampleRate {
            setNominalRate(d.id, Self.preferredSampleRate)
        }
    }

    private func setNominalRate(_ device: AudioDeviceID, _ rate: Double) {
        let status = CA.set(device, CA.address(kAudioDevicePropertyNominalSampleRate), Float64(rate))
        if status != noErr { record("Could not set the sample rate of device \(device) (OSStatus \(status))") }
    }

    nonisolated static func shortUID(_ uid: String) -> String { uid.split(separator: ":").dropFirst().first.map(String.init) ?? "?" }

    private func readSession(input: AudioDevice?, output: AudioDevice, inChannels: UInt32, outChannels: UInt32) -> SessionInfo {
        let rate = CA.get(ioDevice, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self) ?? 0
        let buffer = CA.get(ioDevice, CA.address(kAudioDevicePropertyBufferFrameSize), as: UInt32.self) ?? bufferSize
        // Fresh reads (the rate change may have altered latencies); take the larger of the
        // sub-device and aggregate figures so the estimate never under-reports.
        // No interface opened: no mic leg in the round trip (0 input frames).
        var inHW = input.map { (AudioDevice.load($0.id) ?? $0).inputHardwareLatency } ?? 0
        let freshOut = AudioDevice.load(output.id) ?? output
        var outHW = freshOut.outputHardwareLatency
        if aggregate != nil, let agg = AudioDevice.load(ioDevice) {
            record("HW latency (frames) — mic: \(inHW), speakers: \(outHW), aggregate reports in/out: \(agg.inputHardwareLatency)/\(agg.outputHardwareLatency)")
            if input != nil { inHW = max(inHW, agg.inputHardwareLatency) }
            outHW = max(outHW, agg.outputHardwareLatency)
        }
        let dsp = (busFX?.mainLatency ?? 0) + maxStripLatency() + (mainEQNode?.auAudioUnit.latency ?? 0)
        return SessionInfo(
            inputName: input?.name ?? (micEnabled ? "—" : "MIC OFF"),
            outputName: output.name,
            usesAggregate: aggregate != nil,
            driftCompensation: aggregate?.inputDriftCompensationEnabled,
            sampleRate: rate,
            bufferFrames: buffer,
            inputHardwareFrames: inHW,
            outputHardwareFrames: outHW,
            inputChannels: inChannels,
            outputChannels: outChannels,
            dspLatencyFrames: UInt32((dsp * rate).rounded())
        )
    }

    // MARK: - Observers

    private func installObservers() {
        // HAL missed its deadline.
        var address = CA.address(kAudioDeviceProcessorOverload)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.overloads += 1 }
        }
        if AudioObjectAddPropertyListenerBlock(ioDevice, &address, DispatchQueue.main, block) == noErr {
            overloadListener = block
        }

        // The device changed underneath us (rate, channel layout, died) → rebuild.
        let watched: [(AudioObjectPropertySelector, String)] = [
            (kAudioDevicePropertyNominalSampleRate, "sample rate"),
            (kAudioDevicePropertyStreamConfiguration, "channel layout"),
            (kAudioDevicePropertyDeviceIsAlive, "device no longer alive"),
        ]
        for (selector, label) in watched {
            var a = CA.address(selector, kAudioObjectPropertyScopeWildcard)
            let device = ioDevice
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                // A notification can arrive after a restart replaced the device: only act on our current one.
                MainActor.assumeIsolated {
                    guard let self, self.ioDevice == device else { return }
                    self.configurationChanged(label)
                }
            }
            if AudioObjectAddPropertyListenerBlock(ioDevice, &a, DispatchQueue.main, listener) == noErr {
                deviceListeners.append((a, listener))
            }
        }

        startMeterTimer()
    }

    private func startMeterTimer() {
        guard runState == .running || runState == .starting || meterTimer != nil else { return }
        meterTimer?.invalidate()
        let timer = Timer(timeInterval: fastMeters ? 1.0 / 30.0 : 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollMeters() }
        }
        timer.tolerance = fastMeters ? 0.005 : 0.1
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
        if runState == .running { pollMeters() }
    }

    private func removeDeviceListeners() {
        for (address, block) in deviceListeners {
            var a = address
            AudioObjectRemovePropertyListenerBlock(ioDevice, &a, DispatchQueue.main, block)
        }
        deviceListeners.removeAll()
    }

    private func removeOverloadListener() {
        guard let block = overloadListener, ioDevice != kAudioObjectUnknown else { return }
        var address = CA.address(kAudioDeviceProcessorOverload)
        AudioObjectRemovePropertyListenerBlock(ioDevice, &address, DispatchQueue.main, block)
        overloadListener = nil
    }

    private func configurationChanged(_ what: String) {
        // Core Audio can deliver a change that was queued before STOP removed the listeners
        // (stopping the hardware itself triggers some). Never restart an engine the user stopped.
        guard runState == .running || runState == .starting else {
            record("Ignoring configuration change (\(what)) — stopped")
            return
        }
        carried.configChanges += 1
        record("Device configuration changed: \(what) → restarting")
        scheduleRestart()
    }

    /// Output gone: stop muted rather than re-route to other speakers, and release the taps so the
    /// apps play from the Mac's own output. Mic gone: keep the app channels running without it.
    /// Mic back: restart so it joins again.
    private func devicesChanged() {
        if deviceReturn != nil {
            checkDeviceReturn()
            return
        }
        guard runState == .running || runState == .starting else { return }
        let present = Set(devices.devices.map(\.uid))
        if let outputUID = activeOutputUID, !present.contains(outputUID) {
            let inputLost = activeInputUID.map { !present.contains($0) } ?? false
            let watch = DeviceReturn(inputUID: activeInputUID, outputUID: outputUID,
                                     selectionPicks: devices.selectionPicks, wasMuted: isMuted)
            restartTask?.cancel()
            generation += 1
            isMuted = true
            recording.cancelAutoRestart("device lost")
            teardown()
            record("Output device \(outputUID) lost" + (inputLost ? " (mic too)" : "") + " — stopped, muted, app taps released")
            runState = .failed("Mất loa — đã dừng và MUTE; các app phát lại qua loa của máy. Sẽ tự chạy lại khi loa quay lại.")
            deviceReturn = watch
            return
        }
        if let uid = activeInputUID, !present.contains(uid) {
            record("Mic \(uid) lost — restarting without it")
            scheduleRestart()
        } else if EngineLifecycle.micShouldRejoin(running: runState == .running, micMissing: micMissing,
                                                  inputPresent: devices.selectedInput != nil) {
            record("Mic \(devices.selectedInputUID ?? "?") is back — restarting with it")
            scheduleRestart()
        }
    }

    private func cancelDeviceReturn() {
        rediscoverTask?.cancel()
        rediscoverTask = nil
        deviceReturnTask?.cancel()
        deviceReturnTask = nil
        deviceReturn = nil
    }

    private func deviceReturnDecision() -> DeviceReturn.Decision? {
        guard let watch = deviceReturn else { return nil }
        guard case .failed = runState else { return .abandon }
        return watch.decide(present: Set(devices.devices.map(\.uid)), selectionPicks: devices.selectionPicks)
    }

    private func checkDeviceReturn() {
        switch deviceReturnDecision() {
        case nil, .wait?:
            deviceReturnTask?.cancel()
            deviceReturnTask = nil
        case .abandon?:
            record(devices.selectionPicks != deviceReturn?.selectionPicks
                   ? "Lost device watch dropped: a device was picked"
                   : "Lost device watch dropped: the engine state changed")
            cancelDeviceReturn()
        case .restart?:
            guard deviceReturnTask == nil else { return }
            deviceReturnTask = Task { [weak self] in
                try? await Task.sleep(for: Self.deviceReturnSettle)
                guard !Task.isCancelled, let self else { return }
                await self.restartAfterDeviceReturn()
            }
        }
    }

    private func restartAfterDeviceReturn() async {
        guard deviceReturnDecision() == .restart, let watch = deviceReturn else {
            deviceReturnTask = nil
            return
        }
        cancelDeviceReturn()
        if let uid = watch.inputUID { devices.selectedInputUID = uid }
        devices.selectedOutputUID = watch.outputUID
        record("Lost device is back → restarting")
        await start(user: false)
        if runState == .running { isMuted = watch.muteAfterRestart }
    }

    private func scheduleRestart() {
        restartTask?.cancel()
        let scheduledGeneration = generation
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            // STOP (or any other start/stop) since this was scheduled wins.
            guard self.generation == scheduledGeneration, self.runState == .running || self.runState == .starting else { return }
            let now = Date()
            self.recentRestarts = self.recentRestarts.filter { now.timeIntervalSince($0) < 10 } + [now]
            if self.recentRestarts.count > 5 {
                self.generation += 1
                self.recording.cancelAutoRestart("too many restarts")
                self.teardown(keepTaps: true)
                self.releaseKeptTapsLater("too many restarts")
                self.runState = .failed("Thiết bị liên tục đổi cấu hình — đã dừng. Bấm START để thử lại.")
                self.record("Too many restarts within 10 s — stopping")
                return
            }
            self.carried.restarts += 1
            self.teardown(keepTaps: true)
            await self.startEngine()
        }
    }

    private func restartForStalledRecording() {
        guard runState == .running else { return }
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            guard let self else { return }
            self.teardown(keepTaps: true)
            await self.startEngine()
        }
    }

    // MARK: - Feedback suppressors (one per FS strip)

    /// Starts/stops detector threads so exactly the running, active strips allowed to use the feedback
    /// suppressor have one.
    private func updateAnalysis() {
        let rate = hardware?.sampleRate ?? 0
        let wanted: Set<Int> = (runState == .running || runState == .starting) && hardware != nil
            ? Self.allowed(mixer.feedbackChannels, max: MixerSettings.maxFeedbackChannels).filter { channelActive[$0] }
            : []
        for i in analysis.keys where !wanted.contains(i) {
            analysis[i]?.suppressor.stop()
            analysis[i] = nil
            channelFeedback[i] = .empty
            channelNotches[i] = []
        }
        for i in wanted where analysis[i] == nil {
            let ch = mixer.channels[i]
            let generation = 1
            let fs = FeedbackSuppressor(kernel: mb_strip_fs(strip(i)), sampleRate: rate, params: ch.feedback, fixed: ch.notches,
                                        fixedGeneration: generation) { [weak self] snap in
                DispatchQueue.main.async { self?.receive(snap, channel: i) }
            }
            fs.setLearning(learning[i])
            fs.start()
            analysis[i] = StripAnalysis(suppressor: fs, fixedGeneration: generation)
        }
    }

    /// Synchronous; must run before the strip kernels can change.
    private func stopAnalysis() {
        analysis.values.forEach { $0.suppressor.stop() }
        analysis.removeAll()
    }

    private func receive(_ snap: FeedbackSnapshot, channel i: Int) {
        guard let a = analysis[i] else { return }
        channelFeedback[i] = snap
        if snap.notches != channelNotches[i] { channelNotches[i] = snap.notches }
        // Learned fixed notches flow back into the scene (→ saved with the preset), but only when the
        // snapshot reflects the latest set we sent — otherwise a stale snapshot could undo a preset load.
        if snap.fixedGeneration == a.fixedGeneration, snap.fixed != mixer.channels[i].notches {
            mixer.channels[i].notches = snap.fixed
        }
    }

    /// Clears live notches; with `includeFixed`, the learned fixed notches too.
    public func resetNotches(channel i: Int, includeFixed: Bool) {
        guard mixer.channels.indices.contains(i) else { return }
        analysis[i]?.suppressor.reset(includeFixed: includeFixed)
        if includeFixed { mixer.channels[i].notches = [] }
        record("CH \(i + 1): " + (includeFixed ? "reset all notches" : "reset live notches"))
    }

    /// Broad EQ cut over a notch cluster, using the channel EQ's mid band. Clicking again on the same
    /// region deepens it by 3 dB (down to −12 dB).
    public func applyEQCut(for cluster: NotchBank.Cluster, channel i: Int) {
        guard mixer.channels.indices.contains(i) else { return }
        var eq = mixer.channels[i].eq
        let center = PEQ.snapFrequency(min(8000, max(250, cluster.centerHz)))
        // LOW-MID below 1.5 kHz, HIGH-MID above (like the two mid bands of a Yamaha PEQ).
        let key: WritableKeyPath<PEQ, PEQ.Band> = center < 1500 ? \.lowMid : \.highMid
        var b = eq[keyPath: key]
        let sameRegion = eq.enabled && b.gainDb < 0 && abs(log2(b.frequency / center)) < 0.3
        eq.enabled = true
        b.type = .peak
        b.frequency = center
        b.q = (PEQ.q(fromOctaves: min(3, cluster.octaves)) * 100).rounded() / 100
        b.gainDb = sameRegion ? max(-12, b.gainDb - 3) : -3
        eq[keyPath: key] = b
        mixer.channels[i].eq = eq.clamped()
        record(String(format: "CH %d: broad EQ cut %.0f Hz, Q %.2f, %.0f dB (cluster of %d notches %.0f–%.0f Hz)",
                      i + 1, center, b.q, b.gainDb, cluster.count, cluster.lowHz, cluster.highHz))
    }

    public func removeNotch(slot: Int, channel i: Int) {
        guard mixer.channels.indices.contains(i) else { return }
        if let n = channelFeedback[i].notches.first(where: { $0.slot == slot }), n.isFixed {
            mixer.channels[i].notches.removeAll { $0.frequency == n.frequency }
        } else {
            analysis[i]?.suppressor.remove(slot: slot)
        }
    }

    // MARK: - Auto key (one key tracker on the app-source channels)

    /// Flags every app-source strip as a key-tap source while some channel uses auto key (otherwise
    /// none, so the render path is unchanged without auto key). Only changed flags are stored.
    private func pushKeySources() {
        let wanted = !AutoKey.channels(in: mixer).isEmpty
        for i in channelRouting.indices where i < keySourceFlags.count {
            let on = wanted && channelRouting[i].source.appSource != nil
            if on != keySourceFlags[i] {
                keySourceFlags[i] = on
                mb_strip_set_key_source(strip(i), on)
            }
        }
    }

    /// Status when no tracker runs.
    private func idleKeySnapshot(autoKey: [Int], hasSource: Bool) -> KeySnapshot {
        guard !autoKey.isEmpty else { return .off }
        return hasSource ? .off : .noSource
    }

    /// Starts/stops the key tracker so exactly one runs while the engine runs, some allowed autotune
    /// channel has auto key on and some channel listens to an app. Called after every scene/source
    /// change and at start; writing a detected key (same auto-key set) changes nothing here.
    private func updateKeyTracking() {
        pushKeySources()
        let auto = AutoKey.channels(in: mixer)
        let hasSource = channelRouting.contains { $0.source.appSource != nil }
        let running = (runState == .running || runState == .starting) && hardware != nil
        let wanted = running && !auto.isEmpty && hasSource
        let joined = auto.filter { !autoKeyChannels.contains($0) }
        autoKeyChannels = auto

        if !wanted {
            if keyTracker != nil {
                stopKeyTracking()
                record("Auto key: stopped")
            } else {
                let idle = idleKeySnapshot(autoKey: auto, hasSource: hasSource)
                if keySnapshot != idle { keySnapshot = idle }
            }
            return
        }
        if keyTracker == nil {
            keyTrackerGeneration += 1
            let generation = keyTrackerGeneration
            let tracker = KeyTracker(mixer: mixerKernel) { [weak self] update in
                DispatchQueue.main.async { self?.receiveKey(update, generation: generation) }
            }
            keyTracker = tracker
            keySnapshot = .listening
            tracker.start()
            let sources = channelRouting.indices.filter { channelRouting[$0].source.appSource != nil }.map { "CH \($0 + 1)" }
            record("Auto key: listening to \(sources.joined(separator: ", ")) for \(auto.map { "CH \($0 + 1)" }.joined(separator: ", "))")
        } else if !joined.isEmpty, let lock = keySnapshot.lock {
            // A channel switched auto key on while a key is locked: give it that key. Deferred, because this
            // runs inside the `mixer` observer and the write must go through it (→ pushed to the strip).
            let confidence = keySnapshot.confidence
            Task { [weak self] in
                guard let self, self.keyTracker != nil, self.keySnapshot.lock == lock else { return }
                self.applyKeyLock(lock, confidence: confidence, channels: joined)
            }
        }
    }

    /// Synchronous; after it returns the tracker no longer reads the mixer.
    private func stopKeyTracking() {
        keyTracker?.stop()
        keyTracker = nil
        keyTrackerGeneration += 1   // drop updates still queued for the main thread
        let idle = idleKeySnapshot(autoKey: AutoKey.channels(in: mixer), hasSource: channelRouting.contains { $0.source.appSource != nil })
        if keySnapshot != idle { keySnapshot = idle }
    }

    private func receiveKey(_ update: KeyTracker.Update, generation: Int) {
        guard generation == keyTrackerGeneration, keyTracker != nil else { return }
        if update.snapshot != keySnapshot { keySnapshot = update.snapshot }
        guard update.lockChanged else { return }
        if let lock = update.snapshot.lock {
            applyKeyLock(lock, confidence: update.snapshot.confidence, channels: AutoKey.channels(in: mixer))
        } else {
            record("Auto key: listening again (new song or re-detect); channels keep their key until the next lock")
        }
    }

    /// Writes the locked key/scale into `channels` (auto-key channels only) through `mixer`, so the strip
    /// push and observation happen as for a UI edit. No-op when the values are already there.
    private func applyKeyLock(_ lock: KeyStabilizer.Lock, confidence: Float, channels: [Int]) {
        var m = mixer
        var targets: [String] = []
        for i in channels where m.channels.indices.contains(i) && m.channels[i].autotune.enabled && m.channels[i].autotune.autoKey {
            let t = AutoKey.applying(lock, to: m.channels[i].autotune)
            targets.append("CH \(i + 1)" + (t == m.channels[i].autotune ? " (already)" : ""))
            m.channels[i].autotune = t
        }
        record(String(format: "Auto key: locked %@ (confidence %.2f) → ", KeySnapshot.logName(key: lock.key, minor: lock.minor), confidence)
               + (targets.isEmpty ? "no channel" : targets.joined(separator: ", ")))
        if m != mixer { mixer = m }
    }

    /// The user asked to detect the key again (e.g. the song changed without a pause). Channels keep
    /// their key until the next lock.
    public func resetKeyDetection() {
        guard let tracker = keyTracker else { return }
        record("Auto key: re-detect requested")
        tracker.reset()
    }

    // MARK: - Meters

    private func pollMeters() {
        let now = Date()
        let m = mixerKernel
        for i in 0..<Self.channelCount {
            let s = strip(i)
            var sm = StripMeters()
            if channelActive[i] {
                sm.input = stripInHold[i].update(MeterReading(peak: mb_strip_in_peak(s), rms: mb_strip_in_rms(s)), clips: mb_strip_in_clips(s), now: now)
                sm.output = stripOutHold[i].update(MeterReading(peak: mb_strip_out_peak(s), rms: mb_strip_out_rms(s)), clips: mb_strip_out_clips(s), now: now)
                sm.compressorReductionDb = mb_strip_comp_reduction_db(s)
                sm.preampReductionDb = mb_strip_precomp_reduction_db(s)
                sm.gateOpen = mb_strip_gate_open(s)
            }
            live.channels[i] = sm
        }
        func bus(_ b: MBBus, _ h: Int) -> MeterReading {
            busHold[h].update(MeterReading(peak: mb_mixer_bus_peak(m, Int32(b.rawValue)), rms: mb_mixer_bus_rms(m, Int32(b.rawValue))),
                              clips: mb_mixer_bus_clips(m, Int32(b.rawValue)), now: now)
        }
        if hardware != nil {
            live.buses.main = bus(MBBusMain, 0)
            live.buses.mon = bus(MBBusMon, 1)
            live.buses.sub = bus(MBBusSub, 2)
            live.buses.reverb = bus(MBBusReverb, 3)
            live.buses.echo = bus(MBBusEcho, 5)
        }
        func ret(_ k: UnsafeMutablePointer<MBGainStage>, _ h: Int) -> MeterReading {
            busHold[h].update(MeterReading(peak: mb_gain_peak(k), rms: mb_gain_rms(k)), clips: mb_gain_clips(k), now: now)
        }
        if let k = reverbReturnUnit?.kernel { live.buses.reverbReturn = ret(k, 4) }
        if let k = echoReturnUnit?.kernel { live.buses.echoReturn = ret(k, 6) }
        if monitorActive {
            live.buses.monitor = monitorHold.update(MeterReading(peak: mb_monitor_peak(monitorKernel), rms: mb_monitor_rms(monitorKernel)),
                                                    clips: mb_monitor_clips(monitorKernel), now: now)
        }
        if let k = outputUnit?.kernel {
            live.output = outputHold.update(MeterReading(peak: mb_output_peak(k), rms: mb_output_rms(k)),
                                            clips: mb_output_clips(k), now: now)
        }
        if subActive {
            live.sub = subHold.update(MeterReading(peak: mb_sub_peak(subKernel), rms: mb_sub_rms(subKernel)),
                                      clips: mb_sub_clips(subKernel), now: now)
        }
        if let io = hardware?.io {
            live.cpuLoad = mb_io_cpu_load(io)
            live.cpuPeak = mb_io_cpu_peak(io)
        }
        // Observed readouts at ~10 Hz (every 3rd poll): each change costs a SwiftUI update + layout.
        pollCount &+= 1
        guard !fastMeters || pollCount % 3 == 0 else { return }
        if live.output != outputMeter { outputMeter = live.output }
        if live.sub != subMeter { subMeter = live.sub }
        if live.buses.monitor != monitorMeter { monitorMeter = live.buses.monitor }
        if hardware != nil {
            var d = stripDynamics
            for i in 0..<Self.channelCount { d[i] = channelActive[i] ? StripPush.readout(strip(i)) : .idle }
            if d != stripDynamics { stripDynamics = d }
            // Autotune's delay follows the sung pitch; keep the latency readout current.
            updateLatency()
        }
        let s = currentStats()
        if s != stats { stats = s }
    }

    private func stripInputClips() -> UInt64 {
        (0..<Self.channelCount).filter { channelActive[$0] }.reduce(UInt64(0)) { $0 &+ mb_strip_in_clips(strip($1)) }
    }

    private func currentStats() -> EngineStats {
        var s = carried
        if hardware != nil { s.inputClips &+= stripInputClips() }
        if let k = outputUnit?.kernel { s.outputClips &+= mb_output_clips(k) }
        if let io = hardware?.io {
            s.renderCycles &+= mb_io_cycles(io)
            s.discontinuities &+= mb_io_discontinuities(io)
            s.overBudget &+= mb_io_over_budget(io)
            s.ioErrors &+= mb_io_input_errors(io) &+ mb_io_render_errors(io)
            s.cpuLoad = mb_io_cpu_load(io)
            s.cpuPeak = mb_io_cpu_peak(io)
        } else {
            s.cpuLoad = 0
            s.cpuPeak = 0
        }
        s.overloads = carried.overloads &+ overloads
        return s
    }

    // MARK: - Log

    public func record(_ message: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        log.append("\(stamp) \(message)")
        if log.count > 300 { log.removeFirst(log.count - 300) }
        logger.notice("\(message, privacy: .public)")
    }

    /// One line per channel: source, routing and the key processing parameters.
    public func channelSummary() -> [String] {
        mixer.channels.indices.map { i in
            let ch = mixer.channels[i], r = channelRouting[i]
            var parts = ["CH \(i + 1) [\(ch.name)] \(r.source.label)"]
            parts.append(channelActive[i] ? "on" : (channelStatus[i].map { "off (\($0))" } ?? "off"))
            parts.append(String(format: "fader %.1f dB%@%@, trim %.1f dB%@, bal %.2f", r.faderDb, r.muted ? " MUTE" : "",
                                r.solo ? " SOLO" : "", ch.inputGainDb, ch.invert ? " Ø" : "", ch.balance))
            if ch.highPass.enabled { parts.append(String(format: "HPF %.0f Hz", ch.highPass.frequency)) }
            if ch.gate.enabled { parts.append(String(format: "gate %.0f dB", ch.gate.thresholdDb)) }
            if ch.preampComp.enabled { parts.append(String(format: "precomp %.0f%%", ch.preampComp.amountPercent)) }
            if ch.feedback.enabled { parts.append("FS (\(ch.notches.count) fixed)") }
            if ch.autotune.enabled { parts.append("tune \(TuneScale.noteNames[ch.autotune.key]) \(ch.autotune.scale.rawValue)" + (ch.autotune.autoKey ? " (auto key)" : "")) }
            if ch.eq.enabled && !ch.eq.isFlat { parts.append("EQ") }
            if ch.compressor.enabled { parts.append(String(format: "comp %.0f dB %.1f:1", ch.compressor.thresholdDb, ch.compressor.ratio)) }
            let s = ch.sends
            parts.append(String(format: "→ MAIN %@, MON %.0f%@, SUB %.0f%@, REV %.1f%@, ECHO %.1f%@", s.main ? "on" : "off",
                                s.monDb, s.monPre ? " pre" : "", s.subDb, s.subPre ? " pre" : "", s.revDb, s.revPre ? " pre" : "",
                                s.echoDb, s.echoPre ? " pre" : ""))
            return parts.joined(separator: ", ")
        }
    }

    /// Auto key state in one line (debug report, self-test).
    public func keySummary() -> String {
        let k = keySnapshot
        let estimate = k.key.map { KeySnapshot.logName(key: $0, minor: k.minor) } ?? "none"
        let lock = k.lockedKey.map { KeySnapshot.logName(key: $0, minor: k.lockedMinor) } ?? "none"
        let channels = AutoKey.channels(in: mixer).map { "CH \($0 + 1)" }
        return String(format: "Auto key: %@, estimate %@ (confidence %.2f), lock %@, channels %@",
                      k.status.rawValue, estimate, k.confidence, lock, channels.isEmpty ? "none" : channels.joined(separator: ", "))
    }

    /// Everything needed for a bug report, as plain text.
    public func debugReport() -> String {
        var lines = ["MuzicBox debug report — \(Date())"]
        lines.append("State: \(runState)")
        lines.append("Mic: \(micEnabled ? "ON" : "OFF")" + (micStatus.map { " — \($0)" } ?? ""))
        lines.append(micUsageLine())
        if let s = session {
            lines.append("Route: \(s.inputName) → \(s.outputName) (\(s.usesAggregate ? "aggregate" : "direct"), drift comp: \(s.driftCompensation.map { "\($0)" } ?? "n/a"))")
            lines.append(String(format: "Rate %.0f Hz, buffer %u, ch in/out %u/%u", s.sampleRate, s.bufferFrames, s.inputChannels, s.outputChannels))
            lines.append(String(format: "Latency est %.2f ms (2×buffer %u + in HW %u + out HW %u + DSP %u frames; strips without autotune are earlier than tuned ones)",
                                s.estimatedLatencyMs, 2 * s.bufferFrames, s.inputHardwareFrames, s.outputHardwareFrames,
                                s.dspLatencyFrames))
        }
        if let l = layout { lines.append("Layout: \(l.summary)") }
        let st = stats
        lines.append(String(format: "CPU %.1f%% (peak %.1f%%), cycles %llu, discontinuities %llu, HAL overloads %llu, over-budget %llu",
                            st.cpuLoad * 100, st.cpuPeak * 100, st.renderCycles, st.discontinuities, st.overloads, st.overBudget))
        lines.append("Clips in/out: \(st.inputClips)/\(st.outputClips), IO errors: \(st.ioErrors), config changes: \(st.configChanges), auto-restarts: \(st.restarts)")
        lines.append(String(format: "Params: muted %@, master %.1f dB, main out %@, monitor %.1f dB%@ (%@), sub %@ (%@)",
                            isMuted ? "yes" : "no", masterVolumeDb, mainOutMuted ? "MUTE" : "on", monitorLevelDb, monitorMuted ? " MUTE" : "",
                            monitorActive ? "active" : (monitorStatus ?? "none"), sub.source.rawValue, subActive ? "active" : (subStatus ?? "none")))
        let r = mixer.reverb, e = mixer.echo
        lines.append(String(format: "Reverb: %@ %@ (pre %.0f ms, size %.2f, decay %.2f s, damp %.2f, cut %.0f–%.0f Hz, width %.2f, ER %.2f, mod %.2f), return %.1f dB%@, faults %llu",
                            r.enabled ? "on" : "off", r.preset?.rawValue ?? "custom", r.preDelayMs, r.size, r.decaySeconds, r.damping,
                            r.lowCutHz, r.highCutHz, r.width, r.earlyLevel, r.modDepth, r.returnDb, r.returnsSilence ? " (silent)" : "",
                            reverbUnit?.kernel.pointee.reverb.map { mb_reverb_faults($0) } ?? 0))
        lines.append(String(format: "Echo: %@ %.0f ms fb %.0f%% lp %.0f Hz, into reverb %@ %.1f dB, return %.1f dB%@",
                            e.enabled ? "on" : "off", e.timeMs, e.feedbackPercent, e.lowPassCutoff, e.toReverb ? "on" : "off",
                            e.toReverbDb, e.returnDb, e.returnsSilence ? " (silent)" : ""))
        lines.append(contentsOf: channelSummary())
        lines.append(keySummary())
        let rec = recording
        lines.append(String(format: "Recording: %@, %@ %@ → %@, take %.1f s, %lld bytes, dropped %llu frames, %ld takes this session",
                            String(describing: rec.state), rec.settings.format.rawValue, rec.settings.sources.map(\.key).joined(separator: ","),
                            rec.settings.destination.path, rec.elapsed, rec.bytesWritten, rec.droppedFrames, rec.lastTakes.count))
        // Full JSON only for channels that have a source (8 × a full strip would drown the report).
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for i in mixer.channels.indices where !channelRouting[i].source.isOff {
            if let json = try? encoder.encode(mixer.channels[i]), let text = String(data: json, encoding: .utf8) {
                lines.append("CH \(i + 1) JSON: \(text)")
            }
        }
        if let since = runningSince { lines.append(String(format: "Running for %.0f s", Date().timeIntervalSince(since))) }
        lines.append("")
        lines.append("— Devices —")
        lines.append(DeviceManager.describe(devices.devices))
        lines.append("")
        lines.append("— Log —")
        lines.append(contentsOf: log.suffix(80))
        return lines.joined(separator: "\n")
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func describe(_ f: AVAudioFormat) -> String {
        "\(f.channelCount) ch @ \(Int(f.sampleRate)) Hz"
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

/// Peak hold + clip latch for one meter (UI side, main thread).
struct PeakHold {
    private var holdDb = MeterReading.floorDb
    private var holdSince = Date.distantPast
    private var lastClips: UInt64 = 0
    private var clipAt = Date.distantPast

    mutating func update(_ r: MeterReading, clips: UInt64, now: Date) -> MeterReading {
        if r.peakDb >= holdDb {
            holdDb = r.peakDb
            holdSince = now
        } else if now.timeIntervalSince(holdSince) > 1.5 {
            holdDb = max(r.peakDb, holdDb - 1.0)   // falls ~30 dB/s at 30 Hz polling
        }
        if clips != lastClips { lastClips = clips; clipAt = now }
        var out = r
        out.holdDb = holdDb
        out.clipped = now.timeIntervalSince(clipAt) < 2 || r.peakDb > -0.1
        return out
    }
}
