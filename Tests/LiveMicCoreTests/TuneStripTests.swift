import CLiveMicDSP
import Foundation
import Testing
@testable import LiveMicCore

/// Autotune measured through a whole mixer strip (as the app runs it: 128-frame blocks, MAIN bus out).
@Suite struct TuneStripTests {
    static let sr = 48_000.0

    /// Voice-like tone (5 harmonics) at `midi` + `offsetCents` with `vibratoCents` at 5.5 Hz for 3 s through
    /// strip 0 with the given tune settings; returns per-10 ms pitch (cents from the nearest semitone) of
    /// input and output over the last 2 s.
    static func run(hard: Bool, retuneMs: Float = 40, mask: Int32 = 0xFFF, amount: Float = 1, mix: Float = 1,
                    midi: Double = 57, offsetCents: Double = -30, vibratoCents: Double = 15) -> (input: [Double], output: [Double]) {
        let t = TestMixer(frames: 128) { t in
            _ = lm_mixer_set_source(t.m, 0, 0, 1)
            lm_strip_set_fader(t.strip(0), 0, false)
            lm_strip_set_main(t.strip(0), true)
            lm_strip_set_tune(t.strip(0), true, 0, mask, retuneMs, amount, mix, hard)
        }
        let cap = TestCapture(channels: 1, frames: 128)
        var phase = 0.0, time = 0.0
        var inp: [Float] = [], out: [Float] = []
        for _ in 0..<(3 * 48_000 / 128) {
            cap.fill(0) { _ in
                let cents = offsetCents + vibratoCents * sin(2 * .pi * 5.5 * time)
                let hz = 440 * pow(2, (midi - 69 + cents / 100) / 12)
                phase += 2 * .pi * hz / sr
                time += 1 / sr
                var v = 0.0
                for h in 1...5 { v += sin(Double(h) * phase) / Double(h) }
                return Float(0.2 * v)
            }
            t.process(cap)
            inp += UnsafeBufferPointer(start: cap.data[0], count: 128)
            // Mono strip on MAIN is panned centre (−3 dB); pitch doesn't care.
            out += t.bus(LMBusMain, 0)
        }
        return (track(Array(inp.suffix(96_000))), track(Array(out.suffix(96_000))))
    }

    /// Pitch every 10 ms, measured at 24 kHz (pairs averaged) so 70–1000 Hz fits YIN's lag range.
    static func track(_ full: [Float]) -> [Double] {
        let x = stride(from: 0, to: full.count - 1, by: 2).map { 0.5 * (full[$0] + full[$0 + 1]) }
        var d = [Float](repeating: 0, count: Int(LM_TUNE_TAU_MAX) + 2)
        let need = Int(LM_TUNE_WIN) + Int(LM_TUNE_TAU_MAX) + 1
        var res: [Double] = []
        var i = 0
        while i + need <= x.count {
            let hz = x.withUnsafeBufferPointer { lm_yin($0.baseAddress! + i, sr / 2, 70, 1000, &d) }
            if hz > 0 {
                let m = 69 + 12 * log2(Double(hz) / 440)
                res.append((m - m.rounded()) * 100)
            }
            i += 240
        }
        return res
    }

    static func stats(_ c: [Double]) -> (mean: Double, spread: Double) {
        let mean = c.reduce(0, +) / Double(c.count)
        let spread = (c.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(c.count)).squareRoot()
        return (mean, spread)
    }

    @Test func hardTuneThroughStripSnapsAndFlattensVibrato() {
        let r = Self.run(hard: true)
        let i = Self.stats(r.input), o = Self.stats(r.output)
        print(String(format: "HARD in: mean %+.1f¢ spread %.1f¢ | out: mean %+.1f¢ spread %.1f¢ (n=%d)", i.mean, i.spread, o.mean, o.spread, r.output.count))
        #expect(abs(o.mean) < 5, "snapped to the semitone: \(o.mean)")
        #expect(o.spread < 4, "vibrato flattened: \(o.spread)")
    }

    /// Low male voice (MIDI 41 ≈ 87 Hz, 45 ≈ 110 Hz) and a wide ±35 ¢ vibrato: hard tune still locks.
    @Test(arguments: [(41.0, -25.0, 15.0), (45.0, 20.0, 15.0), (57.0, -10.0, 35.0), (64.0, 25.0, 20.0)])
    func hardTuneLocksAcrossRange(_ c: (Double, Double, Double)) {
        let r = Self.run(hard: true, midi: c.0, offsetCents: c.1, vibratoCents: c.2)
        let i = Self.stats(r.input), o = Self.stats(r.output)
        print(String(format: "HARD midi %.0f in: mean %+.1f¢ spread %.1f¢ | out: mean %+.1f¢ spread %.1f¢ (n=%d)", c.0, i.mean, i.spread, o.mean, o.spread, r.output.count))
        #expect(r.output.count > 140, "pitch tracked")
        #expect(abs(o.mean) < 5 && o.spread < 6, "locked: \(o.mean) ± \(o.spread)")
    }

    @Test func normalTuneThroughStrip() {
        let r = Self.run(hard: false)
        let i = Self.stats(r.input), o = Self.stats(r.output)
        print(String(format: "NORMAL 40ms in: mean %+.1f¢ spread %.1f¢ | out: mean %+.1f¢ spread %.1f¢", i.mean, i.spread, o.mean, o.spread))
        #expect(abs(o.mean) < 5)
        #expect(o.spread < i.spread + 1.5, "normal mode keeps the vibrato, doesn't add wobble")
    }
}
