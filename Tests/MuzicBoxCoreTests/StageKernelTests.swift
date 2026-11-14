import AVFoundation
import CMuzicBoxDSP
import Testing

/// Exercises the C render kernels directly with synthetic buffers.
@Suite struct StageKernelTests {
    static let rate = 48_000.0
    static let frames: UInt32 = 480  // 10 ms

    static func buffer(channels: UInt32, fill: (Int, Int) -> Float) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        b.frameLength = frames
        for c in 0..<Int(channels) {
            for i in 0..<Int(frames) { b.floatChannelData![c][i] = fill(c, i) }
        }
        return b
    }

    static func runOutput(_ s: UnsafeMutablePointer<MBOutputStage>, input: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        let out = buffer(channels: 2) { _, _ in 0 }
        mb_output_process(s, input.audioBufferList, out.mutableAudioBufferList, frames, mb_now())
        return out
    }

    /// Runs past the 200 ms fade-in every (re)start begins with (21 × 10 ms).
    static func skipStartFade(_ s: UnsafeMutablePointer<MBOutputStage>) {
        let silence = buffer(channels: 2) { _, _ in 0 }
        for _ in 0..<21 { _ = runOutput(s, input: silence) }
    }

    @Test func restartFadesInOver200ms() {
        let s = UnsafeMutablePointer<MBOutputStage>.allocate(capacity: 1)
        defer { mb_output_deallocate(s); s.deallocate() }
        mb_output_init(s)
        mb_output_set_volume_db(s, 0)
        mb_output_set_muted(s, false)
        #expect(mb_output_allocate(s, 2, 2, 4096, Self.rate))   // a (re)start: allocate again
        let dc = Self.buffer(channels: 2) { _, _ in 0.5 }
        var levels: [Float] = []
        for _ in 0..<22 {
            let out = Self.runOutput(s, input: dc)
            levels.append(withExtendedLifetime(out) { out.floatChannelData![0][Int(Self.frames) - 1] })
        }
        #expect(levels[0] < 0.05, "starts near silence: \(levels[0])")
        #expect(abs(levels[9] - 0.25) < 0.02, "half way at 100 ms: \(levels[9])")
        #expect(abs(levels[21] - 0.5) < 0.001, "full level after 200 ms: \(levels[21])")
        #expect(zip(levels, levels.dropFirst()).allSatisfy { $0 <= $1 }, "never jumps down/up")
    }

    @Test func outputStartsMutedAndSilent() {
        let s = UnsafeMutablePointer<MBOutputStage>.allocate(capacity: 1)
        defer { mb_output_deallocate(s); s.deallocate() }
        mb_output_init(s)
        #expect(mb_output_allocate(s, 2, 2, 4096, Self.rate))
        let loud = Self.buffer(channels: 2) { _, i in sinf(Float(i) * 0.1) }
        let out = Self.runOutput(s, input: loud)
        let peak = (0..<Int(Self.frames)).map { abs(out.floatChannelData![0][$0]) }.max()!
        #expect(peak == 0, "app must start muted")
    }

    @Test func unmuteRampsUpAndMuteSilencesWithin5ms() {
        let s = UnsafeMutablePointer<MBOutputStage>.allocate(capacity: 1)
        defer { mb_output_deallocate(s); s.deallocate() }
        mb_output_init(s)
        mb_output_set_volume_db(s, 0)
        #expect(mb_output_allocate(s, 2, 2, 4096, Self.rate))
        let dc = Self.buffer(channels: 2) { _, _ in 0.5 }
        Self.skipStartFade(s)

        mb_output_set_muted(s, false)
        var out = Self.runOutput(s, input: dc)
        #expect(out.floatChannelData![0][0] < 0.01, "fade in, no click")
        #expect(abs(out.floatChannelData![0][Int(Self.frames) - 1] - 0.5) < 0.01)

        mb_output_set_muted(s, true)
        out = Self.runOutput(s, input: dc)
        // 5 ms = 240 frames at 48 kHz: silent from there on.
        #expect(out.floatChannelData![0][240] == 0)
        #expect(out.floatChannelData![1][Int(Self.frames) - 1] == 0)
    }

    @Test func outputClampsAboveFullScale() {
        let s = UnsafeMutablePointer<MBOutputStage>.allocate(capacity: 1)
        defer { mb_output_deallocate(s); s.deallocate() }
        mb_output_init(s)
        mb_output_set_volume_db(s, 0)
        mb_output_set_muted(s, false)
        #expect(mb_output_allocate(s, 2, 2, 4096, Self.rate))
        let hot = Self.buffer(channels: 2) { _, _ in 3.0 }
        Self.skipStartFade(s)
        _ = Self.runOutput(s, input: hot)
        let out = Self.runOutput(s, input: hot)
        let maxAbs = (0..<Int(Self.frames)).map { abs(out.floatChannelData![0][$0]) }.max()!
        #expect(maxAbs <= 1.0)
        #expect(mb_output_clips(s) > 0)
    }

    @Test func inputSelectsChannelAndAppliesGain() {
        let s = UnsafeMutablePointer<MBInputStage>.allocate(capacity: 1)
        defer { mb_input_deallocate(s); s.deallocate() }
        mb_input_init(s)
        #expect(mb_input_allocate(s, 2, 2, 4096, Self.rate))
        // Left = 0.1, right = 0.3
        let input = Self.buffer(channels: 2) { c, _ in c == 0 ? 0.1 : 0.3 }
        let out = Self.buffer(channels: 2) { _, _ in 0 }
        var ts = AudioTimeStamp()
        let last = Int(Self.frames) - 1

        mb_input_set_channel_mode(s, Int32(MBChannelRight.rawValue))
        mb_input_process(s, input.audioBufferList, out.mutableAudioBufferList, Self.frames, &ts)
        #expect(abs(out.floatChannelData![0][last] - 0.3) < 1e-4)
        #expect(abs(out.floatChannelData![1][last] - 0.3) < 1e-4, "mono to both outputs")

        mb_input_set_channel_mode(s, Int32(MBChannelMix.rawValue))
        mb_input_set_gain_db(s, 6.0206)  // ×2
        for _ in 0..<10 { mb_input_process(s, input.audioBufferList, out.mutableAudioBufferList, Self.frames, &ts) }
        #expect(abs(out.floatChannelData![0][last] - 0.4) < 1e-3)
        #expect(mb_input_peak(s) > 0.39)
    }
}
