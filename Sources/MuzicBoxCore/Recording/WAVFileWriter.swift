import Foundation

/// Crash-tolerant RIFF/WAVE writer: a 44-byte header followed by interleaved little-endian samples,
/// written with POSIX `write`.
///
/// - The header's RIFF and data sizes are rewritten (`fsync`, `pwrite`, `fsync`) right after
///   opening, every `headerRefreshSeconds` of audio and at close, so a crash leaves a valid file
///   that is missing at most the audio since the last refresh. The audio is synced before the
///   header that claims it; on power loss the drive cache may still cost a little more (see `sync`).
/// - A file is split just under 4 GB at a frame boundary: `Take.wav`, `Take_part2.wav`, ….
/// - Files are created exclusively (`O_EXCL`): an existing file is never overwritten.
/// - Not thread-safe; call from one non-real-time thread.
public final class WAVFileWriter: RecordingFileWriter {
    public static let headerSize = 44
    /// Default size limit per file: 1 MiB under the 4 GiB a 32-bit RIFF size can describe.
    public static let defaultMaxFileBytes: Int64 = 0xFFFF_FFFF - 1_048_576
    /// Frames converted and written per `write` call.
    static let chunkFrames = 4096

    public let format: RecordingFormat
    public let channelCount: Int
    public let sampleRate: Double
    public private(set) var framesWritten: Int64 = 0
    public private(set) var bytesWritten: Int64 = 0
    public private(set) var urls: [URL] = []

    /// Frames each file holds before the next part starts.
    public let framesPerFile: Int64
    let bytesPerSample: Int
    let blockAlign: Int
    private let baseURL: URL
    private let refreshFrames: Int64

    private var fd: Int32 = -1
    private var currentURL: URL
    private var fileFrames: Int64 = 0          // frames in the current part
    private var framesSinceRefresh: Int64 = 0
    /// Frames the current part's on-disk header describes (what a crash would leave readable).
    private(set) var framesInHeader: Int64 = 0
    private var writable = true
    private var closed = false
    private let scratch: UnsafeMutablePointer<UInt8>

    /// - Parameters:
    ///   - format: `.wav24` or `.wavFloat32`.
    ///   - maxFileBytes: size limit per file, header included (injectable for tests).
    ///   - headerRefreshSeconds: audio duration between header refreshes.
    public init(url: URL, format: RecordingFormat, channelCount: Int, sampleRate: Double,
                maxFileBytes: Int64 = WAVFileWriter.defaultMaxFileBytes,
                headerRefreshSeconds: Double = 2.0) throws {
        guard format == .wav24 || format == .wavFloat32 else {
            throw RecordingFileError.invalidArgument("WAVFileWriter cannot write \(format.rawValue)")
        }
        guard channelCount == 1 || channelCount == 2 else {
            throw RecordingFileError.unsupportedChannelCount(channelCount)
        }
        guard sampleRate.isFinite, sampleRate >= 1, sampleRate <= 768_000,
              sampleRate == sampleRate.rounded() else {
            throw RecordingFileError.invalidSampleRate(sampleRate)
        }
        guard headerRefreshSeconds.isFinite, headerRefreshSeconds > 0, headerRefreshSeconds <= 3_600 else {
            throw RecordingFileError.invalidArgument("headerRefreshSeconds must be in (0, 3600]")
        }
        let bps = format == .wav24 ? 3 : 4
        let align = bps * channelCount
        // The +1 leaves room for the RIFF pad byte after an odd-sized data chunk.
        let limit = min(max(maxFileBytes, 0), WAVFileWriter.defaultMaxFileBytes)
        let perFile = (limit - Int64(WAVFileWriter.headerSize) - 1) / Int64(align)
        guard perFile >= 1 else {
            throw RecordingFileError.invalidArgument("maxFileBytes \(maxFileBytes) holds no frame")
        }
        self.format = format
        self.channelCount = channelCount
        self.sampleRate = sampleRate
        self.bytesPerSample = bps
        self.blockAlign = align
        self.framesPerFile = perFile
        self.baseURL = url
        self.currentURL = url
        self.refreshFrames = max(1, Int64((sampleRate * headerRefreshSeconds).rounded()))
        self.scratch = .allocate(capacity: WAVFileWriter.chunkFrames * align)
        try openPart(url)
    }

    deinit {
        // An abandoned writer still leaves a complete file; errors cannot be reported from here.
        try? close()
        scratch.deallocate()
    }

    /// URL of part `n` (2, 3, …) of a split file: `Take.wav` → `Take_part2.wav`.
    public static func partURL(_ url: URL, part: Int) -> URL {
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        let name = ext.isEmpty ? "\(stem)_part\(part)" : "\(stem)_part\(part).\(ext)"
        return url.deletingLastPathComponent().appendingPathComponent(name)
    }

    // MARK: - Appending

    public func append(planar channels: [UnsafePointer<Float>], frames: Int) throws {
        guard channels.count == channelCount else {
            throw RecordingFileError.invalidArgument("expected \(channelCount) channels, got \(channels.count)")
        }
        try write(frames: frames) { start, count in
            for c in 0..<channelCount {
                let src = channels[c] + start
                for i in 0..<count { store(src[i], frame: i, channel: c) }
            }
        }
    }

    public func append(interleaved samples: UnsafePointer<Float>, frames: Int) throws {
        try write(frames: frames) { start, count in
            let src = samples + start * channelCount
            for i in 0..<count {
                for c in 0..<channelCount { store(src[i * channelCount + c], frame: i, channel: c) }
            }
        }
    }

    /// Splits `frames` into chunks that fit the scratch buffer and the current part, fills the
    /// scratch with `fill(startFrame, count)` and writes it out.
    private func write(frames: Int, fill: (_ start: Int, _ count: Int) -> Void) throws {
        guard writable, !closed else { throw RecordingFileError.notWritable }
        guard frames >= 0 else { throw RecordingFileError.invalidArgument("negative frame count") }
        var done = 0
        while done < frames {
            if fileFrames >= framesPerFile { try startNextPart() }
            let room = Int(min(Int64(Self.chunkFrames), framesPerFile - fileFrames))
            let count = min(room, frames - done)
            fill(done, count)
            do {
                try writeAll(scratch, count * blockAlign)
            } catch {
                writable = false
                throw error
            }
            done += count
            fileFrames += Int64(count)
            framesWritten += Int64(count)
            bytesWritten += Int64(count * blockAlign)
            framesSinceRefresh += Int64(count)
            if framesSinceRefresh >= refreshFrames { try refreshHeader() }
        }
    }

    @inline(__always)
    private func store(_ x: Float, frame: Int, channel: Int) {
        let p = scratch + frame * blockAlign + channel * bytesPerSample
        if bytesPerSample == 3 {
            let v = UInt32(bitPattern: Self.int24(x))
            p[0] = UInt8(truncatingIfNeeded: v)
            p[1] = UInt8(truncatingIfNeeded: v >> 8)
            p[2] = UInt8(truncatingIfNeeded: v >> 16)
        } else {
            let v = (x.isFinite ? x : 0).bitPattern
            p[0] = UInt8(truncatingIfNeeded: v)
            p[1] = UInt8(truncatingIfNeeded: v >> 8)
            p[2] = UInt8(truncatingIfNeeded: v >> 16)
            p[3] = UInt8(truncatingIfNeeded: v >> 24)
        }
    }

    /// Float → signed 24-bit: scaled by 2^23 (so k / 2^23 round-trips exactly, as Core Audio
    /// reads it back), rounded to nearest, clamped to [-2^23, 2^23 - 1]. NaN and ±infinity
    /// become 0: a non-finite sample is a fault upstream and must not turn into a full-scale burst.
    @inline(__always)
    static func int24(_ x: Float) -> Int32 {
        guard x.isFinite else { return 0 }
        let s = (x * 8_388_608).rounded(.toNearestOrEven)
        if s >= 8_388_607 { return 8_388_607 }
        if s <= -8_388_608 { return -8_388_608 }
        return Int32(s)
    }

    // MARK: - Closing

    public func close() throws {
        guard !closed else { return }
        closed = true
        try finishPart()
    }

    // MARK: - Files

    /// Creates `url` exclusively and writes an empty, valid header. On failure after the file was
    /// created, the file is closed and removed again so no stray file takes the name.
    private func openPart(_ url: URL) throws {
        let path = url.path
        let fd = url.withUnsafeFileSystemRepresentation { rep -> Int32 in
            guard let rep else { return -1 }
            return Darwin.open(rep, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        }
        if fd < 0 {
            let e = errno
            writable = false
            if e == EEXIST { throw RecordingFileError.fileExists(path: path) }
            if e == ENOSPC || e == EDQUOT { throw RecordingFileError.diskFull(path: path) }
            throw RecordingFileError.openFailed(path: path, errno: e)
        }
        self.fd = fd
        currentURL = url
        fileFrames = 0
        framesSinceRefresh = 0
        framesInHeader = 0
        let header = Self.header(format: format, channelCount: channelCount, sampleRate: sampleRate,
                                 dataBytes: 0)
        do {
            try header.withUnsafeBytes { try writeAll($0.baseAddress!, $0.count) }
            try sync(full: false)
        } catch {
            writable = false
            Darwin.close(fd)
            self.fd = -1
            _ = url.withUnsafeFileSystemRepresentation { rep in rep.map { unlink($0) } }
            throw error
        }
        urls.append(url)
        bytesWritten += Int64(header.count)
    }

    /// Opens the next part. A stale part file of an earlier take with the same name is skipped
    /// (the next free part number is used) rather than losing the rest of this take.
    private func startNextPart() throws {
        try finishPart()
        var part = urls.count + 1
        while true {
            do {
                writable = true
                try openPart(Self.partURL(baseURL, part: part))
                return
            } catch RecordingFileError.fileExists where part < urls.count + 1_000 {
                part += 1
            }
        }
    }

    /// Pads an odd data chunk, writes the final header, flushes to the media and closes the
    /// current part. The final header is attempted even when the pad byte fails, and the file
    /// descriptor is always closed.
    private func finishPart() throws {
        guard fd >= 0 else { return }
        defer {
            Darwin.close(fd)
            fd = -1
        }
        let odd = (fileFrames * Int64(blockAlign)) % 2 == 1
        var padded = false
        var firstError: Error?
        if odd && writable {
            do {
                var pad: UInt8 = 0
                try writeAll(&pad, 1)
                bytesWritten += 1
                padded = true
            } catch {
                firstError = error
            }
        }
        do {
            try writeHeader(padded: padded)
            try sync(full: true)
        } catch {
            firstError = firstError ?? error
        }
        if let firstError {
            writable = false
            throw firstError
        }
    }

    private func refreshHeader() throws {
        do {
            try writeHeader(padded: false)
        } catch {
            writable = false
            throw error
        }
    }

    /// Makes the audio written so far durable before the header claims it, then rewrites the
    /// header and makes that durable too.
    private func writeHeader(padded: Bool) throws {
        try sync(full: false)
        let dataBytes = fileFrames * Int64(blockAlign)
        let header = Self.header(format: format, channelCount: channelCount, sampleRate: sampleRate,
                                 dataBytes: UInt32(dataBytes), padByte: padded)
        var n = -1
        repeat {
            n = header.withUnsafeBytes { pwrite(fd, $0.baseAddress!, $0.count, 0) }
        } while n < 0 && errno == EINTR
        if n < 0 { throw ioError(errno) }
        if n != header.count { throw RecordingFileError.writeFailed(path: currentURL.path, errno: EIO) }
        try sync(full: false)
        framesInHeader = fileFrames
        framesSinceRefresh = 0
    }

    /// `fsync`, retried on EINTR. `full` additionally asks the drive to flush its cache
    /// (`F_FULLFSYNC`, falling back to `fsync` where the file system does not support it).
    /// Plain `fsync` on macOS does not flush the drive cache, so a power loss can still cost the
    /// last refresh interval or so; a process crash costs at most the audio since the last refresh.
    private func sync(full: Bool) throws {
        if full && fcntl(fd, F_FULLFSYNC) == 0 { return }
        while fsync(fd) != 0 {
            let e = errno
            if e != EINTR { throw ioError(e) }
        }
    }

    private func writeAll(_ p: UnsafeRawPointer, _ count: Int) throws {
        var off = 0
        while off < count {
            let n = Darwin.write(fd, p + off, count - off)
            if n < 0 {
                let e = errno
                if e == EINTR { continue }
                throw ioError(e)
            }
            if n == 0 { throw RecordingFileError.writeFailed(path: currentURL.path, errno: EIO) }
            off += n
        }
    }

    private func ioError(_ e: Int32) -> RecordingFileError {
        if e == ENOSPC || e == EDQUOT { return .diskFull(path: currentURL.path) }
        return .writeFailed(path: currentURL.path, errno: e)
    }

    // MARK: - Header

    /// The 44-byte canonical header: `RIFF` size, `WAVE`, a 16-byte `fmt ` chunk (tag 1 = PCM or
    /// 3 = IEEE float) and the `data` chunk size. `padByte` counts the pad byte that follows an
    /// odd-sized data chunk in the RIFF size.
    static func header(format: RecordingFormat, channelCount: Int, sampleRate: Double,
                       dataBytes: UInt32, padByte: Bool = false) -> [UInt8] {
        let bps = format == .wav24 ? 3 : 4
        let align = UInt16(bps * channelCount)
        let rate = UInt32(sampleRate)
        var h: [UInt8] = []
        h.reserveCapacity(headerSize)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { h.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { h.append(contentsOf: $0) } }
        func tag(_ s: String) { h.append(contentsOf: Array(s.utf8)) }
        tag("RIFF")
        u32(36 &+ dataBytes &+ (padByte ? 1 : 0))
        tag("WAVE")
        tag("fmt ")
        u32(16)
        u16(format == .wav24 ? 1 : 3)
        u16(UInt16(channelCount))
        u32(rate)
        u32(rate &* UInt32(align))
        u16(align)
        u16(UInt16(bps * 8))
        tag("data")
        u32(dataBytes)
        return h
    }
}
