import AVFoundation
import CMuzicBoxDSP
import Foundation
import Testing

private func maxAbs(_ x: [Float]) -> Float { x.map { abs($0) }.max() ?? 0 }
private func maxDiff(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).map { abs($0 - $1) }.max() ?? .infinity }

/// The recorder's tap points: strips (raw / processed) in mb_mixer_process, MIX in mb_output_process,
/// and the cycle bracket in mb_io_render.
@Suite struct RecorderTapTests {
    static let frames = 128

    /// Capture: channel 0 feeds the mono strip 1, channels 1–2 feed the stereo strip 2. Each block
    /// holds whole periods, so every block is the same signal.
    static func capture() -> TestCapture {
        let cap = TestCapture(channels: 3, frames: frames)
        cap.fill(0) { 0.30 * sin(2 * Float.pi * 3 * Float($0) / Float(frames)) }
        cap.fill(1) { 0.20 * sin(2 * Float.pi * 5 * Float($0) / Float(frames)) }
        cap.fill(2) { -0.25 * sin(2 * Float.pi * 2 * Float($0) / Float(frames)) }
        return cap
    }

    static func input(_ cap: TestCapture, _ channel: Int) -> [Float] {
        Array(UnsafeBufferPointer(start: cap.data[channel], count: cap.frames))
    }

    /// A mixer with strip 1 = mono (capture 0) and strip 2 = stereo (capture 1–2), both with the HPF
    /// and the compressor on so "processed" differs from "raw".
    static func mixer(_ configure: @escaping (TestMixer) -> Void = { _ in }) -> TestMixer {
        TestMixer(frames: UInt32(frames)) { t in
            #expect(mb_mixer_set_source(t.m, 0, 0, 1))
            #expect(mb_mixer_set_source(t.m, 1, 1, 2))
            for i: Int32 in 0..<2 {
                mb_strip_set_hpf(t.strip(i), true, 200)
                mb_strip_set_comp(t.strip(i), true, -30, 4, 6, 5, 100, 0)
            }
            configure(t)
        }
    }

    /// Runs `blocks` IO cycles (begin → mixer → commit), consuming each one, and returns the last
    /// cycle's frames of ring channels 0 … 3.
    static func stems(_ mixer: TestMixer, _ rec: TestRecorder, _ cap: TestCapture, blocks: Int = 60) -> [[Float]] {
        mb_mixer_set_recorder(mixer.m, rec.r)
        for _ in 0..<blocks {
            mb_rec_advance(rec.r, mb_rec_available(rec.r))
            mb_rec_begin(rec.r, mixer.frames)
            mixer.process(cap)
            mb_rec_commit(rec.r, true)
        }
        return (0..<4).map { rec.read(UInt32($0), mixer.frames) }
    }

    @Test func processedStemIgnoresFaderMuteAndPan() {
        let cap = Self.capture()

        // A: neutral strips. B: faders down, muted, panned hard left, off MAIN.
        let recA = TestRecorder(capacity: 1024), recB = TestRecorder(capacity: 1024)
        recA.start([0, 1, 2, 3], tap: TestRecorder.processed)
        recB.start([0, 1, 2, 3], tap: TestRecorder.processed)
        let a = Self.mixer()
        let b = Self.mixer { t in
            for i: Int32 in 0..<2 {
                mb_strip_set_fader(t.strip(i), -20, true)
                mb_strip_set_balance(t.strip(i), -1)
                mb_strip_set_main(t.strip(i), false)
            }
        }
        let stemsA = Self.stems(a, recA, cap), stemsB = Self.stems(b, recB, cap)

        for c in [0, 2, 3] {
            #expect(stemsA[c].count == Self.frames)
            #expect(stemsA[c] == stemsB[c], "ring channel \(c) is the same with the fader down, muted and panned")
            #expect(maxAbs(stemsA[c]) > 0.01, "ring channel \(c) carries signal")
        }
        #expect(maxAbs(stemsA[1]) == 0 && maxAbs(stemsB[1]) == 0, "a mono strip leaves its right channel silent")
        // The mute and the fader did act on the buses; only the stem ignores them.
        #expect(maxAbs(a.bus(MBBusMain, 0)) > 0.01)
        #expect(maxAbs(b.bus(MBBusMain, 0)) < 1e-5 && maxAbs(b.bus(MBBusMain, 1)) < 1e-5)
        // "Processed" is after the kernels: the compressor has changed the signal.
        #expect(maxDiff(stemsA[0], Self.input(cap, 0)) > 0.01)
        #expect(mb_rec_tap_mismatches(recA.r) == 0 && mb_rec_dropped_cycles(recA.r) == 0)
    }

    @Test func rawStemEqualsInputTimesTrim() {
        let cap = Self.capture()
        let rec = TestRecorder(capacity: 1024)
        rec.start([0, 2, 3], tap: TestRecorder.raw)
        let m = Self.mixer { t in
            mb_strip_set_trim(t.strip(0), 6)
            mb_strip_set_trim(t.strip(1), -12)
            mb_strip_set_invert(t.strip(1), true)
            // None of these may reach a raw stem.
            mb_strip_set_fader(t.strip(0), -30, true)
            mb_strip_set_balance(t.strip(1), 1)
        }
        let stems = Self.stems(m, rec, cap)
        let up = Float(pow(10.0, 6.0 / 20.0)), down = -Float(pow(10.0, -12.0 / 20.0))

        #expect(maxDiff(stems[0], Self.input(cap, 0).map { $0 * up }) < 1e-5, "mono: input × trim")
        #expect(maxDiff(stems[2], Self.input(cap, 1).map { $0 * down }) < 1e-5, "left: input × trim × polarity")
        #expect(maxDiff(stems[3], Self.input(cap, 2).map { $0 * down }) < 1e-5, "right: input × trim × polarity")
        #expect(maxAbs(stems[0]) > 0.5, "+6 dB of 0.30")
        #expect(mb_rec_unwritten_cycles(rec.r) == 0, "every armed channel was written in every cycle")
        #expect(mb_rec_tap_mismatches(rec.r) == 0)
    }

    @Test func withoutAnOpenCycleTheMixerRecordsNothing() {
        let cap = Self.capture()
        let rec = TestRecorder(capacity: 1024)
        rec.fillStorage(-7)
        #expect(mb_rec_arm(rec.r, TestRecorder.mask([0, 2, 3]), TestRecorder.processed))
        let idle = Self.mixer(), plain = Self.mixer()
        mb_mixer_set_recorder(idle.m, rec.r)
        // Recorder attached but idle, with and without the cycle bracket.
        for _ in 0..<10 {
            idle.process(cap)
            mb_rec_begin(rec.r, idle.frames)
            idle.process(cap)
            mb_rec_commit(rec.r, true)
            plain.process(cap)
            plain.process(cap)
        }
        #expect(rec.storageCount(of: -7) == Int(MB_REC_CHANNELS) * 1024, "the ring is untouched")
        #expect(mb_rec_write_pos(rec.r) == 0)
        // The mix is the same as without any recorder.
        #expect(idle.bus(MBBusMain, 0) == plain.bus(MBBusMain, 0))
        #expect(idle.bus(MBBusMain, 1) == plain.bus(MBBusMain, 1))

        // Recording does not change the mix either.
        #expect(mb_rec_start(rec.r))
        for _ in 0..<10 {
            mb_rec_advance(rec.r, mb_rec_available(rec.r))
            mb_rec_begin(rec.r, idle.frames)
            idle.process(cap)
            mb_rec_commit(rec.r, true)
            plain.process(cap)
        }
        #expect(idle.bus(MBBusMain, 0) == plain.bus(MBBusMain, 0))
        #expect(mb_rec_write_pos(rec.r) == UInt64(10 * Self.frames))
    }

    @Test func mixTapIgnoresMasterVolumeAndMute() {
        let n = StageKernelTests.frames
        let s = UnsafeMutablePointer<MBOutputStage>.allocate(capacity: 1)
        defer { mb_output_deallocate(s); s.deallocate() }
        mb_output_init(s)
        let rec = TestRecorder(capacity: 1024)
        mb_output_set_recorder(s, rec.r)
        #expect(mb_output_allocate(s, 2, 2, 4096, StageKernelTests.rate))
        rec.start([16, 17])

        let input = StageKernelTests.buffer(channels: 2) { c, i in (c == 0 ? 0.5 : -0.25) * sin(Float(i) * 0.05) }
        let left = Array(UnsafeBufferPointer(start: input.floatChannelData![0], count: Int(n)))
        let right = Array(UnsafeBufferPointer(start: input.floatChannelData![1], count: Int(n)))
        #expect(maxAbs(left) > 0.4)

        // The stage starts muted at −30 dB; then unmuted at 0 dB; then −12 dB.
        let settings: [(Float, Bool)] = [(-30, true), (0, false), (-12, false)]
        var outPeaks: [Float] = []
        for (db, muted) in settings {
            mb_output_set_volume_db(s, db)
            mb_output_set_muted(s, muted)
            var peak: Float = 0
            for _ in 0..<40 {
                mb_rec_advance(rec.r, mb_rec_available(rec.r))
                mb_rec_begin(rec.r, n)
                let out = StageKernelTests.runOutput(s, input: input)
                mb_rec_commit(rec.r, true)
                peak = maxAbs(Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(n))))
                #expect(mb_rec_available(rec.r) == n)
            }
            outPeaks.append(peak)
            #expect(rec.read(16, n) == left, "MIX left is the stage input at \(db) dB, muted \(muted)")
            #expect(rec.read(17, n) == right, "MIX right is the stage input at \(db) dB, muted \(muted)")
        }
        // The speakers did follow mute and volume.
        #expect(outPeaks[0] == 0, "muted output is silent")
        #expect(abs(outPeaks[1] - maxAbs(left)) < 1e-3, "0 dB output = input")
        #expect(abs(outPeaks[2] - maxAbs(left) * Float(pow(10.0, -12.0 / 20.0))) < 1e-3, "−12 dB output")
        #expect(mb_rec_unwritten_cycles(rec.r) == 0 && mb_rec_tap_mismatches(rec.r) == 0)

        // Outside a recorder cycle the stage records nothing.
        let before = mb_rec_write_pos(rec.r)
        _ = StageKernelTests.runOutput(s, input: input)
        #expect(mb_rec_write_pos(rec.r) == before)
    }

    /// mb_io_render brackets every cycle: strips are recorded, a MIX that no output stage feeds is
    /// zero-filled, an overrun drops whole cycles without disturbing the audio, a cycle that only
    /// outputs silence still records silence, and a stop is acknowledged by the next cycle.
    @Test func ioCycleBracketsTheTaps() throws {
        let frames: UInt32 = 256
        let io = UnsafeMutablePointer<MBIO>.allocate(capacity: 1)
        mb_io_init(io)
        let mixer = UnsafeMutablePointer<MBMixer>.allocate(capacity: 1)
        mb_mixer_init(mixer)
        let rec = TestRecorder(capacity: 4096)
        defer {
            mb_io_unbind_engine(io)
            mb_io_deallocate(io)
            io.deallocate()
            mb_mixer_deallocate(mixer)
            mixer.deallocate()
        }
        // Strip 3 = capture 2–3 (stereo), neutral.
        #expect(mb_mixer_set_source(mixer, 2, 2, 2))
        #expect(mb_mixer_allocate(mixer, 4096, 48_000))
        #expect(mb_io_allocate(io, 4, false, 0, 1, 0, 0, 4096, 48_000))
        #expect(mb_io_set_mixer(io, mixer))
        mb_mixer_set_recorder(mixer, rec.r)
        mb_io_set_recorder(io, rec.r)
        var cap = [Float](repeating: 0, count: 4 * Int(frames))
        for i in 0..<Int(frames) {
            cap[2 * Int(frames) + i] = 0.25
            cap[3 * Int(frames) + i] = -0.125
        }
        #expect(mb_io_test_inject_capture(io, cap, 4, frames))

        let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.realtime, format: stereo, maximumFrameCount: 4096)
        #expect(mb_io_bind_engine(io, engine, stereo))
        engine.connect(engine.inputNode, to: engine.mainMixerNode, format: stereo)
        engine.prepare()
        try engine.start()
        defer { engine.stop() }

        let out = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: frames)!
        out.frameLength = frames
        var flags = AudioUnitRenderActionFlags()
        var ts = AudioTimeStamp()
        ts.mFlags = .sampleTimeValid
        var cycle = 0
        func render() {
            ts.mSampleTime = Double(cycle) * Double(frames)
            cycle += 1
            _ = mb_io_render(io, &flags, &ts, 0, frames, out.mutableAudioBufferList)
        }

        // Idle recorder: cycles run, nothing is recorded.
        for _ in 0..<4 { render() }
        #expect(mb_rec_write_pos(rec.r) == 0)

        // Strip 3 (ring channels 4, 5) and MIX (16, 17). No output stage feeds MIX in this graph.
        let left = mb_rec_strip_channel(2, 0), right = mb_rec_strip_channel(2, 1)
        rec.start([left, right, mb_rec_mix_channel(0), mb_rec_mix_channel(1)])
        for _ in 0..<40 {
            mb_rec_advance(rec.r, mb_rec_available(rec.r))
            render()
            #expect(mb_rec_available(rec.r) == frames, "one IO cycle publishes exactly its frames")
        }
        #expect(mb_io_render_errors(io) == 0)
        #expect(mb_rec_write_pos(rec.r) == UInt64(40 * frames))
        #expect(maxDiff(rec.read(left, frames), [Float](repeating: 0.25, count: Int(frames))) < 1e-4)
        #expect(maxDiff(rec.read(right, frames), [Float](repeating: -0.125, count: Int(frames))) < 1e-4)
        #expect(rec.read(mb_rec_mix_channel(0), frames) == [Float](repeating: 0, count: Int(frames)))
        #expect(rec.read(mb_rec_mix_channel(1), frames) == [Float](repeating: 0, count: Int(frames)))
        #expect(mb_rec_unwritten_cycles(rec.r) == 40, "the missing MIX tap is counted, not silent")
        #expect(mb_rec_dropped_cycles(rec.r) == 0 && mb_rec_tap_mismatches(rec.r) == 0)

        // The consumer stalls: 16 cycles fill the ring, the 17th is dropped. Audio keeps playing.
        mb_rec_advance(rec.r, mb_rec_available(rec.r))
        let base = mb_rec_write_pos(rec.r)
        for _ in 0..<17 { render() }
        #expect(mb_rec_available(rec.r) == 4096)
        #expect(mb_rec_dropped_cycles(rec.r) == 1 && mb_rec_dropped_frames(rec.r) == UInt64(frames))
        let gap = rec.popGap()
        #expect(gap?.position == base + 4096 && gap?.length == UInt64(frames))
        #expect(abs(out.floatChannelData![0][Int(frames) - 1] - 0.25) < 1e-4, "the dropped cycle still plays")
        #expect(mb_rec_unwritten_cycles(rec.r) == 56)

        // Engine unbound: the cycle outputs silence and records silence (not counted as unwritten).
        mb_rec_advance(rec.r, mb_rec_available(rec.r))
        mb_io_unbind_engine(io)
        render()
        #expect(mb_rec_available(rec.r) == frames)
        #expect(rec.read(left, frames) == [Float](repeating: 0, count: Int(frames)))
        #expect(mb_rec_unwritten_cycles(rec.r) == 56)

        // Stop: acknowledged by the next cycle, which records nothing.
        let end = mb_rec_write_pos(rec.r)
        #expect(mb_rec_stop(rec.r))
        #expect(mb_rec_state(rec.r) == TestRecorder.stopping)
        render()
        #expect(mb_rec_state(rec.r) == TestRecorder.idle)
        render()
        #expect(mb_rec_write_pos(rec.r) == end)
    }
}
