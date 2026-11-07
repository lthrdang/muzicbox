import AVFoundation
import AudioToolbox
import CLiveMicDSP

/// Live readouts of the dynamics blocks (for the UI).
public struct DynamicsReadout: Equatable, Sendable {
    /// Autotune: detected pitch (0 = unvoiced), target note (−1 = none), applied correction.
    public var tuneHz: Float = 0
    public var tuneTargetMidi: Float = -1
    public var tuneCents: Float = 0
    public var gateOpen = true
    public var gateGainDb: Float = 0
    public var preampReductionDb: Float = 0
    public var compressorReductionDb: Float = 0
    public static let idle = DynamicsReadout()
}

/// The effect blocks between the input stage and the output stage, in signal order:
/// high-pass + gate (ours) → [feedback suppressor, Phase 3] → EQ → compressor → [AU plugin slot, Phase 4]
/// → delay → reverb → limiter.
/// Parameters are set from the main thread through each AU's own parameter API (thread-safe) or the
/// C kernel's atomics — never by touching the render thread directly.
@MainActor
final class EffectsChain {
    let clean: AVAudioUnit
    let cleanKernel: UnsafeMutablePointer<LMCleanStage>
    let feedbackUnit: AVAudioUnit
    let feedbackKernel: UnsafeMutablePointer<LMFSStage>
    private(set) var suppressor: FeedbackSuppressor?
    private var fixedGeneration = 0
    let tuneUnit: AVAudioUnit
    let tuneKernel: UnsafeMutablePointer<LMTuneStage>
    let eq = EffectsChain.makePEQ()
    let liveComp: AVAudioUnit
    let compKernel: UnsafeMutablePointer<LMCompStage>
    let compressor = AVAudioUnitEffect(audioComponentDescription: EffectsChain.appleEffect(kAudioUnitSubType_DynamicsProcessor))
    let delay = AVAudioUnitDelay()
    let reverb = AVAudioUnitReverb()
    let limiter = AVAudioUnitEffect(audioComponentDescription: EffectsChain.appleEffect(kAudioUnitSubType_PeakLimiter))
    private var applied: ChainSettings?

    /// Signal order.
    /// Both compressors sit in the chain; the one not selected is bypassed.
    var nodes: [AVAudioUnit] { [clean, feedbackUnit, tuneUnit, eq, liveComp, compressor, delay, reverb, limiter] }

    private init(clean: AVAudioUnit, kernel: UnsafeMutablePointer<LMCleanStage>,
                 feedback: AVAudioUnit, feedbackKernel: UnsafeMutablePointer<LMFSStage>,
                 tune: AVAudioUnit, tuneKernel: UnsafeMutablePointer<LMTuneStage>,
                 comp: AVAudioUnit, compKernel: UnsafeMutablePointer<LMCompStage>) {
        tuneUnit = tune
        self.tuneKernel = tuneKernel
        self.clean = clean
        cleanKernel = kernel
        feedbackUnit = feedback
        self.feedbackKernel = feedbackKernel
        liveComp = comp
        self.compKernel = compKernel
        // Disable the DynamicsProcessor's downward expander: the gate does that job.
        setParam(compressor, kDynamicsProcessorParam_ExpansionRatio, 1)
        setParam(compressor, kDynamicsProcessorParam_ExpansionThreshold, -100)
        setParam(limiter, kLimiterParam_PreGain, 0)
    }

    static func make() async throws -> EffectsChain {
        let cleanAV = try await AVAudioUnit.instantiate(with: StageUnits.cleanDescription, options: [])
        let fsAV = try await AVAudioUnit.instantiate(with: StageUnits.feedbackDescription, options: [])
        let tuneAV = try await AVAudioUnit.instantiate(with: StageUnits.tuneDescription, options: [])
        let compAV = try await AVAudioUnit.instantiate(with: StageUnits.compDescription, options: [])
        guard let unit = cleanAV.auAudioUnit as? CleanStageUnit, let comp = compAV.auAudioUnit as? CompStageUnit,
              let fs = fsAV.auAudioUnit as? FeedbackStageUnit, let tune = tuneAV.auAudioUnit as? TuneStageUnit else {
            throw AudioEngineManager.Failure("Không nạp được khối High-pass/Gate/Chống hú/Compressor.")
        }
        return EffectsChain(clean: cleanAV, kernel: unit.kernel, feedback: fsAV, feedbackKernel: fs.kernel,
                            tune: tuneAV, tuneKernel: tune.kernel, comp: compAV, compKernel: comp.kernel)
    }

    static func appleEffect(_ subType: OSType) -> AudioComponentDescription {
        AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: subType,
                                  componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    }

    /// Pushes settings to every block. Cheap enough to call on every slider tick; the reverb preset
    /// (which rebuilds the reverb's internals) is only reloaded when it actually changes.
    func apply(_ s: ChainSettings) {
        let previous = applied
        applied = s

        lm_clean_set_hpf(cleanKernel, s.highPass.enabled, s.highPass.frequency)
        lm_clean_set_gate(cleanKernel, s.gate.enabled, s.gate.thresholdDb, s.gate.rangeDb, s.gate.releaseMs)
        let p = s.preampComp
        lm_clean_set_precomp(cleanKernel, p.enabled, p.amountPercent / 100, p.fast, p.outputDb)

        lm_fs_set_enabled(feedbackKernel, s.feedback.enabled)
        if let suppressor {
            suppressor.setParams(s.feedback)
            if previous?.notches != s.notches {
                fixedGeneration += 1
                suppressor.setFixed(s.notches, generation: fixedGeneration)
            }
        }

        let t = s.autotune
        lm_tune_set(tuneKernel, t.enabled, Int32(t.key), t.scale.mask, t.retuneMs, t.amountPercent / 100, t.mixPercent / 100,
                    t.hardTune)

        Self.configure(eq, s.eq)

        let c = s.compressor
        lm_comp_set(compKernel, c.enabled && c.type == .liveMic, c.thresholdDb, c.ratio, c.kneeDb,
                    c.attackMs, c.releaseMs, c.makeupGainDb)
        compressor.bypass = !(c.enabled && c.type == .apple)
        setParam(compressor, kDynamicsProcessorParam_Threshold, s.compressor.thresholdDb)
        setParam(compressor, kDynamicsProcessorParam_HeadRoom, s.compressor.headroomDb)
        setParam(compressor, kDynamicsProcessorParam_AttackTime, s.compressor.attackMs / 1000)
        setParam(compressor, kDynamicsProcessorParam_ReleaseTime, s.compressor.releaseMs / 1000)
        setParam(compressor, kDynamicsProcessorParam_OverallGain, s.compressor.makeupGainDb)

        delay.bypass = !s.delay.enabled
        delay.delayTime = TimeInterval(s.delay.timeMs / 1000)
        delay.feedback = s.delay.feedbackPercent
        delay.lowPassCutoff = s.delay.lowPassCutoff
        delay.wetDryMix = s.delay.mixPercent

        if previous?.reverb.preset != s.reverb.preset {
            reverb.loadFactoryPreset(Self.avPreset(s.reverb.preset))
        }
        reverb.bypass = !s.reverb.enabled
        reverb.wetDryMix = s.reverb.mixPercent

        // Limiter: always on.
        limiter.bypass = false
        setParam(limiter, kLimiterParam_AttackTime, s.limiter.attackMs / 1000)
        setParam(limiter, kLimiterParam_DecayTime, s.limiter.releaseMs / 1000)
    }

    /// A 3-band AVAudioUnitEQ like the channel EQ (low shelf, parametric mid, high shelf).
    static func makeEQ() -> AVAudioUnitEQ {
        let e = AVAudioUnitEQ(numberOfBands: 3)
        e.bands[0].filterType = .lowShelf
        e.bands[1].filterType = .parametric
        e.bands[2].filterType = .highShelf
        for band in e.bands { band.bypass = false }
        e.globalGain = 0
        return e
    }

    /// 4-band AVAudioUnitEQ for a PEQ (mic channel, main bus).
    static func makePEQ() -> AVAudioUnitEQ {
        let e = AVAudioUnitEQ(numberOfBands: 4)
        e.globalGain = 0
        configure(e, PEQ())
        return e
    }

    static func configure(_ eq: AVAudioUnitEQ, _ s: PEQ) {
        eq.bypass = !s.enabled
        for (i, b) in s.bands.enumerated() {
            let band = eq.bands[i]
            switch b.type {
            case .lowShelf: band.filterType = .lowShelf
            case .highShelf: band.filterType = .highShelf
            case .peak: band.filterType = .parametric
            case .highPass: band.filterType = .highPass
            case .lowPass: band.filterType = .lowPass
            }
            band.frequency = b.frequency
            band.gain = b.usesGain ? b.gainDb : 0
            band.bandwidth = PEQ.octaves(fromQ: b.q)
            // A flat peak/shelf is a no-op; bypass it so it costs nothing.
            band.bypass = b.usesGain && b.gainDb == 0
        }
    }

    static func configure(_ eq: AVAudioUnitEQ, _ s: ChainSettings.EQ) {
        eq.bypass = !s.enabled
        eq.bands[0].frequency = s.lowFrequency
        eq.bands[0].gain = s.lowGainDb
        eq.bands[1].frequency = s.midFrequency
        eq.bands[1].gain = s.midGainDb
        eq.bands[1].bandwidth = s.midBandwidth
        eq.bands[2].frequency = s.highFrequency
        eq.bands[2].gain = s.highGainDb
    }

    /// Mic-channel blocks before the mix bus (everything except the limiter).
    var channelNodes: [AVAudioUnit] { Array(nodes.dropLast()) }

    func setFader(_ db: Float, muted: Bool) { lm_comp_set_fader(compKernel, db, muted) }

    /// Starts the detector thread (after the engine has allocated the stage at `sampleRate`).
    func startAnalysis(sampleRate: Double, settings: ChainSettings, learning: Bool,
                       onSnapshot: @escaping @Sendable (FeedbackSnapshot) -> Void) {
        stopAnalysis()
        fixedGeneration += 1
        let fs = FeedbackSuppressor(kernel: feedbackKernel, sampleRate: sampleRate, params: settings.feedback,
                                    fixed: settings.notches, fixedGeneration: fixedGeneration, onSnapshot: onSnapshot)
        fs.setLearning(learning)
        fs.start()
        suppressor = fs
    }

    /// Synchronous; must run before the chain's audio units are released.
    func stopAnalysis() {
        suppressor?.stop()
        suppressor = nil
    }

    /// Generation of the last fixed-notch set handed to the detector.
    var currentFixedGeneration: Int { fixedGeneration }

    func readout() -> DynamicsReadout {
        var r = DynamicsReadout()
        r.gateOpen = lm_clean_gate_open(cleanKernel)
        r.tuneHz = lm_tune_detected_hz(tuneKernel)
        r.tuneTargetMidi = lm_tune_target_midi(tuneKernel)
        r.tuneCents = lm_tune_correction_cents(tuneKernel)
        let g = lm_clean_gate_gain(cleanKernel)
        r.gateGainDb = g > 0 ? 20 * log10f(g) : -90
        r.preampReductionDb = lm_clean_precomp_reduction_db(cleanKernel)
        r.compressorReductionDb = lm_comp_reduction_db(compKernel)
        if !compressor.bypass {
            var amount: AudioUnitParameterValue = 0
            AudioUnitGetParameter(compressor.audioUnit, kDynamicsProcessorParam_CompressionAmount,
                                  kAudioUnitScope_Global, 0, &amount)
            r.compressorReductionDb = -abs(amount)
        }
        return r
    }

    /// Processing latency reported by the active blocks (look-ahead), in seconds.
    /// A bypassed Apple effect passes audio straight through, so it adds nothing.
    var latency: TimeInterval {
        nodes.filter { !$0.auAudioUnit.shouldBypassEffect }.reduce(0) { $0 + $1.auAudioUnit.latency }
    }

    var latencyBreakdown: String {
        let names = ["HPF/Gate/Preamp comp", "Chống hú", "Autotune", "EQ", "Comp MuzicBox", "Comp Apple", "Delay", "Reverb", "Limiter"]
        return zip(names, nodes).map { name, node in
            String(format: "%@ %.2f ms%@", name, node.auAudioUnit.latency * 1000,
                   node.auAudioUnit.shouldBypassEffect ? " (bypass)" : "")
        }.joined(separator: ", ")
    }

    private func setParam(_ unit: AVAudioUnit, _ id: AudioUnitParameterID, _ value: Float) {
        AudioUnitSetParameter(unit.audioUnit, id, kAudioUnitScope_Global, 0, value, 0)
    }

    static func avPreset(_ p: ReverbPreset) -> AVAudioUnitReverbPreset {
        switch p {
        case .smallRoom: return .smallRoom
        case .mediumRoom: return .mediumRoom
        case .largeRoom: return .largeRoom
        case .largeRoom2: return .largeRoom2
        case .mediumHall: return .mediumHall
        case .mediumHall2: return .mediumHall2
        case .mediumHall3: return .mediumHall3
        case .largeHall: return .largeHall
        case .largeHall2: return .largeHall2
        case .plate: return .plate
        case .mediumChamber: return .mediumChamber
        case .largeChamber: return .largeChamber
        case .cathedral: return .cathedral
        }
    }
}
