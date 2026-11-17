import AudioToolbox
import Foundation

/// Live AAC-LC encoder into an `.m4a` file through `ExtAudioFile` (synchronous writes on the
/// calling thread). 256 kbps stereo, 128 kbps mono, at the engine's sample rate.
///
/// The file is only playable after `close()` (or deinit) finalized it; a crash mid-take loses it.
/// Not thread-safe; call from one non-real-time thread.
public final class AACFileWriter: RecordingFileWriter {
    static let chunkFrames = 4096

    public let format: RecordingFormat = .m4a
    public let channelCount: Int
    public let sampleRate: Double
    /// Bit rate the encoder reports after configuration (bits per second).
    public private(set) var bitRate: Int = 0
    public private(set) var framesWritten: Int64 = 0
    public let urls: [URL]
    private let url: URL
    private var file: ExtAudioFileRef?
    private var writable = true
    private let scratch: UnsafeMutablePointer<Float>

    public init(url: URL, channelCount: Int, sampleRate: Double) throws {
        guard channelCount == 1 || channelCount == 2 else {
            throw RecordingFileError.unsupportedChannelCount(channelCount)
        }
        // Core Audio's AAC-LC encoder does not take rates above 48 kHz, and nothing is resampled:
        // a faster engine must record WAV.
        guard AACFileWriter.supports(sampleRate: sampleRate) else {
            throw RecordingFileError.invalidSampleRate(sampleRate)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            throw RecordingFileError.fileExists(path: url.path)
        }
        self.channelCount = channelCount
        self.sampleRate = sampleRate
        self.url = url
        self.urls = [url]
        self.scratch = .allocate(capacity: AACFileWriter.chunkFrames * channelCount)

        var fileFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channelCount), mBitsPerChannel: 0, mReserved: 0)
        var created: ExtAudioFileRef?
        // No kAudioFileFlags_EraseFile: never overwrite.
        try check(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileM4AType, &fileFormat, nil, 0, &created),
                  "ExtAudioFileCreateWithURL")
        guard let ref = created else { throw RecordingFileError.encoder(step: "ExtAudioFileCreateWithURL", status: -1) }
        file = ref

        do {
            let bytesPerFrame = UInt32(4 * channelCount)
            var client = AudioStreamBasicDescription(
                mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: bytesPerFrame, mFramesPerPacket: 1, mBytesPerFrame: bytesPerFrame,
                mChannelsPerFrame: UInt32(channelCount), mBitsPerChannel: 32, mReserved: 0)
            try check(ExtAudioFileSetProperty(ref, kExtAudioFileProperty_ClientDataFormat,
                                              UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client),
                      "set client format")
            configureBitRate(ref, wanted: RecordingFormat.m4a.aacBitRate(channels: channelCount) ?? 128_000)
        } catch {
            ExtAudioFileDispose(ref)
            file = nil
            writable = false
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// True when M4A can be recorded at this engine rate (8–48 kHz).
    public static func supports(sampleRate: Double) -> Bool {
        sampleRate.isFinite && sampleRate >= 8_000 && sampleRate <= 48_000
    }

    deinit {
        try? close()
        scratch.deallocate()
    }

    /// Sets the AAC bit rate on the file's converter. If the encoder rejects it (an unusual
    /// sample rate), its own default stays: a take at another bit rate beats no take.
    private func configureBitRate(_ ref: ExtAudioFileRef, wanted: Int) {
        var rawConverter: AudioConverterRef?
        var size = UInt32(MemoryLayout<AudioConverterRef?>.size)
        guard ExtAudioFileGetProperty(ref, kExtAudioFileProperty_AudioConverter, &size, &rawConverter) == noErr,
              let converter = rawConverter else { return }
        var rate = UInt32(wanted)
        if AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate,
                                     UInt32(MemoryLayout<UInt32>.size), &rate) == noErr {
            // A NULL converter config makes ExtAudioFile pick up the changed converter settings.
            var config: UnsafeRawPointer? = nil
            _ = ExtAudioFileSetProperty(ref, kExtAudioFileProperty_ConverterConfig,
                                        UInt32(MemoryLayout<UnsafeRawPointer?>.size), &config)
        }
        var actual: UInt32 = 0
        var actualSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioConverterGetProperty(converter, kAudioConverterEncodeBitRate, &actualSize, &actual) == noErr {
            bitRate = Int(actual)
        }
    }

    /// Size of the file on disk so far (the encoder writes as it goes).
    public var bytesWritten: Int64 {
        var st = stat()
        return stat(url.path, &st) == 0 ? Int64(st.st_size) : 0
    }

    public func append(planar channels: [UnsafePointer<Float>], frames: Int) throws {
        guard channels.count == channelCount else {
            throw RecordingFileError.invalidArgument("expected \(channelCount) channels, got \(channels.count)")
        }
        try encode(frames: frames) { start, count in
            for c in 0..<channelCount {
                let src = channels[c] + start
                for i in 0..<count { scratch[i * channelCount + c] = Self.clean(src[i]) }
            }
        }
    }

    public func append(interleaved samples: UnsafePointer<Float>, frames: Int) throws {
        try encode(frames: frames) { start, count in
            let src = samples + start * channelCount
            for i in 0..<(count * channelCount) { scratch[i] = Self.clean(src[i]) }
        }
    }

    @inline(__always)
    private static func clean(_ x: Float) -> Float { x.isFinite ? x : 0 }

    private func encode(frames: Int, fill: (_ start: Int, _ count: Int) -> Void) throws {
        guard writable, let file else { throw RecordingFileError.notWritable }
        guard frames >= 0 else { throw RecordingFileError.invalidArgument("negative frame count") }
        var done = 0
        while done < frames {
            let count = min(Self.chunkFrames, frames - done)
            fill(done, count)
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: UInt32(channelCount),
                                      mDataByteSize: UInt32(count * channelCount * 4),
                                      mData: UnsafeMutableRawPointer(scratch)))
            let status = ExtAudioFileWrite(file, UInt32(count), &list)
            if status != noErr {
                writable = false
                throw RecordingFileError.encoder(step: "ExtAudioFileWrite", status: status)
            }
            done += count
            framesWritten += Int64(count)
        }
    }

    /// Flushes the encoder and finalizes the M4A. Safe to call twice.
    public func close() throws {
        writable = false
        guard let file else { return }
        self.file = nil
        try check(ExtAudioFileDispose(file), "ExtAudioFileDispose")
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw RecordingFileError.encoder(step: step, status: status) }
    }
}
