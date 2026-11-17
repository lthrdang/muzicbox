import AVFoundation
import Foundation
import Testing
@testable import MuzicBoxCore

/// A fresh empty folder under the temporary directory, removed by `cleanup()`.
struct RecordingTempFolder {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MuzicBoxRecordingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    func cleanup() { try? FileManager.default.removeItem(at: url) }
}

/// Reads a whole file as planar Float32 with AVAudioFile.
struct RecordingReadBack {
    let sampleRate: Double
    let channels: Int
    let length: Int64
    let samples: [[Float]]

    init(_ url: URL) throws {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        sampleRate = file.fileFormat.sampleRate
        channels = Int(file.fileFormat.channelCount)
        length = file.length
        guard length > 0 else { samples = Array(repeating: [], count: channels); return }
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                      frameCapacity: AVAudioFrameCount(length))!
        try file.read(into: buffer)
        let n = Int(buffer.frameLength)
        samples = (0..<channels).map { c in Array(UnsafeBufferPointer(start: buffer.floatChannelData![c], count: n)) }
    }
}

private func u32(_ d: [UInt8], _ at: Int) -> UInt32 {
    UInt32(d[at]) | UInt32(d[at + 1]) << 8 | UInt32(d[at + 2]) << 16 | UInt32(d[at + 3]) << 24
}
private func u16(_ d: [UInt8], _ at: Int) -> UInt16 { UInt16(d[at]) | UInt16(d[at + 1]) << 8 }
private func ascii(_ d: [UInt8], _ at: Int) -> String { String(decoding: d[at..<at + 4], as: UTF8.self) }

/// Deterministic test signal: a ramp-ish pattern that is exact in 24-bit (multiples of 2^-12).
private func pattern(_ i: Int, channel: Int) -> Float {
    Float((i * 37 + channel * 1001) % 4000) / 4096 - 0.5
}

@Suite("Recording formats")
struct RecordingFormatTests {
    @Test func extensionsAndRates() {
        #expect(RecordingFormat.wav24.fileExtension == "wav")
        #expect(RecordingFormat.wavFloat32.fileExtension == "wav")
        #expect(RecordingFormat.m4a.fileExtension == "m4a")
        #expect(RecordingFormat.default == .wav24)
        #expect(RecordingFormat.wav24.bytesPerSecond(channels: 2, sampleRate: 48_000) == 288_000)
        #expect(RecordingFormat.wavFloat32.bytesPerSecond(channels: 1, sampleRate: 48_000) == 192_000)
        #expect(RecordingFormat.m4a.bytesPerSecond(channels: 2, sampleRate: 48_000) == 32_000)
        #expect(RecordingFormat.m4a.bytesPerSecond(channels: 1, sampleRate: 48_000) == 16_000)
        #expect(RecordingFormat.wav24.survivesCrash && !RecordingFormat.m4a.survivesCrash)
        for f in RecordingFormat.allCases { #expect(!f.label.isEmpty && !f.hint.isEmpty) }
    }

    @Test func diskSpace() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let free = try #require(DiskSpace.availableBytes(at: tmp.url))
        #expect(free > 0)
        // A folder that does not exist yet resolves through its parent.
        #expect(DiskSpace.availableBytes(at: tmp.file("not/yet/here")) != nil)
        #expect(DiskSpace.remainingSeconds(freeBytes: 1_500_000_000, bytesPerSecond: 1_000_000) == 1_000)
        #expect(DiskSpace.remainingSeconds(freeBytes: 100, bytesPerSecond: 1_000) == 0)
        #expect(DiskSpace.remainingSeconds(freeBytes: 1_000, bytesPerSecond: 0) == nil)
        #expect(DiskSpace.remainingSeconds(freeBytes: 2_000, bytesPerSecond: 100, reserveBytes: 0) == 20)
        #expect(DiskSpace.defaultDestination.lastPathComponent == "MuzicBox")
        #expect(DiskSpace.defaultDestination.deletingLastPathComponent().lastPathComponent == "Music")
    }
}

@Suite("WAV writer")
struct WAVWriterTests {
    /// Criterion 1: every header field for mono/stereo × int24/float, including the pad byte that
    /// follows an odd data chunk.
    @Test(arguments: [(RecordingFormat.wav24, 1), (.wav24, 2), (.wavFloat32, 1), (.wavFloat32, 2)])
    func headerBytes(format: RecordingFormat, channels: Int) throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let url = tmp.file("h.wav")
        let frames = 3
        let w = try WAVFileWriter(url: url, format: format, channelCount: channels, sampleRate: 48_000)
        try w.append(interleaved: [Float](repeating: 0.25, count: frames * channels))
        try w.close()

        let d = [UInt8](try Data(contentsOf: url))
        let bps = format == .wav24 ? 3 : 4
        let dataBytes = frames * channels * bps
        let pad = dataBytes % 2
        #expect(d.count == 44 + dataBytes + pad)
        #expect(ascii(d, 0) == "RIFF")
        #expect(u32(d, 4) == UInt32(36 + dataBytes + pad))
        #expect(ascii(d, 8) == "WAVE")
        #expect(ascii(d, 12) == "fmt ")
        #expect(u32(d, 16) == 16)
        #expect(u16(d, 20) == (format == .wav24 ? 1 : 3))
        #expect(u16(d, 22) == UInt16(channels))
        #expect(u32(d, 24) == 48_000)
        #expect(u32(d, 28) == UInt32(48_000 * channels * bps))
        #expect(u16(d, 32) == UInt16(channels * bps))
        #expect(u16(d, 34) == UInt16(bps * 8))
        #expect(ascii(d, 36) == "data")
        #expect(u32(d, 40) == UInt32(dataBytes))
        if pad == 1 { #expect(d.last == 0) }
        #expect(w.framesWritten == Int64(frames))
        #expect(w.bytesWritten == Int64(d.count))
        #expect(w.urls == [url])
        // First sample: 0.25 → int24 0x200000, or the float bit pattern 0x3E800000.
        if format == .wav24 {
            #expect(Array(d[44..<47]) == [0x00, 0x00, 0x20])
        } else {
            #expect(Array(d[44..<48]) == [0x00, 0x00, 0x80, 0x3E])
        }
    }

    /// Criterion 2: clamping and non-finite input.
    @Test func int24Conversion() {
        #expect(WAVFileWriter.int24(0) == 0)
        #expect(WAVFileWriter.int24(0.5) == 4_194_304)
        #expect(WAVFileWriter.int24(-0.5) == -4_194_304)
        #expect(WAVFileWriter.int24(1) == 8_388_607)
        #expect(WAVFileWriter.int24(-1) == -8_388_608)
        #expect(WAVFileWriter.int24(1.5) == 8_388_607)
        #expect(WAVFileWriter.int24(-7) == -8_388_608)
        #expect(WAVFileWriter.int24(.greatestFiniteMagnitude) == 8_388_607)
        #expect(WAVFileWriter.int24(-.greatestFiniteMagnitude) == -8_388_608)
        #expect(WAVFileWriter.int24(.nan) == 0)
        #expect(WAVFileWriter.int24(.infinity) == 0)
        #expect(WAVFileWriter.int24(-.infinity) == 0)
        #expect(WAVFileWriter.int24(1.0 / 8_388_608) == 1)
        #expect(WAVFileWriter.int24(0.4 / 8_388_608) == 0)
        #expect(WAVFileWriter.int24(0.6 / 8_388_608) == 1)
    }

    /// Criterion 2: int24 read-back within quantization, out-of-range input clamped, planar input.
    @Test func int24RoundTrip() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let url = tmp.file("i24.wav")
        let n = 10_000
        var left = (0..<n).map { Float(sin(Double($0) * 0.013)) * 0.9 }
        var right = (0..<n).map { Float(cos(Double($0) * 0.007)) * 0.7 }
        left[10] = 3; left[11] = -3; right[12] = .nan; right[13] = .infinity
        let w = try WAVFileWriter(url: url, format: .wav24, channelCount: 2, sampleRate: 44_100)
        try w.append(planar: [Array(left[0..<4321]), Array(right[0..<4321])])
        try w.append(planar: [Array(left[4321...]), Array(right[4321...])])
        try w.close()

        let r = try RecordingReadBack(url)
        #expect(r.sampleRate == 44_100 && r.channels == 2 && r.length == Int64(n))
        let q: Float = 1.0 / 8_388_608
        func expected(_ x: Float) -> Float {
            guard x.isFinite else { return 0 }
            return max(-1, min(1 - q, x))
        }
        var worst: Float = 0
        for i in 0..<n {
            worst = max(worst, abs(r.samples[0][i] - expected(left[i])), abs(r.samples[1][i] - expected(right[i])))
        }
        #expect(worst <= q)
        #expect(r.samples[0][10] == 1 - q && r.samples[0][11] == -1)
        #expect(r.samples[1][12] == 0 && r.samples[1][13] == 0)
    }

    /// Criterion 2: float is bit-exact (interleaved input), non-finite samples become 0.
    @Test func floatRoundTripIsBitExact() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let url = tmp.file("f32.wav")
        let n = 5_000
        var inter = [Float](repeating: 0, count: n * 2)
        for i in 0..<n {
            inter[2 * i] = Float(sin(Double(i) * 0.031)) * 1.7      // beyond 0 dBFS on purpose
            inter[2 * i + 1] = Float(i) * 1e-7 - 0.3
        }
        inter[100] = .nan
        let w = try WAVFileWriter(url: url, format: .wavFloat32, channelCount: 2, sampleRate: 48_000)
        try w.append(interleaved: inter)
        try w.close()

        let r = try RecordingReadBack(url)
        #expect(r.length == Int64(n) && r.channels == 2)
        var mismatches = 0
        for i in 0..<n {
            for c in 0..<2 {
                let want = inter[2 * i + c].isFinite ? inter[2 * i + c] : 0
                if r.samples[c][i].bitPattern != want.bitPattern { mismatches += 1 }
            }
        }
        #expect(mismatches == 0)
    }

    /// Criterion 3: the file on disk while the writer is still open (what a crash leaves) opens
    /// and holds every frame up to the last header refresh.
    @Test(arguments: [RecordingFormat.wav24, .wavFloat32])
    func crashLeavesReadableFile(format: RecordingFormat) throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let url = tmp.file("crash.wav")
        // Refresh every 1000 frames.
        let w = try WAVFileWriter(url: url, format: format, channelCount: 1, sampleRate: 48_000,
                                  headerRefreshSeconds: 1000.0 / 48_000)
        // A brand-new file is already valid (and empty).
        #expect(try RecordingReadBack(url).length == 0)

        let all = (0..<2_550).map { pattern($0, channel: 0) }
        var at = 0
        while at < all.count {
            let n = min(150, all.count - at)
            try w.append(planar: [Array(all[at..<at + n])])
            at += n
        }
        // Appends of 150: refreshes after 1050 and 2100 frames; the last 450 are not in the header.
        #expect(w.framesInHeader == 2_100)
        let r = try RecordingReadBack(url)
        #expect(r.length == w.framesInHeader)
        #expect(Array(r.samples[0]) == Array(all[0..<Int(r.length)]))
        try w.close()
        #expect(try RecordingReadBack(url).length == 2_550)
    }

    /// Criterion 3: a writer released without close still leaves a complete file.
    @Test func releasedWriterFinalizes() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let url = tmp.file("dropped.wav")
        do {
            let w = try WAVFileWriter(url: url, format: .wav24, channelCount: 1, sampleRate: 48_000)
            try w.append(interleaved: [Float](repeating: 0.1, count: 777))
        }
        #expect(try RecordingReadBack(url).length == 777)
    }

    /// Criterion 4: split at frame boundaries, every part valid, nothing lost or duplicated.
    @Test(arguments: [(RecordingFormat.wav24, 1), (.wav24, 2), (.wavFloat32, 2)])
    func splitsIntoParts(format: RecordingFormat, channels: Int) throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let url = tmp.file("take.wav")
        let align = (format == .wav24 ? 3 : 4) * channels
        let w = try WAVFileWriter(url: url, format: format, channelCount: channels, sampleRate: 48_000,
                                  maxFileBytes: Int64(44 + 1 + align * 1_000))
        #expect(w.framesPerFile == 1_000)
        let total = 2_500
        let src = (0..<channels).map { c in (0..<total).map { pattern($0, channel: c) } }
        var at = 0
        for step in [333, 667, 1, 999, 500] {     // boundaries land inside and exactly on appends
            try w.append(planar: src.map { Array($0[at..<at + step]) })
            at += step
        }
        #expect(at == total)
        try w.close()

        #expect(w.urls == [url, tmp.file("take_part2.wav"), tmp.file("take_part3.wav")])
        #expect(w.framesWritten == Int64(total))
        var joined = Array(repeating: [Float](), count: channels)
        var lengths: [Int64] = []
        var bytes: Int64 = 0
        for part in w.urls {
            let r = try RecordingReadBack(part)
            #expect(r.channels == channels)
            lengths.append(r.length)
            for c in 0..<channels { joined[c] += r.samples[c] }
            let attrs = try FileManager.default.attributesOfItem(atPath: part.path)
            let size = try #require((attrs[.size] as? NSNumber)?.int64Value)
            #expect(size <= Int64(44 + 1 + align * 1_000))
            bytes += size
        }
        #expect(lengths == [1_000, 1_000, 500])
        #expect(joined == src)
        #expect(w.bytesWritten == bytes)
    }

    /// Criterion 4: odd-sized parts get their pad byte, and a stale part file of an earlier take
    /// is skipped instead of ending the take.
    @Test func splitWithOddPartsAndStalePart() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let url = tmp.file("odd.wav")
        try Data([7]).write(to: tmp.file("odd_part2.wav"))
        let w = try WAVFileWriter(url: url, format: .wav24, channelCount: 1, sampleRate: 48_000,
                                  maxFileBytes: 44 + 1 + 3 * 7)
        #expect(w.framesPerFile == 7)
        let src = (0..<20).map { pattern($0, channel: 0) }
        try w.append(planar: [src])
        try w.close()
        #expect(w.urls == [url, tmp.file("odd_part3.wav"), tmp.file("odd_part4.wav")])
        #expect(try Data(contentsOf: tmp.file("odd_part2.wav")) == Data([7]))
        var joined: [Float] = []
        for part in w.urls {
            let bytes = [UInt8](try Data(contentsOf: part))
            let dataBytes = Int(u32(bytes, 40))
            #expect(bytes.count == 44 + dataBytes + dataBytes % 2)
            #expect(Int(u32(bytes, 4)) == 36 + dataBytes + dataBytes % 2)
            joined += try RecordingReadBack(part).samples[0]
        }
        #expect(joined == src)
    }

    @Test func refusesExistingFileAndBadArguments() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let url = tmp.file("exists.wav")
        try Data([1, 2, 3]).write(to: url)
        #expect(throws: RecordingFileError.fileExists(path: url.path)) {
            _ = try WAVFileWriter(url: url, format: .wav24, channelCount: 1, sampleRate: 48_000)
        }
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
        #expect(throws: RecordingFileError.unsupportedChannelCount(3)) {
            _ = try WAVFileWriter(url: tmp.file("a.wav"), format: .wav24, channelCount: 3, sampleRate: 48_000)
        }
        #expect(throws: RecordingFileError.self) {
            _ = try WAVFileWriter(url: tmp.file("b.wav"), format: .m4a, channelCount: 1, sampleRate: 48_000)
        }
        let w = try WAVFileWriter(url: tmp.file("c.wav"), format: .wav24, channelCount: 1, sampleRate: 48_000)
        try w.close()
        try w.close()
        #expect(throws: RecordingFileError.notWritable) { try w.append(interleaved: [0.1]) }
    }

    @Test func unwritableFolderThrows() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("MuzicBoxNoSuchFolder-\(UUID().uuidString)/x.wav")
        #expect(throws: RecordingFileError.openFailed(path: missing.path, errno: ENOENT)) {
            _ = try WAVFileWriter(url: missing, format: .wav24, channelCount: 1, sampleRate: 48_000)
        }
    }
}

@Suite("AAC writer")
struct AACWriterTests {
    private func rms(_ x: ArraySlice<Float>) -> Double {
        (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, x.count))).squareRoot()
    }

    /// Criterion 5: one second of a sine reads back with the right rate, channel count, duration
    /// (within encoder priming tolerance) and RMS (within 1 dB).
    @Test(arguments: [1, 2])
    func m4aRoundTrip(channels: Int) throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let url = tmp.file("sine.m4a")
        let rate = 48_000.0, n = 48_000
        let sine = (0..<n).map { Float(0.5 * sin(2 * Double.pi * 1_000 * Double($0) / rate)) }
        let w = try makeRecordingFileWriter(url: url, format: .m4a, channelCount: channels, sampleRate: rate)
        #expect(w is AACFileWriter)
        var at = 0
        while at < n {
            let step = min(512, n - at)
            try w.append(planar: Array(repeating: Array(sine[at..<at + step]), count: channels))
            at += step
        }
        try w.close()
        #expect(w.framesWritten == Int64(n))
        #expect(w.bytesWritten > 0)
        #expect(w.urls == [url])
        if let aac = w as? AACFileWriter {
            #expect(aac.bitRate == (channels == 2 ? 256_000 : 128_000))
        }

        let r = try RecordingReadBack(url)
        #expect(r.sampleRate == rate)
        #expect(r.channels == channels)
        #expect(abs(r.length - Int64(n)) <= 2_112)
        let mid = Int(r.length) / 4..<Int(r.length) * 3 / 4
        let want = rms(sine[mid])
        for c in 0..<channels {
            let got = rms(r.samples[c][mid])
            #expect(abs(20 * log10(got / want)) < 1.0)
        }
    }

    @Test func m4aRefusesExistingFile() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let url = tmp.file("x.m4a")
        try Data([9]).write(to: url)
        #expect(throws: RecordingFileError.fileExists(path: url.path)) {
            _ = try AACFileWriter(url: url, channelCount: 2, sampleRate: 48_000)
        }
        #expect(try Data(contentsOf: url) == Data([9]))
        #expect(throws: RecordingFileError.invalidSampleRate(96_000)) {
            _ = try AACFileWriter(url: tmp.file("y.m4a"), channelCount: 2, sampleRate: 96_000)
        }
        #expect(AACFileWriter.supports(sampleRate: 44_100) && !AACFileWriter.supports(sampleRate: 88_200))
        #expect(!FileManager.default.fileExists(atPath: tmp.file("y.m4a").path))
    }
}
