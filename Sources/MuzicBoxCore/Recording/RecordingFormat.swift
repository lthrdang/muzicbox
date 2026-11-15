import Foundation

/// File format of a recording. Every recorded source (the mix or one channel) becomes its own mono
/// or stereo file at the engine's sample rate; nothing is resampled.
public enum RecordingFormat: String, CaseIterable, Codable, Sendable {
    /// RIFF/WAVE, PCM 24-bit little-endian. The default: every editor and DAW reads it.
    case wav24
    /// RIFF/WAVE, IEEE float 32-bit (format tag 3). Cannot clip.
    case wavFloat32
    /// MPEG-4 audio, AAC-LC (256 kbps stereo, 128 kbps mono), encoded live.
    case m4a

    public static let `default`: RecordingFormat = .wav24

    public var fileExtension: String {
        switch self {
        case .wav24, .wavFloat32: return "wav"
        case .m4a: return "m4a"
        }
    }

    /// True when a file cut short by a crash or power loss is still readable (WAV: the header is
    /// refreshed every ~2 s). An M4A is only playable once it has been finalized.
    public var survivesCrash: Bool { self != .m4a }

    /// AAC bit rate in bits per second for a channel count (`nil` for the PCM formats).
    public func aacBitRate(channels: Int) -> Int? {
        guard self == .m4a else { return nil }
        return channels >= 2 ? 256_000 : 128_000
    }

    /// Approximate bytes written per second of audio for one file (headers excluded).
    public func bytesPerSecond(channels: Int, sampleRate: Double) -> Double {
        switch self {
        case .wav24: return 3 * Double(channels) * sampleRate
        case .wavFloat32: return 4 * Double(channels) * sampleRate
        case .m4a: return Double(aacBitRate(channels: channels) ?? 0) / 8
        }
    }

    /// User-facing (Vietnamese) name.
    public var label: String {
        switch self {
        case .wav24: return "WAV 24-bit"
        case .wavFloat32: return "WAV 32-bit float"
        case .m4a: return "M4A (AAC)"
        }
    }

    /// User-facing (Vietnamese) one-line hint shown next to the choice.
    public var hint: String {
        switch self {
        case .wav24:
            return "Mở được ở mọi nơi: CapCut, Premiere, DaVinci, Logic, Pro Tools."
        case .wavFloat32:
            return "Không bao giờ bị vỡ tiếng; một số app dựng video đơn giản có thể không đọc được."
        case .m4a:
            return "File nhỏ; nếu app tắt đột ngột giữa chừng thì không cứu được file."
        }
    }
}

/// An error from a recording file writer. Writers never crash on I/O failures; they throw this.
public enum RecordingFileError: Error, Equatable, CustomStringConvertible {
    case unsupportedChannelCount(Int)
    case invalidSampleRate(Double)
    case invalidArgument(String)
    case fileExists(path: String)
    case openFailed(path: String, errno: Int32)
    case writeFailed(path: String, errno: Int32)
    case diskFull(path: String)
    case encoder(step: String, status: Int32)
    /// The writer was closed, or an earlier write failed; no more audio is accepted.
    case notWritable

    public var description: String {
        switch self {
        case .unsupportedChannelCount(let n): return "unsupported channel count \(n) (1 or 2)"
        case .invalidSampleRate(let r): return "invalid sample rate \(r)"
        case .invalidArgument(let s): return "invalid argument: \(s)"
        case .fileExists(let p): return "file already exists: \(p)"
        case .openFailed(let p, let e): return "cannot open \(p): \(String(cString: strerror(e)))"
        case .writeFailed(let p, let e): return "write failed on \(p): \(String(cString: strerror(e)))"
        case .diskFull(let p): return "disk full while writing \(p)"
        case .encoder(let step, let st): return "AAC encoder error in \(step): OSStatus \(st)"
        case .notWritable: return "writer is closed or failed"
        }
    }

    /// User-facing (Vietnamese) message for the UI. `description` stays English for the log.
    public var userMessage: String {
        switch self {
        case .diskFull: return "Ổ đĩa đã đầy — đã dừng ghi."
        case .fileExists, .openFailed: return "Không ghi được vào thư mục đã chọn."
        case .writeFailed: return "Lỗi khi ghi file — đã dừng ghi."
        case .encoder: return "Lỗi khi mã hoá M4A — hãy thử WAV."
        case .invalidSampleRate: return "Định dạng này không hỗ trợ tần số lấy mẫu hiện tại — hãy chọn WAV."
        case .unsupportedChannelCount, .invalidArgument, .notWritable: return "Không ghi âm được."
        }
    }
}

/// One output file of a recording (the mix or one channel), possibly split over several files.
///
/// Not thread-safe: create, append and close from one non-real-time thread (the writer thread).
/// Inputs are Float32 samples, nominally in [-1, 1]; non-finite samples are written as silence.
public protocol RecordingFileWriter: AnyObject {
    var format: RecordingFormat { get }
    var channelCount: Int { get }
    var sampleRate: Double { get }
    /// Frames accepted so far (all parts together).
    var framesWritten: Int64 { get }
    /// Bytes on disk so far (all parts together, headers included).
    var bytesWritten: Int64 { get }
    /// Every file produced so far, in order (`…_part2.wav` and later only after a split).
    var urls: [URL] { get }
    /// Appends `frames` frames given as one pointer per channel (`channels.count == channelCount`).
    func append(planar channels: [UnsafePointer<Float>], frames: Int) throws
    /// Appends `frames` interleaved frames (`frames * channelCount` samples).
    func append(interleaved samples: UnsafePointer<Float>, frames: Int) throws
    /// Finalizes the file(s). Safe to call twice; later appends throw `.notWritable`.
    func close() throws
}

extension RecordingFileWriter {
    /// Appends from Swift arrays, one per channel (mostly for tests and non-hot paths).
    public func append(planar channels: [[Float]]) throws {
        guard channels.count == channelCount else {
            throw RecordingFileError.invalidArgument("expected \(channelCount) channels, got \(channels.count)")
        }
        let frames = channels.first?.count ?? 0
        guard channels.allSatisfy({ $0.count == frames }) else {
            throw RecordingFileError.invalidArgument("channel arrays differ in length")
        }
        guard frames > 0 else { return }
        // Pointers stay valid only inside withUnsafeBufferPointer; copy into one contiguous block.
        let block = UnsafeMutablePointer<Float>.allocate(capacity: frames * channelCount)
        defer { block.deallocate() }
        for (c, ch) in channels.enumerated() {
            ch.withUnsafeBufferPointer { (block + c * frames).update(from: $0.baseAddress!, count: frames) }
        }
        try append(planar: (0..<channelCount).map { UnsafePointer(block + $0 * frames) }, frames: frames)
    }

    /// Appends interleaved samples from a Swift array (`samples.count` a multiple of `channelCount`).
    public func append(interleaved samples: [Float]) throws {
        guard samples.count % channelCount == 0 else {
            throw RecordingFileError.invalidArgument("sample count is not a multiple of the channel count")
        }
        guard !samples.isEmpty else { return }
        try samples.withUnsafeBufferPointer {
            try append(interleaved: $0.baseAddress!, frames: samples.count / channelCount)
        }
    }
}

/// Creates the writer for a format.
public func makeRecordingFileWriter(url: URL, format: RecordingFormat, channelCount: Int,
                                    sampleRate: Double) throws -> RecordingFileWriter {
    switch format {
    case .wav24, .wavFloat32:
        return try WAVFileWriter(url: url, format: format, channelCount: channelCount, sampleRate: sampleRate)
    case .m4a:
        return try AACFileWriter(url: url, channelCount: channelCount, sampleRate: sampleRate)
    }
}
