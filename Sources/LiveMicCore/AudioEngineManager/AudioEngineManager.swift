import AVFoundation
import AudioToolbox
import CLiveMicDSP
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

/// The newest meter values, refreshed at the meter rate (30 Hz) but NOT observed: views that animate
/// meters read them on their own display timer, so meters never trigger SwiftUI updates.
public struct LiveMeters: Sendable {
    public var input = MeterReading.silent
    public var output = MeterReading.silent
    public var app = MeterReading.silent
    public var sub = MeterReading.silent
    public var compressorReductionDb: Float = 0
    public var preampReductionDb: Float = 0
    public var cpuLoad: Float = 0
    public var cpuPeak: Float = 0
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
    public var inputClips: UInt64 = 0
    public var outputClips: UInt64 = 0
    /// Mic read or engine render failures inside the IO callback.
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
    /// Latency added inside the effect chain (look-ahead etc.), in frames.
    public var dspLatencyFrames: UInt32 = 0

    /// Round trip: one input buffer + one output buffer + hardware/driver latency on both sides.
    public var estimatedLatencyFrames: UInt32 { 2 * bufferFrames + inputHardwareFrames + outputHardwareFrames + dspLatencyFrames }
    public var estimatedLatencyMs: Double { sampleRate > 0 ? Double(estimatedLatencyFrames) / sampleRate * 1000 : 0 }
    public func ms(_ frames: UInt32) -> Double { sampleRate > 0 ? Double(frames) / sampleRate * 1000 : 0 }
}

/// Owns the AVAudioEngine graph: mic → InputStage → OutputStage → main mixer → output.
/// Main-thread only; the audio thread only ever sees the C kernels.
@MainActor
@Observable
public final class AudioEngineManager {
    public enum RunState: Equatable {
        case stopped, starting, running
        case failed(String)
    }

    public static let bufferSizes: [UInt32] = [64, 128, 256, 512]
    public static let preferredSampleRate: Double = 48_000

    public private(set) var runState: RunState = .stopped
    public var isRunning: Bool { runState == .running }
    public var isBusy: Bool { runState == .starting }

    // MARK: Parameters (pushed to the kernels immediately)

    /// The app always launches muted.
    public var isMuted = true {
        didSet { if let k = outputUnit?.kernel { lm_output_set_muted(k, isMuted) } }
    }
    public var masterVolumeDb: Float = -30 {
        didSet { if let k = outputUnit?.kernel { lm_output_set_volume_db(k, masterVolumeDb) } }
    }
    /// Everything a preset stores (input gain + effect chain). Applied live.
    public var settings = ChainSettings() {
        didSet {
            if let k = inputUnit?.kernel { lm_input_set_gain_db(k, settings.inputGainDb) }
            effects?.apply(settings)
            pushApp()
            // Switching compressor type / limiter attack changes the chain's look-ahead.
            if let fx = effects, var info = session {
                let frames = UInt32((fx.latency * info.sampleRate).rounded())
                if frames != info.dspLatencyFrames { info.dspLatencyFrames = frames; session = info }
            }
        }
    }
    /// Channel fader (post-compressor, pre-delay/reverb). Not stored in presets, like the master.
    public var channelFaderDb: Float = 0 {
        didSet { effects?.setFader(channelFaderDb, muted: channelMuted) }
    }
    public var channelMuted = false {
        didSet { effects?.setFader(channelFaderDb, muted: channelMuted) }
    }
    public static let faderRange: ClosedRange<Float> = -90...10

    // MARK: Main bus

    /// MAIN bus EQ (4-band Yamaha-style PEQ) on the whole mix (mic + app), before the limiter.
    /// System tuning: not part of presets; the app stores it on its own (`onSystemChange`).
    public var mainEQ = PEQ() {
        didSet { if let e = mainEQNode { EffectsChain.configure(e, mainEQ) }; if mainEQ != oldValue { onSystemChange?() } }
    }
    /// Mutes only the main L/R out (the sub keeps playing). MUTE (`isMuted`) silences everything.
    public var mainOutMuted = false {
        didSet { lm_sub_set_main_muted(subKernel, mainOutMuted) }
    }
    @ObservationIgnored public var onSystemChange: (() -> Void)?
    private var mainEQNode: AVAudioUnitEQ?

    // MARK: Sub out

    /// Sub tuning (live). The device is `DeviceManager.selectedSubOutputUID`; changing it needs a restart.
    public var sub = SubOutSettings() {
        didSet { pushSub(); if sub != oldValue { onSubChange?(sub); onSystemChange?() } }
    }
    @ObservationIgnored public var onSubChange: ((SubOutSettings) -> Void)?
    public private(set) var subMeter = MeterReading.silent
    /// The sub device is part of the running I/O.
    public private(set) var subActive = false
    /// Why the sub isn't playing (device missing, same as main…), nil when fine or none selected.
    public private(set) var subStatus: String?
    private let subKernel: UnsafeMutablePointer<LMSubStage> = {
        let k = UnsafeMutablePointer<LMSubStage>.allocate(capacity: 1)
        lm_sub_init(k)
        return k
    }()
    private var subHold = PeakHold()

    // MARK: CH 2 — app audio (process tap)

    /// Which app(s) CH 2 listens to. Changing it while running restarts the engine (~1 s gap).
    public var appSource: AppInputSource = .off
    public var appFaderDb: Float = 0 { didSet { pushApp() } }
    public var appMuted = false { didSet { pushApp() } }
    public private(set) var appMeter = MeterReading.silent
    /// Why CH 2 isn't delivering audio (tap failed, permission…), nil when fine or off.
    public private(set) var appStatus: String?
    /// CH 2 is part of the running graph.
    public private(set) var appActive = false
    public var inputChannelMode: InputChannelMode = .left {
        didSet { if let k = inputUnit?.kernel { lm_input_set_channel_mode(k, inputChannelMode.rawValue) } }
    }
    /// Takes effect on (re)start; the UI calls `applyRouting()` after changing it.
    public var bufferSize: UInt32 = 128
    /// Self-test only: run even without mic permission (macOS then delivers silence as input).
    public var requiresMicPermission = true

    // MARK: Readouts

    /// Fresh values for animated meters (unobserved, 30 Hz). The observed readouts below change at
    /// ~10 Hz — enough for numbers and text, and cheap for SwiftUI.
    @ObservationIgnored public private(set) var live = LiveMeters()
    @ObservationIgnored private var pollCount = 0
    public private(set) var inputMeter = MeterReading.silent
    public private(set) var outputMeter = MeterReading.silent
    public private(set) var stats = EngineStats()
    public private(set) var dynamics = DynamicsReadout.idle
    /// Full analyzer snapshot (spectrum ~20×/s) — only the feedback page should read this.
    public private(set) var feedback = FeedbackSnapshot.empty
    /// Current notches, published only when they change (cheap for views that just list/count them).
    public private(set) var notches: [NotchInfo] = []

    /// "Ring out / Learn": notches placed while on become fixed (saved with the preset).
    public var isLearning = false {
        didSet {
            effects?.suppressor?.setLearning(isLearning)
            if isLearning != oldValue { record(isLearning ? "Ring out: BẮT ĐẦU học" : "Ring out: dừng học (\(settings.notches.count) notch cố định)") }
        }
    }
    public private(set) var session: SessionInfo?
    public private(set) var log: [String] = []
    public private(set) var runningSince: Date?

    // MARK: Internals

    private let devices: DeviceManager
    private var engine: AVAudioEngine?
    private var hardware: HardwareIO?
    private var effects: EffectsChain?
    private var deviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var aggregate: AggregateDevice?
    private var inputUnit: InputStageUnit?
    private var outputUnit: OutputStageUnit?
    private var appUnit: AppSourceUnit?
    private var appEQ: AVAudioUnitEQ?
    private var tap: ProcessTap?
    private var appHold = PeakHold()
    private var ioDevice = AudioDeviceID(kAudioObjectUnknown)
    private var activeInputUID: String?
    private var activeOutputUID: String?
    private var meterTimer: Timer?
    /// Meters at full rate (30 Hz) only while something shows them (mixer window, menu-bar panel, a web
    /// client); otherwise 2 Hz. Audio, feedback suppression and protection are unaffected.
    public var fastMeters = true {
        didSet {
            guard fastMeters != oldValue else { return }
            record(fastMeters ? "Meter: 30 Hz (đang có giao diện hiển thị)" : "Meter: 2 Hz (không có giao diện nào hiển thị)")
            startMeterTimer()
        }
    }
    private var overloadListener: AudioObjectPropertyListenerBlock?
    private var overloads: UInt64 = 0
    private var carried = EngineStats()  // counters from previous engine instances (auto-restarts)
    private var restartTask: Task<Void, Never>?
    private var recentRestarts: [Date] = []
    private var generation = 0
    private var inputHold = PeakHold()
    private var outputHold = PeakHold()
    private let logger = Logger(subsystem: "local.livemic.LiveMic", category: "engine")

    public init(devices: DeviceManager) {
        self.devices = devices
        devices.onDevicesChanged = { [weak self] in
            MainActor.assumeIsolated { self?.devicesChanged() }
        }
    }

    // MARK: - Transport

    public func toggleRunning() async {
        if runState == .running || runState == .starting { stop() } else { await start() }
    }

    public func toggleMute() { isMuted.toggle() }

    /// Emergency mute (Esc). The output stage fades to silence within 5 ms.
    public func panicMute() {
        if !isMuted { record("MUTE khẩn cấp") }
        isMuted = true
    }

    public func start() async {
        guard runState != .running, runState != .starting else { return }
        carried = EngineStats()
        recentRestarts.removeAll()
        await startEngine()
    }

    public func stop() {
        isLearning = false
        restartTask?.cancel()
        generation += 1
        teardown()
        runState = .stopped
        record("Đã dừng")
    }

    /// Call after the user changes device or buffer size: restarts only if currently running.
    public func applyRouting() async {
        guard runState == .running else { return }
        record("Đổi cấu hình → khởi động lại")
        teardown()
        await startEngine()
    }

    public func resetStats() {
        carried = EngineStats()
        // Live counters belong to the audio thread; subtract their current values instead of zeroing.
        if let k = inputUnit?.kernel { carried.inputClips = 0 &- lm_input_clips(k) }
        if let o = outputUnit?.kernel { carried.outputClips = 0 &- lm_output_clips(o) }
        if let io = hardware?.io {
            carried.renderCycles = 0 &- lm_io_cycles(io)
            carried.discontinuities = 0 &- lm_io_discontinuities(io)
            carried.overBudget = 0 &- lm_io_over_budget(io)
            carried.ioErrors = 0 &- (lm_io_input_errors(io) &+ lm_io_render_errors(io))
        }
        overloads = 0
        stats = EngineStats()
        record("Reset bộ đếm")
    }

    // MARK: - Start / teardown

    private func startEngine() async {
        runState = .starting
        generation += 1
        let myGeneration = generation

        do {
            guard let input = devices.selectedInput else { throw Failure("Chưa chọn input (mic).") }
            guard let output = devices.selectedOutput else { throw Failure("Chưa chọn output (loa).") }
            guard !requiresMicPermission || MicPermission.current == .granted else {
                throw Failure("Chưa có quyền micro (System Settings → Privacy & Security → Microphone).")
            }
            _ = StageUnits.register

            record("Start: \(input.name) → \(output.name), buffer \(bufferSize)")

            // 1. Unify the sample rate at 48 kHz when both devices support it.
            await unifySampleRate(input: input, output: output)

            // 2a. CH 2: a process tap for the chosen app(s). A failure only disables CH 2.
            appStatus = nil
            if appSource != .off {
                // Right after an aggregate is torn down (restart), the HAL can refuse a new tap for a
                // moment (returns noErr but no object) — retry briefly.
                for attempt in 0..<15 {
                    do {
                        tap = try ProcessTap.create(appSource)
                        record("CH 2: tap [\(tap!.id)] cho \(appSource.label)" + (attempt > 0 ? " (lần thử \(attempt + 1))" : ""))
                        appStatus = nil
                        break
                    } catch {
                        appStatus = error.localizedDescription
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
                if let s = appStatus { record("CH 2: \(s)") }
                guard myGeneration == generation else { tap?.destroy(); tap = nil; return }
            }

            // 2b. Sub out device (must be a different device than the main output).
            subStatus = nil
            var subDevice: AudioDevice?
            if let uid = devices.selectedSubOutputUID {
                if let d = devices.selectedSubOutput {
                    if d.uid == output.uid {
                        subStatus = "Sub phải là thiết bị khác ngõ ra chính."
                    } else if d.uid == input.uid {
                        subStatus = "Sub trùng thiết bị micro — chưa hỗ trợ."
                    } else {
                        subDevice = d
                        if d.supports(sampleRate: Self.preferredSampleRate), d.nominalSampleRate != Self.preferredSampleRate {
                            setNominalRate(d.id, Self.preferredSampleRate)
                        }
                    }
                } else {
                    subStatus = "Không thấy thiết bị sub (\(uid.split(separator: ":").dropFirst().first ?? "?")) — đã rút?"
                }
                if let s = subStatus { record("SUB: \(s)") }
            }

            // 2c. One clock domain: same device directly, otherwise a private aggregate
            //     (always one when CH 2 has a tap or a sub device is used: they join the aggregate).
            if input.id == output.id && tap == nil && subDevice == nil {
                ioDevice = input.id
                record("Input và output cùng thiết bị → dùng trực tiếp")
            } else {
                let agg = try AggregateDevice.create(inputUID: input.uid, outputUID: output.uid, tapUID: tap?.uid,
                                                     subUID: subDevice?.uid)
                aggregate = agg
                try await agg.waitUntilReady()
                ioDevice = agg.id
                setNominalRate(agg.id, Self.preferredSampleRate)
                record("Aggregate [\(agg.id)] sub-devices: \(agg.subDeviceUIDs.joined(separator: ", "))")
                record("Drift compensation cho mic: \(agg.inputDriftCompensationEnabled.map { $0 ? "BẬT" : "TẮT" } ?? "không đọc được")")
            }
            guard myGeneration == generation else { return }

            // 3. IO buffer size (set on the device; the AUHAL follows it).
            let bufStatus = CA.set(ioDevice, CA.address(kAudioDevicePropertyBufferFrameSize), bufferSize)
            if bufStatus != noErr { record("Không đặt được buffer \(bufferSize) (OSStatus \(bufStatus))") }

            // 4. Hardware I/O on our device. In an aggregate the output device is the first sub-device,
            //    so its input channels (if any) come first; the mic's channels follow.
            let micOffset = aggregate != nil && input.id != output.id ? UInt32(output.inputChannels) : 0
            let micChannels = UInt32(min(2, max(1, input.inputChannels)))
            // The tap's (stereo) channels come after every sub-device input.
            let totalIn = UInt32(CA.channelCount(ioDevice, scope: kAudioObjectPropertyScopeInput))
            var appOffset: UInt32 = 0, appChannels: UInt32 = 0
            if tap != nil {
                if totalIn >= micOffset + micChannels + 2 {
                    appOffset = totalIn - 2
                    appChannels = 2
                } else {
                    appStatus = "Tap app không xuất hiện trong thiết bị (\(totalIn) kênh vào)."
                    record("CH 2: \(appStatus!)")
                }
            }
            let hardware = try HardwareIO(device: ioDevice, micOffset: micOffset, micChannels: micChannels,
                                          appOffset: appOffset, appChannels: appChannels)
            // The sub stage always runs (it also does MAIN OUT mute); its outputs exist only with a sub device.
            lm_sub_reset(subKernel, hardware.sampleRate)
            lm_io_set_sub(hardware.io, subKernel, 0, 0)
            // Sub outputs follow the main device's outputs (and the mic device's, if it has any).
            if let subDevice {
                let subOffset = UInt32(output.outputChannels) + (input.id != output.id ? UInt32(input.outputChannels) : 0)
                let subCh = UInt32(min(2, subDevice.outputChannels))
                if hardware.deviceOutputChannels >= subOffset + subCh, subCh > 0 {
                    lm_io_set_sub(hardware.io, subKernel, subOffset, subCh)
                    subActive = true
                    record("SUB: \(subDevice.name) = kênh ra \(subOffset + 1)–\(subOffset + subCh)")
                } else {
                    subStatus = "Thiết bị sub chưa xuất hiện trong aggregate (\(hardware.deviceOutputChannels) kênh ra)."
                    record("SUB: \(subStatus!)")
                }
            }
            self.hardware = hardware
            let rate = hardware.sampleRate
            record("I/O: device \(ioDevice), \(hardware.deviceInputChannels) in / \(hardware.deviceOutputChannels) out @ \(Int(rate)) Hz, mic = kênh \(micOffset + 1)–\(micOffset + micChannels)"
                   + (appChannels > 0 ? ", app = kênh \(appOffset + 1)–\(appOffset + appChannels)" : ""))

            // 5. AVAudioEngine in manual-rendering realtime mode, driven by the AUHAL callback.
            let stereo = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
            let micFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: micChannels)!
            let engine = AVAudioEngine()
            self.engine = engine
            try engine.enableManualRenderingMode(.realtime, format: stereo, maximumFrameCount: HardwareIO.maxFrames)
            try hardware.bind(engine: engine, micFormat: micFormat)

            let inAV = try await AVAudioUnit.instantiate(with: StageUnits.inputDescription, options: [])
            let outAV = try await AVAudioUnit.instantiate(with: StageUnits.outputDescription, options: [])
            guard myGeneration == generation else { return }
            guard let inStage = inAV.auAudioUnit as? InputStageUnit,
                  let outStage = outAV.auAudioUnit as? OutputStageUnit else {
                throw Failure("Không nạp được DSP stage nội bộ.")
            }
            let fx = try await EffectsChain.make()
            var appAV: AVAudioUnit?
            if appChannels > 0 {
                appAV = try await AVAudioUnit.instantiate(with: StageUnits.appDescription, options: [])
            }
            guard myGeneration == generation else { return }
            inputUnit = inStage
            outputUnit = outStage
            effects = fx
            if let appAV, let unit = appAV.auAudioUnit as? AppSourceUnit {
                appUnit = unit
                appEQ = EffectsChain.makeEQ()
                lm_app_set_source(unit.kernel, hardware.appView)
            }
            pushParameters()

            // CH 1: mic → input stage → HPF/gate/pre comp → feedback → tune → EQ → comp (+ fader) → delay → reverb ┐
            // CH 2: app tap → trim/fader → EQ ──────────────────────────────────────────────────────────────── bus ┘
            // bus → limiter → output stage (master/mute) → speakers
            let bus = AVAudioMixerNode()
            let chain: [AVAudioNode] = [inAV] + fx.channelNodes
            (chain + [bus, fx.limiter, outAV]).forEach(engine.attach)
            engine.connect(engine.inputNode, to: inAV, format: micFormat)
            for (from, to) in zip(chain, chain.dropFirst()) {
                engine.connect(from, to: to, format: stereo)
            }
            engine.connect(chain.last!, to: bus, fromBus: 0, toBus: 0, format: stereo)
            if let appAV, let appEQ {
                engine.attach(appAV)
                engine.attach(appEQ)
                engine.connect(appAV, to: appEQ, format: stereo)
                engine.connect(appEQ, to: bus, fromBus: 0, toBus: 1, format: stereo)
                appActive = true
            }
            let mainEQ = EffectsChain.makePEQ()
            EffectsChain.configure(mainEQ, self.mainEQ)
            mainEQNode = mainEQ
            engine.attach(mainEQ)
            engine.connect(bus, to: mainEQ, format: stereo)
            engine.connect(mainEQ, to: fx.limiter, format: stereo)
            engine.connect(fx.limiter, to: outAV, format: stereo)
            engine.connect(outAV, to: engine.mainMixerNode, format: stereo)
            engine.mainMixerNode.outputVolume = 1

            engine.prepare()
            try engine.start()
            try hardware.start()
            fx.startAnalysis(sampleRate: rate, settings: settings, learning: isLearning) { [weak self] snap in
                DispatchQueue.main.async { self?.receive(snap) }
            }

            activeInputUID = input.uid
            activeOutputUID = output.uid
            installObservers()
            session = readSession(input: input, output: output, inChannels: micChannels,
                                  outChannels: hardware.deviceOutputChannels, dspLatency: fx.latency)
            record("Độ trễ DSP: \(fx.latencyBreakdown)")
            if let s = session {
                record(String(format: "Đang chạy: %.0f Hz, buffer %u, độ trễ ước tính %.2f ms",
                              s.sampleRate, s.bufferFrames, s.estimatedLatencyMs))
            }
            runningSince = Date()
            runState = .running
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            record("LỖI: \(message)")
            teardown()
            if myGeneration == generation { runState = .failed(message) }
        }
    }

    private func teardown() {
        meterTimer?.invalidate()
        meterTimer = nil
        removeOverloadListener()

        // Keep counters across auto-restarts (read before the kernels go away).
        carried = currentStats()
        overloads = 0
        removeDeviceListeners()
        effects?.stopAnalysis()  // detector thread off before its kernel can be freed
        hardware?.dispose()  // stop the hardware callback before tearing down the engine
        hardware = nil
        engine?.stop()
        engine = nil
        inputUnit = nil
        outputUnit = nil
        effects = nil
        appUnit = nil
        appEQ = nil
        mainEQNode = nil
        appActive = false
        appMeter = .silent
        subActive = false
        subMeter = .silent
        live = LiveMeters()
        dynamics = .idle
        feedback = .empty
        notches = []
        aggregate?.destroy()
        aggregate = nil
        tap?.destroy()   // after the aggregate that contains it
        tap = nil
        ioDevice = AudioDeviceID(kAudioObjectUnknown)
        activeInputUID = nil
        activeOutputUID = nil
        session = nil
        runningSince = nil
        inputMeter = .silent
        outputMeter = .silent
    }

    private func pushSub() {
        let s = sub
        lm_sub_set(subKernel, s.enabled, s.crossoverHz, s.mainHighPass, s.subsonicOn, s.subsonicHz, s.invert, s.delayMs,
                   s.levelDb, s.muted)
        lm_sub_set_eq(subKernel, 0, s.eq1.frequency, s.eq1.gainDb, s.eq1.q)
        lm_sub_set_eq(subKernel, 1, s.eq2.frequency, s.eq2.gainDb, s.eq2.q)
    }

    private func pushApp() {
        if let k = appUnit?.kernel { lm_app_set(k, settings.appChannel.trimDb, appFaderDb, appMuted) }
        if let e = appEQ { EffectsChain.configure(e, settings.appChannel.eq) }
    }

    /// Changes CH 2's source; restarts a running engine so the tap is rebuilt.
    public func setAppSource(_ source: AppInputSource) async {
        guard source != appSource else { return }
        appSource = source
        record("CH 2 nguồn: \(source.label)")
        if runState == .running || runState == .starting {
            restartTask?.cancel()
            teardown()
            await startEngine()
        } else {
            appStatus = nil
        }
    }

    private func pushParameters() {
        pushApp()
        pushSub()
        effects?.apply(settings)
        effects?.setFader(channelFaderDb, muted: channelMuted)
        if let k = inputUnit?.kernel {
            lm_input_set_gain_db(k, settings.inputGainDb)
            lm_input_set_channel_mode(k, inputChannelMode.rawValue)
        }
        if let k = outputUnit?.kernel {
            lm_output_set_volume_db(k, masterVolumeDb)
            lm_output_set_muted(k, isMuted)
        }
    }

    // MARK: - Hardware helpers

    private func unifySampleRate(input: AudioDevice, output: AudioDevice) async {
        let rate = Self.preferredSampleRate
        guard input.supports(sampleRate: rate), output.supports(sampleRate: rate) else {
            record("Không phải cả hai thiết bị hỗ trợ 48 kHz — để nguyên (\(input.nominalSampleRate) / \(output.nominalSampleRate))")
            return
        }
        for device in [input, output] where device.nominalSampleRate != rate {
            setNominalRate(device.id, rate)
        }
        // Rate changes are asynchronous in the HAL.
        for _ in 0..<50 {
            let a = CA.get(input.id, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self)
            let b = CA.get(output.id, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self)
            if a == rate, b == rate { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        record("Cảnh báo: sample rate chưa về 48 kHz sau 1 s")
    }

    private func setNominalRate(_ device: AudioDeviceID, _ rate: Double) {
        let status = CA.set(device, CA.address(kAudioDevicePropertyNominalSampleRate), Float64(rate))
        if status != noErr { record("Không đặt được sample rate cho device \(device) (OSStatus \(status))") }
    }

    private func readSession(input: AudioDevice, output: AudioDevice,
                             inChannels: UInt32, outChannels: UInt32, dspLatency: TimeInterval) -> SessionInfo {
        let rate = CA.get(ioDevice, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self) ?? 0
        let buffer = CA.get(ioDevice, CA.address(kAudioDevicePropertyBufferFrameSize), as: UInt32.self) ?? bufferSize
        // Fresh reads (the rate change may have altered latencies); take the larger of the
        // sub-device and aggregate figures so the estimate never under-reports.
        let freshIn = AudioDevice.load(input.id) ?? input
        let freshOut = AudioDevice.load(output.id) ?? output
        var inHW = freshIn.inputHardwareLatency
        var outHW = freshOut.outputHardwareLatency
        if aggregate != nil, let agg = AudioDevice.load(ioDevice) {
            record("HW latency (frames) — mic: \(inHW), loa: \(outHW), aggregate báo in/out: \(agg.inputHardwareLatency)/\(agg.outputHardwareLatency)")
            inHW = max(inHW, agg.inputHardwareLatency)
            outHW = max(outHW, agg.outputHardwareLatency)
        }
        return SessionInfo(
            inputName: input.name,
            outputName: output.name,
            usesAggregate: aggregate != nil,
            driftCompensation: aggregate?.inputDriftCompensationEnabled,
            sampleRate: rate,
            bufferFrames: buffer,
            inputHardwareFrames: inHW,
            outputHardwareFrames: outHW,
            inputChannels: inChannels,
            outputChannels: outChannels,
            dspLatencyFrames: UInt32((dspLatency * rate).rounded())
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
            (kAudioDevicePropertyStreamConfiguration, "cấu hình kênh"),
            (kAudioDevicePropertyDeviceIsAlive, "thiết bị không còn hoạt động"),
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
            record("Bỏ qua đổi cấu hình (\(what)) — đang dừng")
            return
        }
        carried.configChanges += 1
        record("Thiết bị đổi cấu hình: \(what) → khởi động lại")
        scheduleRestart()
    }

    /// A selected device that is in use disappeared: stop and stay muted rather than silently
    /// re-routing to another device (which could start feedback through different speakers).
    private func devicesChanged() {
        guard runState == .running || runState == .starting else { return }
        let present = Set(devices.devices.map(\.uid))
        var lost: [String] = []
        if let uid = activeInputUID, !present.contains(uid) { lost.append("mic") }
        if let uid = activeOutputUID, !present.contains(uid) { lost.append("loa") }
        guard !lost.isEmpty else { return }
        restartTask?.cancel()
        generation += 1
        isMuted = true
        teardown()
        let message = "Mất thiết bị (\(lost.joined(separator: " + "))) — đã dừng và MUTE."
        record(message)
        runState = .failed(message)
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
                self.teardown()
                self.runState = .failed("Thiết bị liên tục đổi cấu hình — đã dừng. Bấm START để thử lại.")
                self.record("Quá nhiều lần khởi động lại trong 10 s — dừng")
                return
            }
            self.carried.restarts += 1
            self.teardown()
            await self.startEngine()
        }
    }

    // MARK: - Feedback suppressor

    private func receive(_ snap: FeedbackSnapshot) {
        guard let fx = effects else { return }
        feedback = snap
        if snap.notches != notches { notches = snap.notches }
        // Learned fixed notches flow back into the settings (→ saved with the preset), but only when
        // the snapshot reflects the latest set we sent — otherwise a stale snapshot could undo a preset load.
        if snap.fixedGeneration == fx.currentFixedGeneration, snap.fixed != settings.notches {
            settings.notches = snap.fixed
        }
    }

    /// Clears live notches; with `includeFixed`, the learned fixed notches too.
    public func resetNotches(includeFixed: Bool) {
        effects?.suppressor?.reset(includeFixed: includeFixed)
        if includeFixed { settings.notches = [] }
        record(includeFixed ? "Reset tất cả notch" : "Reset notch động")
    }

    /// Broad EQ cut over a notch cluster, using the EQ's mid band. Clicking again on the same
    /// region deepens it by 3 dB (down to −12 dB).
    public func applyEQCut(for cluster: NotchBank.Cluster) {
        var eq = settings.eq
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
        settings.eq = eq.clamped()
        record(String(format: "EQ cắt rộng %.0f Hz, Q %.2f, %.0f dB (cụm %d notch %.0f–%.0f Hz)",
                      center, b.q, b.gainDb, cluster.count, cluster.lowHz, cluster.highHz))
    }

    public func removeNotch(slot: Int) {
        if let n = feedback.notches.first(where: { $0.slot == slot }), n.isFixed {
            settings.notches.removeAll { $0.frequency == n.frequency }
        } else {
            effects?.suppressor?.remove(slot: slot)
        }
    }

    // MARK: - Meters

    private func pollMeters() {
        let now = Date()
        if let k = inputUnit?.kernel {
            live.input = inputHold.update(MeterReading(peak: lm_input_peak(k), rms: lm_input_rms(k)),
                                          clips: lm_input_clips(k), now: now)
        }
        if let k = outputUnit?.kernel {
            live.output = outputHold.update(MeterReading(peak: lm_output_peak(k), rms: lm_output_rms(k)),
                                            clips: lm_output_clips(k), now: now)
        }
        if subActive {
            live.sub = subHold.update(MeterReading(peak: lm_sub_peak(subKernel), rms: lm_sub_rms(subKernel)),
                                      clips: lm_sub_clips(subKernel), now: now)
        }
        if let k = appUnit?.kernel {
            live.app = appHold.update(MeterReading(peak: lm_app_peak(k), rms: lm_app_rms(k)), clips: lm_app_clips(k), now: now)
        }
        let d = effects?.readout()
        if let d {
            live.compressorReductionDb = d.compressorReductionDb
            live.preampReductionDb = d.preampReductionDb
        }
        if let io = hardware?.io {
            live.cpuLoad = lm_io_cpu_load(io)
            live.cpuPeak = lm_io_cpu_peak(io)
        }
        // Observed readouts at ~10 Hz (every 3rd poll): each change costs a SwiftUI update + layout.
        pollCount &+= 1
        guard !fastMeters || pollCount % 3 == 0 else { return }
        if live.input != inputMeter { inputMeter = live.input }
        if live.output != outputMeter { outputMeter = live.output }
        if live.sub != subMeter { subMeter = live.sub }
        if live.app != appMeter { appMeter = live.app }
        if let fx = effects, let d {
            if d != dynamics { dynamics = d }
            // Autotune's delay follows the sung pitch; keep the latency readout current.
            if var info = session {
                let frames = UInt32((fx.latency * info.sampleRate).rounded())
                if frames != info.dspLatencyFrames { info.dspLatencyFrames = frames; session = info }
            }
        }
        let s = currentStats()
        if s != stats { stats = s }
    }

    private func currentStats() -> EngineStats {
        var s = carried
        if let k = inputUnit?.kernel { s.inputClips &+= lm_input_clips(k) }
        if let k = outputUnit?.kernel { s.outputClips &+= lm_output_clips(k) }
        if let io = hardware?.io {
            s.renderCycles &+= lm_io_cycles(io)
            s.discontinuities &+= lm_io_discontinuities(io)
            s.overBudget &+= lm_io_over_budget(io)
            s.ioErrors &+= lm_io_input_errors(io) &+ lm_io_render_errors(io)
            s.cpuLoad = lm_io_cpu_load(io)
            s.cpuPeak = lm_io_cpu_peak(io)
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

    /// Everything needed for a bug report, as plain text.
    public func debugReport() -> String {
        var lines = ["MuzicBox debug report — \(Date())"]
        lines.append("State: \(runState)")
        if let s = session {
            lines.append("Route: \(s.inputName) → \(s.outputName) (\(s.usesAggregate ? "aggregate" : "direct"), drift comp: \(s.driftCompensation.map { "\($0)" } ?? "n/a"))")
            lines.append(String(format: "Rate %.0f Hz, buffer %u, ch in/out %u/%u", s.sampleRate, s.bufferFrames, s.inputChannels, s.outputChannels))
            lines.append(String(format: "Latency est %.2f ms (2×buffer %u + in HW %u + out HW %u + DSP %u frames)",
                                s.estimatedLatencyMs, 2 * s.bufferFrames, s.inputHardwareFrames, s.outputHardwareFrames,
                                s.dspLatencyFrames))
        }
        let st = stats
        lines.append(String(format: "CPU %.1f%% (peak %.1f%%), cycles %llu, discontinuities %llu, HAL overloads %llu, over-budget %llu",
                            st.cpuLoad * 100, st.cpuPeak * 100, st.renderCycles, st.discontinuities, st.overloads, st.overBudget))
        lines.append("Clips in/out: \(st.inputClips)/\(st.outputClips), IO errors: \(st.ioErrors), config changes: \(st.configChanges), auto-restarts: \(st.restarts)")
        lines.append(String(format: "Params: muted %@, master %.1f dB, input gain %.1f dB, channel %@",
                            isMuted ? "yes" : "no", masterVolumeDb, settings.inputGainDb, inputChannelMode.label))
        if let json = try? JSONEncoder().encode(settings), let text = String(data: json, encoding: .utf8) {
            lines.append("Chain: \(text)")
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
