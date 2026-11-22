import AVFoundation
import AudioToolbox
import CMuzicBoxDSP

/// In-process AUv3 effects wrapping the C kernels. The render blocks capture only a raw
/// pointer to the kernel struct, so nothing is retained/released or allocated on the audio thread.
enum StageUnits {
    static let manufacturer = fourCC("LvMc")

    static let inputDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: fourCC("lmin"),
        componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0
    )
    static let outputDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: fourCC("lmou"),
        componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0
    )

    static let cleanDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: fourCC("lmcl"),
        componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0
    )

    static let compDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: fourCC("lmcp"),
        componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0
    )

    static let feedbackDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: fourCC("lmfs"),
        componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0
    )

    static let tuneDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: fourCC("lmat"),
        componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0
    )

    static let appDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Generator, componentSubType: fourCC("lmap"),
        componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0
    )

    static let gainDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: fourCC("lmgn"),
        componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0
    )

    static let reverbDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: fourCC("lmrv"),
        componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0
    )

    /// The reverb / echo sources (mixer bus → engine) are `AppSourceUnit`s reading a bus view instead of a tap.
    static var busSourceDescription: AudioComponentDescription { appDescription }

    /// Registers the subclasses once per process.
    static let register: Void = {
        AUAudioUnit.registerSubclass(ReverbStageUnit.self, as: reverbDescription, name: "MuzicBox: Reverb", version: 1)
        AUAudioUnit.registerSubclass(GainStageUnit.self, as: gainDescription, name: "MuzicBox: Gain", version: 1)
        AUAudioUnit.registerSubclass(AppSourceUnit.self, as: appDescription, name: "MuzicBox: App Channel", version: 1)
        AUAudioUnit.registerSubclass(TuneStageUnit.self, as: tuneDescription, name: "MuzicBox: Autotune", version: 1)
        AUAudioUnit.registerSubclass(FeedbackStageUnit.self, as: feedbackDescription, name: "MuzicBox: Feedback Suppressor", version: 1)
        AUAudioUnit.registerSubclass(CompStageUnit.self, as: compDescription, name: "MuzicBox: Compressor", version: 1)
        AUAudioUnit.registerSubclass(CleanStageUnit.self, as: cleanDescription, name: "MuzicBox: High-pass + Gate", version: 1)
        AUAudioUnit.registerSubclass(InputStageUnit.self, as: inputDescription, name: "MuzicBox: Input Stage", version: 1)
        AUAudioUnit.registerSubclass(OutputStageUnit.self, as: outputDescription, name: "MuzicBox: Output Stage", version: 1)
    }()

    static func fourCC(_ s: String) -> FourCharCode {
        s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }
}

/// Shared bus plumbing for both stages.
public class StageUnitBase: AUAudioUnit {
    private var inBusArray: AUAudioUnitBusArray!
    private var outBusArray: AUAudioUnitBusArray!

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let inBus = try AUAudioUnitBus(format: format)
        let outBus = try AUAudioUnitBus(format: format)
        inBus.maximumChannelCount = AUAudioChannelCount(MB_MAX_CHANNELS)
        outBus.maximumChannelCount = AUAudioChannelCount(MB_MAX_CHANNELS)
        inBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inBus])
        outBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outBus])
        maximumFramesToRender = 4096
    }

    public override var inputBusses: AUAudioUnitBusArray { inBusArray }
    public override var outputBusses: AUAudioUnitBusArray { outBusArray }
    /// Any input channel count → any output channel count.
    public override var channelCapabilities: [NSNumber]? { [-1, -2] }

    var busShape: (inChannels: UInt32, outChannels: UInt32, sampleRate: Double) {
        (inputBusses[0].format.channelCount, outputBusses[0].format.channelCount, outputBusses[0].format.sampleRate)
    }

    static func allocationError() -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FailedInitialization))
    }
}

/// Mic channel select → input gain → input meter; also watches the input timeline for dropouts.
public final class InputStageUnit: StageUnitBase {
    let kernel: UnsafeMutablePointer<MBInputStage>

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        kernel = .allocate(capacity: 1)
        mb_input_init(kernel)
        try super.init(componentDescription: componentDescription, options: options)
    }

    deinit {
        mb_input_deallocate(kernel)
        kernel.deallocate()
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let shape = busShape
        guard mb_input_allocate(kernel, shape.inChannels, shape.outChannels, maximumFramesToRender, shape.sampleRate) else {
            throw Self.allocationError()
        }
    }

    public override func deallocateRenderResources() {
        mb_input_deallocate(kernel)
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pull = pullInputBlock else { return kAudioUnitErr_NoConnection }
            guard let input = mb_input_prepare(kernel, frameCount) else {
                return kAudioUnitErr_TooManyFramesToProcess
            }
            var flags = AudioUnitRenderActionFlags()
            let status = pull(&flags, timestamp, frameCount, 0, input)
            if status != noErr { return status }
            mb_input_process(kernel, input, outputData, frameCount, timestamp)
            return noErr
        }
    }
}

/// Master volume → mute ramp → safety clamp → output meter; measures chain CPU load.
public final class OutputStageUnit: StageUnitBase {
    let kernel: UnsafeMutablePointer<MBOutputStage>

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        kernel = .allocate(capacity: 1)
        mb_output_init(kernel)
        try super.init(componentDescription: componentDescription, options: options)
    }

    deinit {
        mb_output_deallocate(kernel)
        kernel.deallocate()
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let shape = busShape
        guard mb_output_allocate(kernel, shape.inChannels, shape.outChannels, maximumFramesToRender, shape.sampleRate) else {
            throw Self.allocationError()
        }
    }

    public override func deallocateRenderResources() {
        mb_output_deallocate(kernel)
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            let start = mb_now()
            guard let pull = pullInputBlock else { return kAudioUnitErr_NoConnection }
            guard let input = mb_output_prepare(kernel, frameCount) else {
                return kAudioUnitErr_TooManyFramesToProcess
            }
            var flags = AudioUnitRenderActionFlags()
            let status = pull(&flags, timestamp, frameCount, 0, input)
            if status != noErr { return status }
            mb_output_process(kernel, input, outputData, frameCount, start)
            return noErr
        }
    }
}

/// High-pass filter (24 dB/oct) → noise gate.
public final class CleanStageUnit: StageUnitBase {
    let kernel: UnsafeMutablePointer<MBCleanStage>

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        kernel = .allocate(capacity: 1)
        mb_clean_init(kernel)
        try super.init(componentDescription: componentDescription, options: options)
    }

    deinit {
        mb_clean_deallocate(kernel)
        kernel.deallocate()
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let shape = busShape
        guard mb_clean_allocate(kernel, shape.inChannels, shape.outChannels, maximumFramesToRender, shape.sampleRate) else {
            throw Self.allocationError()
        }
    }

    public override func deallocateRenderResources() {
        mb_clean_deallocate(kernel)
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pull = pullInputBlock else { return kAudioUnitErr_NoConnection }
            guard let input = mb_clean_prepare(kernel, frameCount) else { return kAudioUnitErr_TooManyFramesToProcess }
            var flags = AudioUnitRenderActionFlags()
            let status = pull(&flags, timestamp, frameCount, 0, input)
            if status != noErr { return status }
            mb_clean_process(kernel, input, outputData, frameCount)
            return noErr
        }
    }
}

/// Zero-latency feed-forward compressor (no look-ahead).
public final class CompStageUnit: StageUnitBase {
    let kernel: UnsafeMutablePointer<MBCompStage>

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        kernel = .allocate(capacity: 1)
        mb_comp_init(kernel)
        try super.init(componentDescription: componentDescription, options: options)
    }

    deinit {
        mb_comp_deallocate(kernel)
        kernel.deallocate()
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let shape = busShape
        guard mb_comp_allocate(kernel, shape.inChannels, shape.outChannels, maximumFramesToRender, shape.sampleRate) else {
            throw Self.allocationError()
        }
    }

    public override func deallocateRenderResources() {
        mb_comp_deallocate(kernel)
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pull = pullInputBlock else { return kAudioUnitErr_NoConnection }
            guard let input = mb_comp_prepare(kernel, frameCount) else { return kAudioUnitErr_TooManyFramesToProcess }
            var flags = AudioUnitRenderActionFlags()
            let status = pull(&flags, timestamp, frameCount, 0, input)
            if status != noErr { return status }
            mb_comp_process(kernel, input, outputData, frameCount)
            return noErr
        }
    }
}

/// 12 notch filters driven by the feedback detector; also feeds the detector's analysis ring.
public final class FeedbackStageUnit: StageUnitBase {
    let kernel: UnsafeMutablePointer<MBFSStage>

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        kernel = .allocate(capacity: 1)
        mb_fs_init(kernel)
        try super.init(componentDescription: componentDescription, options: options)
    }

    deinit {
        mb_fs_deallocate(kernel)
        kernel.deallocate()
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let shape = busShape
        guard mb_fs_allocate(kernel, shape.inChannels, shape.outChannels, maximumFramesToRender, shape.sampleRate) else {
            throw Self.allocationError()
        }
    }

    public override func deallocateRenderResources() {
        mb_fs_deallocate(kernel)
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pull = pullInputBlock else { return kAudioUnitErr_NoConnection }
            guard let input = mb_fs_prepare(kernel, frameCount) else { return kAudioUnitErr_TooManyFramesToProcess }
            var flags = AudioUnitRenderActionFlags()
            let status = pull(&flags, timestamp, frameCount, 0, input)
            if status != noErr { return status }
            mb_fs_process(kernel, input, outputData, frameCount)
            return noErr
        }
    }
}

/// Pitch correction (YIN + pitch-synchronous delay-line shifter).
public final class TuneStageUnit: StageUnitBase {
    let kernel: UnsafeMutablePointer<MBTuneStage>

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        kernel = .allocate(capacity: 1)
        mb_tune_init(kernel)
        try super.init(componentDescription: componentDescription, options: options)
    }

    deinit {
        mb_tune_deallocate(kernel)
        kernel.deallocate()
    }

    /// Average shifter delay while enabled (0 when off): counted in the latency estimate.
    public override var latency: TimeInterval { TimeInterval(mb_tune_latency(kernel)) }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let shape = busShape
        guard mb_tune_allocate(kernel, shape.inChannels, shape.outChannels, maximumFramesToRender, shape.sampleRate) else {
            throw Self.allocationError()
        }
    }

    public override func deallocateRenderResources() {
        mb_tune_deallocate(kernel)
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pull = pullInputBlock else { return kAudioUnitErr_NoConnection }
            guard let input = mb_tune_prepare(kernel, frameCount) else { return kAudioUnitErr_TooManyFramesToProcess }
            var flags = AudioUnitRenderActionFlags()
            let status = pull(&flags, timestamp, frameCount, 0, input)
            if status != noErr { return status }
            mb_tune_process(kernel, input, outputData, frameCount)
            return noErr
        }
    }
}

/// CH 2 source: other apps' audio (process tap) read straight from the hardware capture of the same
/// IO cycle → trim → fader/mute → meter. A generator (no engine input).
public final class AppSourceUnit: AUAudioUnit {
    let kernel: UnsafeMutablePointer<MBAppStage>
    private var outBusArray: AUAudioUnitBusArray!
    private var inBusArray: AUAudioUnitBusArray!

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        kernel = .allocate(capacity: 1)
        mb_app_init(kernel)
        try super.init(componentDescription: componentDescription, options: options)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let outBus = try AUAudioUnitBus(format: format)
        outBus.maximumChannelCount = 2
        outBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outBus])
        inBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [])
        maximumFramesToRender = 4096
    }

    deinit {
        mb_app_deallocate(kernel)
        kernel.deallocate()
    }

    public override var inputBusses: AUAudioUnitBusArray { inBusArray }
    public override var outputBusses: AUAudioUnitBusArray { outBusArray }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let f = outputBusses[0].format
        guard mb_app_allocate(kernel, f.channelCount, maximumFramesToRender, f.sampleRate) else {
            throw StageUnitBase.allocationError()
        }
    }

    public override func deallocateRenderResources() {
        mb_app_deallocate(kernel)
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        return { _, _, frameCount, _, outputData, _, _ in
            mb_app_process(kernel, outputData, frameCount)
            return noErr
        }
    }
}

/// FDN reverb, 100 % wet, on the REVERB bus.
public final class ReverbStageUnit: StageUnitBase {
    let kernel: UnsafeMutablePointer<MBReverbStage>

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        kernel = .allocate(capacity: 1)
        mb_reverb_stage_init(kernel)
        try super.init(componentDescription: componentDescription, options: options)
    }

    deinit {
        mb_reverb_stage_destroy(kernel)
        kernel.deallocate()
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let shape = busShape
        guard mb_reverb_stage_allocate(kernel, shape.inChannels, shape.outChannels, maximumFramesToRender, shape.sampleRate) else {
            throw Self.allocationError()
        }
    }

    public override func deallocateRenderResources() {
        mb_reverb_stage_deallocate(kernel)
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pull = pullInputBlock else { return kAudioUnitErr_NoConnection }
            guard let input = mb_reverb_stage_prepare(kernel, frameCount) else { return kAudioUnitErr_TooManyFramesToProcess }
            var flags = AudioUnitRenderActionFlags()
            let status = pull(&flags, timestamp, frameCount, 0, input)
            if status != noErr { return status }
            mb_reverb_stage_process(kernel, input, outputData, frameCount)
            return noErr
        }
    }
}

/// Smoothed level + mute + meter (no clamp). Used for the reverb / echo returns and the echo → reverb send.
public final class GainStageUnit: StageUnitBase {
    let kernel: UnsafeMutablePointer<MBGainStage>

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        kernel = .allocate(capacity: 1)
        mb_gain_init(kernel)
        try super.init(componentDescription: componentDescription, options: options)
    }

    deinit {
        mb_gain_deallocate(kernel)
        kernel.deallocate()
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let shape = busShape
        guard mb_gain_allocate(kernel, shape.inChannels, shape.outChannels, maximumFramesToRender, shape.sampleRate) else {
            throw Self.allocationError()
        }
    }

    public override func deallocateRenderResources() {
        mb_gain_deallocate(kernel)
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pull = pullInputBlock else { return kAudioUnitErr_NoConnection }
            guard let input = mb_gain_prepare(kernel, frameCount) else { return kAudioUnitErr_TooManyFramesToProcess }
            var flags = AudioUnitRenderActionFlags()
            let status = pull(&flags, timestamp, frameCount, 0, input)
            if status != noErr { return status }
            mb_gain_process(kernel, input, outputData, frameCount)
            return noErr
        }
    }
}
