import AVFoundation
import AudioToolbox
import CLiveMicDSP
import CoreAudio

/// One AUHAL with input and output enabled on a single device (our aggregate, or a device that does both).
/// Its render callback (`lm_io_render`, C/ObjC) reads the mic, runs the AVAudioEngine graph in
/// manual-rendering realtime mode and writes the speakers — one IO cycle, one clock.
///
/// Why not AVAudioEngine's own input/output nodes: on macOS, creating `engine.inputNode` makes the
/// engine build its own aggregate from the *system default* input/output devices, and switching the
/// device afterwards leaves the input node with a stale 0-channel format. Driving the AUHAL ourselves
/// gives full control over the device, clock and drift compensation.
final class HardwareIO {
    let io: UnsafeMutablePointer<LMIO>
    let device: AudioDeviceID
    let deviceInputChannels: UInt32
    let deviceOutputChannels: UInt32
    let sampleRate: Double
    private var unit: AudioUnit?
    private var running = false

    static let maxFrames: UInt32 = 4096

    init(device: AudioDeviceID, micOffset: UInt32, micChannels: UInt32, appOffset: UInt32 = 0, appChannels: UInt32 = 0) throws {
        self.device = device
        io = .allocate(capacity: 1)
        lm_io_init(io)

        deviceInputChannels = UInt32(CA.channelCount(device, scope: kAudioObjectPropertyScopeInput))
        deviceOutputChannels = UInt32(CA.channelCount(device, scope: kAudioObjectPropertyScopeOutput))
        sampleRate = CA.get(device, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self) ?? 48_000

        // Every stored property is initialized at this point, so if anything below throws, Swift
        // still runs `deinit` — which disposes the unit and frees `io`. No manual cleanup here.
        guard deviceInputChannels > 0, deviceOutputChannels > 0 else {
            throw AudioEngineManager.Failure("Thiết bị I/O thiếu kênh (in \(deviceInputChannels), out \(deviceOutputChannels)).")
        }
        guard lm_io_allocate(io, deviceInputChannels, micOffset, micChannels, appOffset, appChannels, Self.maxFrames, sampleRate) else {
            throw AudioEngineManager.Failure("Không cấp phát được buffer I/O (in \(deviceInputChannels), mic offset \(micOffset)).")
        }
        try makeUnit()
    }

    deinit {
        dispose()
        io.deallocate()
    }

    private func makeUnit() throws {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else { throw AudioEngineManager.Failure("Không tìm thấy AUHAL.") }
        var instance: AudioUnit?
        try check(AudioComponentInstanceNew(component, &instance), "AudioComponentInstanceNew")
        guard let unit = instance else { throw AudioEngineManager.Failure("AUHAL nil.") }
        self.unit = unit
        io.pointee.unit = unit

        var one: UInt32 = 1
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &one, 4), "EnableIO input")
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &one, 4), "EnableIO output")

        var dev = device
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &dev, UInt32(MemoryLayout<AudioDeviceID>.size)), "CurrentDevice")

        var maxFrames = Self.maxFrames
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                       &maxFrames, 4), "MaximumFramesPerSlice")

        // Client-side formats: non-interleaved Float32 with all of the device's channels.
        var inFormat = Self.floatFormat(sampleRate: sampleRate, channels: deviceInputChannels)
        var outFormat = Self.floatFormat(sampleRate: sampleRate, channels: deviceOutputChannels)
        let asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var hwIn = AudioStreamBasicDescription()
        var hwSize = asbdSize
        AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hwIn, &hwSize)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &inFormat, asbdSize),
                  "input format (HAL \(hwIn.mChannelsPerFrame) ch @ \(hwIn.mSampleRate), muốn \(inFormat.mChannelsPerFrame) ch @ \(inFormat.mSampleRate) flags \(inFormat.mFormatFlags))")
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &outFormat, asbdSize), "output format")

        var callback = AURenderCallbackStruct(inputProc: lm_io_render_callback(), inputProcRefCon: UnsafeMutableRawPointer(io))
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                       &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "render callback")

        try check(AudioUnitInitialize(unit), "AudioUnitInitialize")
    }

    /// Non-interleaved Float32 (same layout as AVAudioFormat's standard format).
    static func floatFormat(sampleRate: Double, channels: UInt32) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0
        )
    }

    /// Hooks the engine (already in manual-rendering realtime mode) to the callback.
    func bind(engine: AVAudioEngine, micFormat: AVAudioFormat) throws {
        guard lm_io_bind_engine(io, engine, micFormat) else {
            throw AudioEngineManager.Failure("Không nối được AVAudioEngine (manual rendering) với I/O.")
        }
    }

    /// The app-audio channels of the capture (for the app-channel stage). Stable while allocated.
    var appView: UnsafePointer<AudioBufferList>? { lm_io_app_view(io) }

    func start() throws {
        guard let unit else { return }
        try check(AudioOutputUnitStart(unit), "AudioOutputUnitStart")
        running = true
    }

    /// Stops the hardware first, then releases the engine block — so the callback can't run on a dead engine.
    func dispose() {
        if let unit {
            if running { AudioOutputUnitStop(unit) }
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        running = false
        unit = nil
        io.pointee.unit = nil
        lm_io_unbind_engine(io)
        lm_io_deallocate(io)
    }

    private func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else {
            throw AudioEngineManager.Failure("\(what) lỗi (OSStatus \(status) '\(CA.fourCC(UInt32(bitPattern: status)))').")
        }
    }
}
