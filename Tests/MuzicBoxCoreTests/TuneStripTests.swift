import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

/// Autotune measured through a whole mixer strip (as the app runs it: 128-frame blocks, MAIN bus out).
@Suite struct TuneStripTests {
    static let sr = 48_000.0

    /// Voice-like tone (5 harmonics) at `midi` + `offsetCents` with `vibratoCents` at 5.5 Hz for 3 s through
    /// strip 0 with the given tune settings; returns per-10 ms pitch (cents from the nearest semitone) of
    /// input and output over the last 2 s.
    static func run(hard: Bool, retuneMs: Float = 40, mask: Int32 = 0xFFF, amount: Float = 1, mix: Float = 1,
                    midi: Double = 57, offsetCents: Double = -30, vibratoCents: Double = 15) -> (input: [Double], output: [Double]) {
        let t = TestMixer(frames: 128) { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 1)
            mb_strip_set_fader(t.strip(0), 0, false)
            mb_strip_set_main(t.strip(0), true)
            mb_strip_set_tune(t.strip(0), true, 0, mask, retuneMs, amount, mix, hard)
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
            out += t.bus(MBBusMain, 0)
        }
        return (track(Array(inp.suffix(96_000))), track(Array(out.suffix(96_000))))
    }

    /// Pitch every 10 ms, measured at 24 kHz (pairs averaged) so 70–1000 Hz fits YIN's lag range.
    static func track(_ full: [Float]) -> [Double] {
        let x = stride(from: 0, to: full.count - 1, by: 2).map { 0.5 * (full[$0] + full[$0 + 1]) }
        var d = [Float](repeating: 0, count: Int(MB_TUNE_TAU_MAX) + 2)
        let need = Int(MB_TUNE_WIN) + Int(MB_TUNE_TAU_MAX) + 1
        var res: [Double] = []
        var i = 0
        while i + need <= x.count {
            let hz = x.withUnsafeBufferPointer { mb_yin($0.baseAddress! + i, sr / 2, 70, 1000, &d) }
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
        #expect(o.spread < 0.4 * i.spread, "vibrato flattened: \(o.spread) of \(i.spread)")
    }

    /// Low male voice (MIDI 41 ≈ 87 Hz, 45 ≈ 110 Hz) and a wide ±35 ¢ vibrato: hard tune still locks.
    @Test(arguments: [(41.0, -25.0, 15.0), (45.0, 20.0, 15.0), (57.0, -10.0, 35.0), (64.0, 25.0, 20.0)])
    func hardTuneLocksAcrossRange(_ c: (Double, Double, Double)) {
        let r = Self.run(hard: true, midi: c.0, offsetCents: c.1, vibratoCents: c.2)
        let i = Self.stats(r.input), o = Self.stats(r.output)
        print(String(format: "HARD midi %.0f in: mean %+.1f¢ spread %.1f¢ | out: mean %+.1f¢ spread %.1f¢ (n=%d)", c.0, i.mean, i.spread, o.mean, o.spread, r.output.count))
        #expect(r.output.count > 140, "pitch tracked")
        #expect(abs(o.mean) < 5 && o.spread < 0.4 * i.spread, "locked: \(o.mean) ± \(o.spread) of \(i.spread)")
    }

    @Test func normalTuneThroughStrip() {
        let r = Self.run(hard: false)
        let i = Self.stats(r.input), o = Self.stats(r.output)
        print(String(format: "NORMAL 40ms in: mean %+.1f¢ spread %.1f¢ | out: mean %+.1f¢ spread %.1f¢", i.mean, i.spread, o.mean, o.spread))
        #expect(abs(o.mean) < 5)
        #expect(o.spread < i.spread + 1.5, "normal mode keeps the vibrato, doesn't add wobble")
    }
}

/// Artifact probe: energy the shifter adds outside the voice's harmonics (dB below the signal), measured
/// as everything above 2.5 kHz on a 5-harmonic tone ≤ 1.1 kHz, plus correction jitter between hops.
@Suite struct TuneArtifactProbe {
    static func probe(hard: Bool, hz: Double, vibratoCents: Double, offsetCents: Double, noise: Float = 0, tone: Double = 0.2) -> (artifactDb: Double, jitterCents: Double, xfadesPerSec: Double, voicedPct: Double, meanAbsCorr: Double) {
        let s = UnsafeMutablePointer<MBTuneStage>.allocate(capacity: 1)
        defer { mb_tune_deallocate(s); s.deallocate() }
        mb_tune_init(s)
        mb_tune_set(s, true, 0, 0xFFF, 40, 1, 1, hard)
        _ = mb_tune_allocate(s, 1, 1, 4096, 48_000)
        let cap = TestCapture(channels: 1, frames: 128)
        let out = TestCapture(channels: 1, frames: 128)
        var phase = 0.0, time = 0.0, seed: UInt64 = 7
        var y: [Float] = []
        var corrs: [Float] = []
        var xf = 0, prevX: Float = -1, voiced = 0
        let blocks = 3 * 48_000 / 128
        for b in 0..<blocks {
            cap.fill(0) { _ in
                let f = hz * pow(2, (offsetCents + vibratoCents * sin(2 * .pi * 5.5 * time)) / 1200)
                phase += 2 * .pi * f / 48_000
                time += 1 / 48_000
                var v = 0.0
                for h in 1...5 { v += sin(Double(h) * phase) / Double(h) }
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let n = Float(Int64(bitPattern: seed) >> 11) / Float(1 << 52)
                return Float(tone * v) + noise * n
            }
            mb_tune_process(s, cap.list, out.abl.unsafeMutablePointer, 128)
            if b > blocks / 3 {
                y += UnsafeBufferPointer(start: out.data[0], count: 128)
                corrs.append(s.pointee.corr)
                if s.pointee.detectedHz > 0 { voiced += 1 }
                if s.pointee.xfade >= 0 && prevX < 0 { xf += 1 }
            }
            prevX = s.pointee.xfade
        }
        // One-pole-pair high-pass at 2.5 kHz (4 × first order) → energy ratio.
        var hp = y
        let a = Float(exp(-2 * Double.pi * 2500 / 48_000))
        for _ in 0..<4 {
            var px: Float = 0, py: Float = 0
            for i in hp.indices { let x = hp[i]; py = a * (py + x - px); px = x; hp[i] = py }
        }
        let e = y.reduce(0) { $0 + Double($1 * $1) }, eh = hp.reduce(0) { $0 + Double($1 * $1) }
        let d = zip(corrs, corrs.dropFirst()).map { Double(abs($1 - $0)) * 100 }
        let jitter = d.reduce(0, +) / Double(d.count)
        let mac = corrs.reduce(0) { $0 + Double(abs($1)) } / Double(corrs.count) * 100
        return (10 * log10(eh / e), jitter, Double(xf) / 2, 100 * Double(voiced) / Double(corrs.count), mac)
    }

    /// Breathy, quiet voice: hard tune must not turn pitch-estimate noise into a fast wobble (heard as a
    /// harsh buzz). Was 11 ¢ per 128-sample block before de-jittering.
    @Test func hardTuneDoesNotWobbleOnBreathyVoice() {
        let hard = Self.probe(hard: true, hz: 220, vibratoCents: 15, offsetCents: -30, noise: 0.05, tone: 0.05)
        let normal = Self.probe(hard: false, hz: 220, vibratoCents: 15, offsetCents: -30, noise: 0.05, tone: 0.05)
        #expect(hard.jitterCents < 5, "hard jitter \(hard.jitterCents) ¢/block")
        #expect(normal.jitterCents < 2, "normal jitter \(normal.jitterCents) ¢/block")
        // Noise alone is never taken for a pitch.
        #expect(Self.probe(hard: true, hz: 220, vibratoCents: 0, offsetCents: 0, noise: 0.03, tone: 0).voicedPct == 0)
    }

    @Test func report() {
        for (name, hard) in [("normal", false), ("HARD", true)] {
            for (hz, vib, off, n, tone) in [(220.0, 15.0, -30.0, Float(0), 0.2), (220.0, 15.0, -30.0, 0.05, 0.2), (220.0, 15.0, -30.0, 0.05, 0.05),
                                            (220.0, 0.0, 0.0, 0.03, 0.0), (220.0, 0.0, 0.0, 0.003, 0.0)] {
                let r = Self.probe(hard: hard, hz: hz, vibratoCents: vib, offsetCents: off, noise: n, tone: tone)
                print(String(format: "PROBE %-6@ tone %.2f noise %.3f → artifact %6.1f dB, jitter %5.2f ¢/blk, |corr| %5.1f ¢, voiced %3.0f%%, xfades %5.1f /s",
                             name as NSString, tone, n, r.artifactDb, r.jitterCents, r.meanAbsCorr, r.voicedPct, r.xfadesPerSec))
            }
        }
    }
}
