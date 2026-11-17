import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

final class FakeRecordingClock {
    var date = Date(timeIntervalSince1970: 1_763_000_000)
    var uptime: TimeInterval = 100
    var clock: RecordingClock { RecordingClock(now: { self.date }, uptime: { self.uptime }) }
}

final class FakeRecordingFileSystem: RecordingFileSystem {
    var freeBytes: Int64? = 50_000_000_000
    var directoryPresent = true
    var failWriterNumber: Int?
    var prepareError: RecordingError?
    private var writersMade = 0

    func prepareDirectory(_ url: URL) -> RecordingError? { prepareError }
    func directoryExists(_ url: URL) -> Bool { directoryPresent }
    func availableBytes(at url: URL) -> Int64? { freeBytes }
    func takeURLs(directory: URL, date: Date, stems: [String], format: RecordingFormat) -> [URL] {
        RecordingNaming.takeURLs(directory: directory, date: date, stems: stems, format: format)
    }
    func makeWriter(url: URL, format: RecordingFormat, channelCount: Int, sampleRate: Double) throws -> RecordingFileWriter {
        writersMade += 1
        if writersMade == failWriterNumber { throw RecordingFileError.openFailed(path: url.path, errno: EACCES) }
        return try makeRecordingFileWriter(url: url, format: format, channelCount: channelCount, sampleRate: sampleRate)
    }
    func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}

private let names = ["Mic/Vocal: 1", "Nhạc", "", "", "", "", "", ""]

private func context(rate: Double = 48_000, widths: [Int] = [1, 2, 0, 0, 0, 0, 0, 0], mixTrim: Int = 0) -> RecordingEngineContext {
    RecordingEngineContext(sampleRate: rate, bufferFrames: 32, channelWidths: widths, channelNames: names, mixLatencyFrames: mixTrim)
}

/// One IO cycle on the test thread: every listed ring channel gets `frames` samples of its value.
private func cycle(_ r: UnsafeMutablePointer<MBRecorder>, _ frames: Int, _ values: [UInt32: Float]) {
    mb_rec_begin(r, UInt32(frames))
    for (channel, value) in values {
        let samples = [Float](repeating: value, count: frames)
        samples.withUnsafeBufferPointer { mb_rec_write(r, channel, $0.baseAddress, UInt32(frames)) }
    }
    mb_rec_commit(r, true)
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
private func makeController(_ tmp: RecordingTempFolder, fs: FakeRecordingFileSystem, clock: FakeRecordingClock,
                            sources: [RecordingSource], format: RecordingFormat = .wavFloat32) -> RecordingController {
    RecordingController(settings: RecordingSettings(sources: sources, format: format, destination: tmp.url),
                        fileSystem: fs, clock: clock.clock, ringCapacity: 64, usesTimer: false)
}

@Suite("Recording plan")
struct RecordingPlanTests {
    @Test func ringSlotsForMonoStereoAndMix() {
        let plan = RecordingPlan(sources: [.channel(1), .mix, .channel(0), .channel(2)], channelWidths: [1, 2, 0, 0, 0, 0, 0, 0],
                                 channelNames: names, mixTrimFrames: 64)
        #expect(plan.stems.map(\.source) == [.mix, .channel(0), .channel(1)])
        #expect(plan.stems.map(\.ringChannels) == [[16, 17], [0], [2, 3]])
        #expect(plan.stems.map(\.trimFrames) == [64, 0, 0])
        #expect(plan.skipped == [.channel(2)])
        #expect(plan.armedMask == (1 << 16 | 1 << 17 | 1 << 0 | 1 << 2 | 1 << 3))
    }

    @Test func wideStripsAreClampedToStereo() {
        let plan = RecordingPlan(sources: [.channel(7)], channelWidths: [0, 0, 0, 0, 0, 0, 0, 6], channelNames: [], mixTrimFrames: 0)
        #expect(plan.stems.map(\.ringChannels) == [[14, 15]])
        #expect(plan.stems.map(\.name) == ["CH8"])
    }

    @Test func sourceKeysAndSettingsStoreRoundTrip() throws {
        #expect(RecordingSource.list("mix, ch2,ch1") == [.mix, .channel(0), .channel(1)])
        #expect(RecordingSource.list("mix,ch9") == nil)
        #expect(RecordingFormat(cliName: "wavf32") == .wavFloat32)
        let suite = "MuzicBoxRecordingTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecordingSettingsStore(defaults: defaults)
        #expect(store.load() == RecordingSettings())
        let s = RecordingSettings(sources: [.channel(3), .mix], tap: .raw, format: .m4a,
                                  destination: URL(fileURLWithPath: "/tmp/rec", isDirectory: true))
        store.save(s)
        #expect(defaults.string(forKey: "rec.destination") == "/tmp/rec")
        #expect(store.load() == s)
    }
}

@MainActor
@Suite("Recording session")
struct RecordingSessionTests {
    @Test func gapEventsPadEveryStemWithExactlyThatMuchSilence() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let fs = FakeRecordingFileSystem(), clock = FakeRecordingClock()
        let c = makeController(tmp, fs: fs, clock: clock, sources: [.mix, .channel(0)])
        c.engineDidStart(context())
        #expect(c.start() == nil)
        let r = c.session.recorder
        let values: [UInt32: Float] = [0: 0.25, 16: 0.125, 17: 0.375]
        cycle(r, 32, values)
        cycle(r, 32, values)
        cycle(r, 32, values)          // ring full: dropped, gap {64, 32}
        #expect(mb_rec_dropped_frames(r) == 32)
        c.session.pump()
        let after: [UInt32: Float] = [0: 0.5, 16: 0.5, 17: 0.5]
        cycle(r, 32, after)
        c.cancelAutoRestart("test")
        c.engineDidStopIO()

        let take = try #require(c.lastTakes.first)
        #expect(take.error == nil)
        #expect(take.progress.frames == 128)
        #expect(take.progress.droppedFrames == 32)
        func expected(_ v: Float) -> [Float] { Array(repeating: v, count: 64) + Array(repeating: 0, count: 32) + Array(repeating: 0.5, count: 32) }
        let mix = try RecordingReadBack(take.files[0])
        let ch1 = try RecordingReadBack(take.files[1])
        #expect(mix.samples == [expected(0.125), expected(0.375)])
        #expect(ch1.samples == [expected(0.25)])
        #expect(c.state == .idle)
    }

    @Test func mixIsTrimmedByTheLimiterLatencyAndPaddedToEqualLength() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let c = makeController(tmp, fs: FakeRecordingFileSystem(), clock: FakeRecordingClock(), sources: [.mix, .channel(0)])
        c.engineDidStart(context(mixTrim: 10))
        #expect(c.start() == nil)
        let r = c.session.recorder
        let ramp = (0..<32).map { Float($0) / 64 }
        mb_rec_begin(r, 32)
        for ch: UInt32 in [0, 16, 17] { ramp.withUnsafeBufferPointer { mb_rec_write(r, ch, $0.baseAddress, 32) } }
        mb_rec_commit(r, true)
        c.engineDidStopIO()

        let take = try #require(c.lastTakes.first)
        let mix = try RecordingReadBack(take.files[0])
        let ch1 = try RecordingReadBack(take.files[1])
        #expect(ch1.samples == [ramp])
        let shifted = Array(ramp.dropFirst(10)) + Array(repeating: 0, count: 10)
        #expect(mix.samples == [shifted, shifted])
    }

    @Test func lowDiskStopsTheTakeWithAnError() async throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let fs = FakeRecordingFileSystem(), clock = FakeRecordingClock()
        let c = makeController(tmp, fs: fs, clock: clock, sources: [.mix])
        c.engineDidStart(context())
        #expect(c.start() == nil)
        let r = c.session.recorder
        cycle(r, 32, [16: 0.1, 17: 0.1])
        c.session.pump()
        #expect(mb_rec_state(r) == Int32(MBRecActive.rawValue))

        fs.freeBytes = 100_000_000
        clock.uptime += RecordingSession.diskCheckSeconds
        c.session.pump()
        #expect(mb_rec_state(r) == Int32(MBRecStopping.rawValue))
        mb_rec_begin(r, 32)           // the IO thread acknowledges the stop
        c.session.pump()
        await waitUntil { c.state != .recording && c.state != .finalizing }

        #expect(c.state == .failed(.diskLow(freeBytes: 100_000_000)))
        #expect(c.lastError?.userMessage == "Ổ đĩa sắp đầy — đã dừng ghi.")
        #expect(!c.wantsRecording)
        let take = try #require(c.lastTakes.first)
        #expect(take.error == .diskLow(freeBytes: 100_000_000))
        #expect(try RecordingReadBack(take.files[0]).length == 32)
    }

    @Test func lowDiskRefusesToStart() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let fs = FakeRecordingFileSystem()
        fs.freeBytes = DiskSpace.minimumFreeBytes - 1
        let c = makeController(tmp, fs: fs, clock: FakeRecordingClock(), sources: [.mix])
        c.engineDidStart(context())
        #expect(c.start() == .diskLow(freeBytes: DiskSpace.minimumFreeBytes - 1))
        #expect(try FileManager.default.contentsOfDirectory(atPath: tmp.url.path).isEmpty)
    }

    @Test func engineRestartStartsANewTakeWithANewTimestamp() async throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let clock = FakeRecordingClock()
        let c = makeController(tmp, fs: FakeRecordingFileSystem(), clock: clock, sources: [.mix])
        c.engineDidStart(context())
        #expect(c.state == .idle)
        #expect(c.start() == nil)
        let first = try #require(c.currentTake)

        c.engineDidStopIO()
        #expect(c.state == .waitingForEngine)
        #expect(c.isLocked && c.wantsRecording)
        clock.date += 3
        c.engineDidStart(context(rate: 44_100))
        let second = try #require(c.currentTake)
        #expect(c.state == .recording)
        #expect(second.id != first.id)
        #expect(second.sampleRate == 44_100)
        #expect(second.files[0].lastPathComponent.hasPrefix(RecordingNaming.prefix(for: clock.date)))
        #expect(second.files[0] != first.files[0])
        #expect(c.lastTakes.map(\.id) == [first.id])

        c.cancelAutoRestart("engine STOP")
        c.engineDidStopIO()
        #expect(c.state == .idle)
        c.engineDidStart(context())
        #expect(c.state == .idle && c.currentTake == nil)
        #expect(c.lastTakes.map(\.id) == [second.id, first.id])
    }

    @Test func stopWhileWaitingForTheEngineEndsRecording() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let c = makeController(tmp, fs: FakeRecordingFileSystem(), clock: FakeRecordingClock(), sources: [.mix])
        c.engineDidStart(context())
        #expect(c.start() == nil)
        c.engineDidStopIO()
        c.stop()
        #expect(c.state == .idle && !c.wantsRecording)
        c.engineDidStart(context())
        #expect(c.currentTake == nil)
    }

    @Test func autoTakeThatCannotStartBecomesAnError() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let c = makeController(tmp, fs: FakeRecordingFileSystem(), clock: FakeRecordingClock(), sources: [.mix], format: .m4a)
        c.engineDidStart(context())
        #expect(c.start() == nil)
        c.engineDidStopIO()
        c.engineDidStart(context(rate: 96_000))
        #expect(c.state == .failed(.unsupportedSampleRate(96_000)))
        #expect(!c.wantsRecording)
    }

    @Test func recNeverStartsWithoutARunningEngine() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let c = makeController(tmp, fs: FakeRecordingFileSystem(), clock: FakeRecordingClock(), sources: [.mix])
        #expect(!c.canStart)
        #expect(c.start() == .engineNotRunning)
        #expect(c.lastError?.userMessage == "Hãy bấm START trước khi ghi âm.")
    }

    @Test func fileNamesGoThroughRecordingNaming() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let clock = FakeRecordingClock()
        let c = makeController(tmp, fs: FakeRecordingFileSystem(), clock: clock, sources: [.mix, .channel(0), .channel(1)],
                               format: .wav24)
        c.engineDidStart(context())
        #expect(c.start() == nil)
        let take = try #require(c.currentTake)
        let prefix = RecordingNaming.prefix(for: clock.date)
        let expected = [RecordingNaming.mixStem, RecordingNaming.channelStem(number: 1, name: names[0]),
                        RecordingNaming.channelStem(number: 2, name: names[1])]
            .map { RecordingNaming.fileName(prefix: prefix, stem: $0, format: .wav24) }
        #expect(take.files.map(\.lastPathComponent) == expected)
        #expect(!expected[1].contains("/") && !expected[1].contains(":"))
        c.engineDidStopIO()
    }

    @Test func aFailedWriterRemovesTheFilesAlreadyCreated() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let fs = FakeRecordingFileSystem()
        fs.failWriterNumber = 2
        let c = makeController(tmp, fs: fs, clock: FakeRecordingClock(), sources: [.mix, .channel(0)])
        c.engineDidStart(context())
        let error = c.start()
        if case .file(.openFailed(_, let code))? = error { #expect(code == EACCES) } else { Issue.record("unexpected \(String(describing: error))") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: tmp.url.path).isEmpty)
        #expect(mb_rec_state(c.session.recorder) == Int32(MBRecIdle.rawValue))
    }

    @Test func destinationErrorsAreReported() throws {
        let tmp = try RecordingTempFolder()
        defer { tmp.cleanup() }
        let fs = FakeRecordingFileSystem()
        fs.prepareError = .destinationNotWritable(path: "/x", errno: EPERM)
        let c = makeController(tmp, fs: fs, clock: FakeRecordingClock(), sources: [.mix])
        c.engineDidStart(context())
        #expect(c.start() == .destinationNotWritable(path: "/x", errno: EPERM))
        #expect(c.lastError?.userMessage.hasPrefix(RecordingFileError.openFailed(path: "/x", errno: EPERM).userMessage) == true)
        #expect(LocalRecordingFileSystem.volumeRoot(of: URL(fileURLWithPath: "/Volumes/Gone/rec")) == "/Volumes/Gone")
        let gone = URL(fileURLWithPath: "/Volumes/MuzicBoxNoSuchVolume-\(UUID().uuidString)/rec", isDirectory: true)
        #expect(LocalRecordingFileSystem().prepareDirectory(gone) == .destinationMissing(path: gone.path))
    }
}
