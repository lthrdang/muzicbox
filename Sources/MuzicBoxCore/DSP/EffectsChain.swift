import AVFoundation
import AudioToolbox
import CMuzicBoxDSP

/// Live readouts of one strip's dynamics blocks (for the UI).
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

/// The Apple AUs that remain in the engine graph now that every channel strip runs in the C mixer:
/// the FX bus (delay → reverb, both 100 % wet) and the main-bus limiter. Parameters are set from the
/// main thread through each AU's own parameter API (thread-safe).
@MainActor
final class BusEffects {
    let delay = AVAudioUnitDelay()
    let reverb = AVAudioUnitReverb()
    let limiter = AVAudioUnitEffect(audioComponentDescription: BusEffects.appleEffect(kAudioUnitSubType_PeakLimiter))
    private var appliedFX: FXBusSettings?
    private var appliedLimiter: ChainSettings.Limiter?

    init() {
        AudioUnitSetParameter(limiter.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, 0, 0)
        // On a send bus the effects return only their wet signal (the dry voice is already on MAIN).
        delay.wetDryMix = 100
        reverb.wetDryMix = 100
        limiter.bypass = false
    }

    /// Cheap enough on every slider tick; the reverb preset (which rebuilds the reverb's internals) is
    /// only reloaded when it changes.
    func apply(_ fx: FXBusSettings, limiter l: ChainSettings.Limiter) {
        if appliedFX != fx {
            let previous = appliedFX
            appliedFX = fx
            delay.bypass = !fx.delay.enabled
            delay.delayTime = TimeInterval(fx.delay.timeMs / 1000)
            delay.feedback = fx.delay.feedbackPercent
            delay.lowPassCutoff = fx.delay.lowPassCutoff
            if previous?.reverb.preset != fx.reverb.preset { reverb.loadFactoryPreset(Self.avPreset(fx.reverb.preset)) }
            reverb.wetDryMix = 100
            reverb.bypass = !fx.reverb.enabled
        }
        if appliedLimiter != l {
            appliedLimiter = l
            // Limiter: always on; attack is also its look-ahead latency.
            AudioUnitSetParameter(limiter.audioUnit, kLimiterParam_AttackTime, kAudioUnitScope_Global, 0, l.attackMs / 1000, 0)
            AudioUnitSetParameter(limiter.audioUnit, kLimiterParam_DecayTime, kAudioUnitScope_Global, 0, l.releaseMs / 1000, 0)
        }
    }

    /// Main-path latency (seconds): the limiter's look-ahead. The FX bus latency only delays the wet tail.
    var mainLatency: TimeInterval { limiter.auAudioUnit.shouldBypassEffect ? 0 : limiter.auAudioUnit.latency }

    var latencyBreakdown: String {
        [("Delay (FX)", delay), ("Reverb (FX)", reverb), ("Limiter", limiter)].map { name, node in
            String(format: "%@ %.2f ms%@", name, node.auAudioUnit.latency * 1000, node.auAudioUnit.shouldBypassEffect ? " (bypass)" : "")
        }.joined(separator: ", ")
    }

    static func appleEffect(_ subType: OSType) -> AudioComponentDescription {
        AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: subType,
                                  componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    }

    /// 4-band AVAudioUnitEQ for a PEQ (main bus).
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

// MARK: - Strip kernels (C mixer)

extension PEQ.BandType {
    /// LMPEQType value of the C mixer's PEQ.
    var lmType: Int32 {
        switch self {
        case .lowShelf: return Int32(LMPEQLowShelf.rawValue)
        case .peak: return Int32(LMPEQPeak.rawValue)
        case .highShelf: return Int32(LMPEQHighShelf.rawValue)
        case .highPass: return Int32(LMPEQHighPass.rawValue)
        case .lowPass: return Int32(LMPEQLowPass.rawValue)
        }
    }
}

/// Pushes one channel's processing to its C strip. Main thread; every call is an atomic store, so this
/// is cheap — but only the parts that changed are pushed (`old` = what the strip already has).
/// `fsAllowed` / `tuneAllowed`: the channel is among the first two using that option.
enum StripPush {
    static func push(_ s: UnsafeMutablePointer<LMStrip>, _ ch: ChannelSettings, old: ChannelSettings?,
                     fsAllowed: Bool, tuneAllowed: Bool, oldFSAllowed: Bool?, oldTuneAllowed: Bool?) {
        func changed<T: Equatable>(_ k: KeyPath<ChannelSettings, T>) -> Bool { old.map { $0[keyPath: k] != ch[keyPath: k] } ?? true }
        if changed(\.inputGainDb) { lm_strip_set_trim(s, ch.inputGainDb) }
        if changed(\.invert) { lm_strip_set_invert(s, ch.invert) }
        if changed(\.highPass) { lm_strip_set_hpf(s, ch.highPass.enabled, ch.highPass.frequency) }
        if changed(\.gate) { lm_strip_set_gate(s, ch.gate.enabled, ch.gate.thresholdDb, ch.gate.rangeDb, ch.gate.releaseMs) }
        if changed(\.preampComp) {
            let p = ch.preampComp
            lm_strip_set_precomp(s, p.enabled, p.amountPercent / 100, p.fast, p.outputDb)
        }
        let fsOn = ch.feedback.enabled && fsAllowed
        if old == nil || oldFSAllowed != fsAllowed || changed(\.feedback.enabled) { lm_strip_set_fs(s, fsOn) }
        let tuneOn = ch.autotune.enabled && tuneAllowed
        if old == nil || oldTuneAllowed != tuneAllowed || changed(\.autotune) {
            let t = ch.autotune
            lm_strip_set_tune(s, tuneOn, Int32(t.key), t.scale.mask, t.retuneMs, t.amountPercent / 100, t.mixPercent / 100, t.hardTune)
        }
        if changed(\.eq) {
            lm_strip_set_peq_enabled(s, ch.eq.enabled)
            for (i, b) in ch.eq.bands.enumerated() {
                lm_strip_set_peq_band(s, Int32(i), true, b.type.lmType, b.frequency, b.usesGain ? b.gainDb : 0, b.q)
            }
        }
        if changed(\.compressor) {
            let c = ch.compressor.normalizedForC()
            lm_strip_set_comp(s, c.enabled, c.thresholdDb, c.ratio, c.kneeDb, c.attackMs, c.releaseMs, c.makeupGainDb)
        }
        if changed(\.balance) { lm_strip_set_balance(s, ch.balance) }
        if changed(\.sends) {
            let x = ch.sends
            lm_strip_set_main(s, x.main)
            lm_strip_set_mon(s, x.monDb, x.monPre)
            lm_strip_set_sub(s, x.subDb, x.subPre)
            lm_strip_set_fx(s, x.fxDb, x.fxPre)
        }
    }

    static func push(_ s: UnsafeMutablePointer<LMStrip>, routing r: ChannelRouting) {
        lm_strip_set_fader(s, r.faderDb, r.muted)
        lm_strip_set_solo(s, r.solo)
    }

    static func readout(_ s: UnsafeMutablePointer<LMStrip>) -> DynamicsReadout {
        var r = DynamicsReadout()
        let clean = lm_strip_clean(s)!
        let tune = lm_strip_tune(s)!
        r.gateOpen = lm_strip_gate_open(s)
        let g = lm_clean_gate_gain(clean)
        r.gateGainDb = g > 0 ? 20 * log10f(g) : -90
        r.preampReductionDb = lm_strip_precomp_reduction_db(s)
        r.compressorReductionDb = lm_strip_comp_reduction_db(s)
        r.tuneHz = lm_tune_detected_hz(tune)
        r.tuneTargetMidi = lm_tune_target_midi(tune)
        r.tuneCents = lm_tune_correction_cents(tune)
        return r
    }
}
