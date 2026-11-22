import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

/// Capture buffer list owned by the test (non-interleaved, like the AUHAL's).
final class TestCapture {
    let channels: Int, frames: Int
    let data: [UnsafeMutablePointer<Float>]
    let abl: UnsafeMutableAudioBufferListPointer

    init(channels: Int, frames: Int) {
        self.channels = channels
        self.frames = frames
        data = (0..<channels).map { _ in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: frames)
            p.initialize(repeating: 0, count: frames)
            return p
        }
        abl = AudioBufferList.allocate(maximumBuffers: channels)
        for c in 0..<channels {
            abl[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: data[c])
        }
    }

    deinit {
        data.forEach { $0.deallocate() }
        free(abl.unsafeMutablePointer)
    }

    var list: UnsafePointer<AudioBufferList> { UnsafePointer(abl.unsafePointer) }

    func fill(_ c: Int, _ f: (Int) -> Float) { for i in 0..<frames { data[c][i] = f(i) } }
}

/// Owns an MBMixer for one test.
final class TestMixer {
    let m: UnsafeMutablePointer<MBMixer>
    let frames: UInt32

    init(frames: UInt32 = 128, configure: (TestMixer) -> Void = { _ in }) {
        self.frames = frames
        m = UnsafeMutablePointer<MBMixer>.allocate(capacity: 1)
        mb_mixer_init(m)
        configure(self)
        let ok = mb_mixer_allocate(m, 512, 48_000)
        precondition(ok)
    }

    deinit {
        mb_mixer_deallocate(m)
        m.deallocate()
    }

    func strip(_ i: Int32) -> UnsafeMutablePointer<MBStrip> { mb_mixer_strip(m, i)! }
    func process(_ cap: TestCapture) { mb_mixer_process(m, cap.list, frames) }
    func bus(_ b: MBBus, _ c: Int32 = 0) -> [Float] {
        let p = mb_mixer_bus(m, Int32(b.rawValue), c)!
        return Array(UnsafeBufferPointer(start: p, count: Int(frames)))
    }
    /// Runs `blocks` blocks (enough for 10 ms smoothing to settle to < 1e-6 by default).
    func settle(_ cap: TestCapture, blocks: Int = 60) { for _ in 0..<blocks { process(cap) } }
}

private func maxAbs(_ x: [Float]) -> Float { x.map { abs($0) }.max() ?? 0 }
private func maxDiff(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }

@Suite struct MixerCoreTests {
    static let sr = 48_000.0

    // MARK: PEQ

    /// Steady-state gain (dB) of `peq` at integer frequency `hz` (1 s window = whole periods).
    private func peqGainDb(_ e: UnsafeMutablePointer<MBPEQ>, hz: Int, sine: [Float]) -> Double {
        mb_peq_reset(e, Self.sr)
        var buf = sine
        let block = 512
        buf.withUnsafeMutableBufferPointer { p in
            var i = 0
            while i < p.count {
                let n = min(block, p.count - i)
                mb_peq_process(e, p.baseAddress! + i, nil, UInt32(n))
                i += n
            }
        }
        let start = 24_000, n = 48_000
        var re = 0.0, im = 0.0
        for i in 0..<n {
            let w = 2 * Double.pi * Double(hz) * Double(start + i) / Self.sr
            re += Double(buf[start + i]) * cos(w)
            im += Double(buf[start + i]) * sin(w)
        }
        let amp = 2 * (re * re + im * im).squareRoot() / Double(n)
        return 20 * log10(amp / 0.25)
    }

    @Test func peqMatchesResponseFormulas() {
        let freqs = [50, 100, 200, 500, 1000, 2000, 5000, 10_000, 16_000]
        let sines = freqs.map { hz in (0..<72_000).map { Float(0.25 * sin(2 * Double.pi * Double(hz) * Double($0) / Self.sr)) } }
        let bands: [(PEQ.BandType, MBPEQType, Float, Float, Float)] = [
            (.lowShelf, MBPEQLowShelf, 100, 12, 0.7), (.lowShelf, MBPEQLowShelf, 300, -9, 0.7),
            (.highShelf, MBPEQHighShelf, 8000, 9, 0.7), (.highShelf, MBPEQHighShelf, 3000, -12, 0.7),
            (.peak, MBPEQPeak, 1000, 12, 0.7), (.peak, MBPEQPeak, 250, -10, 4), (.peak, MBPEQPeak, 6000, 6, 2),
            (.peak, MBPEQPeak, 80, -15, 1.4),
            (.highPass, MBPEQHighPass, 80, 0, 0.7), (.highPass, MBPEQHighPass, 1000, 0, 3),
            (.lowPass, MBPEQLowPass, 5000, 0, 0.7), (.lowPass, MBPEQLowPass, 12_000, 0, 0.7),
        ]
        let e = UnsafeMutablePointer<MBPEQ>.allocate(capacity: 1)
        defer { e.deallocate() }
        var worst = 0.0, checked = 0
        for (type, ctype, f0, g, q) in bands {
            mb_peq_init(e)
            mb_peq_set_enabled(e, true)
            mb_peq_set_band(e, 0, true, Int32(ctype.rawValue), f0, g, q)
            for b in 1..<4 { mb_peq_set_band(e, Int32(b), false, Int32(MBPEQPeak.rawValue), 1000, 0, 1) }
            let band = PEQ.Band(type: type, frequency: f0, gainDb: g, q: q)
            for (fi, hz) in freqs.enumerated() {
                let expected = Response.bandDb(band, at: Double(hz), sampleRate: Self.sr)
                guard expected > -60 else { continue }   // deep stop band: below a meaningful dB comparison
                let measured = peqGainDb(e, hz: hz, sine: sines[fi])
                let err = abs(measured - expected)
                worst = max(worst, err)
                checked += 1
                #expect(err <= 0.1, "\(type) f0=\(f0) g=\(g) q=\(q) at \(hz) Hz: \(measured) vs \(expected)")
            }
        }
        #expect(checked > 90)
        print("PEQ vs Response: \(checked) points, worst error \(String(format: "%.4f", worst)) dB")
    }

    @Test func peqCoefsAreResponseCoefsAndFlatBandIsBypassed() {
        let r = Response.shelf(200, gainDb: 6, high: false, sr: Self.sr)
        let k = mb_peq_coefs(Int32(MBPEQLowShelf.rawValue), Self.sr, 200, 6, 0.7)
        #expect(abs(Double(k.b0) - r.b0 / r.a0) < 1e-6 && abs(Double(k.a1) - r.a1 / r.a0) < 1e-6)
        #expect(abs(Double(k.a2) - r.a2 / r.a0) < 1e-6 && abs(Double(k.b2) - r.b2 / r.a0) < 1e-6)

        let e = UnsafeMutablePointer<MBPEQ>.allocate(capacity: 1)
        defer { e.deallocate() }
        mb_peq_init(e)
        mb_peq_reset(e, Self.sr)
        mb_peq_set_enabled(e, true)   // default bands are all flat
        var x: [Float] = (0..<256).map { sinf(Float($0) * 0.3) }
        let ref = x
        x.withUnsafeMutableBufferPointer { mb_peq_process(e, $0.baseAddress, nil, 256) }
        #expect(x == ref, "flat bands are skipped (bit-exact)")
    }

    // MARK: Unity, pan, balance

    @Test func unityStereoAndMonoStrips() {
        let stereo = TestMixer { t in _ = mb_mixer_set_source(t.m, 0, 2, 2) }
        let cap = TestCapture(channels: 4, frames: 512)
        cap.fill(2) { sinf(Float($0) * 0.05) * 0.7 }
        cap.fill(3) { cosf(Float($0) * 0.031) * 0.4 }
        stereo.process(cap)
        let l = stereo.bus(MBBusMain, 0), r = stereo.bus(MBBusMain, 1)
        #expect(maxDiff(l, Array(UnsafeBufferPointer(start: cap.data[2], count: 128))) <= 1e-6)
        #expect(maxDiff(r, Array(UnsafeBufferPointer(start: cap.data[3], count: 128))) <= 1e-6)
        #expect(maxAbs(stereo.bus(MBBusMon, 0)) == 0 && maxAbs(stereo.bus(MBBusSub)) == 0
                && maxAbs(stereo.bus(MBBusReverb, 1)) == 0 && maxAbs(stereo.bus(MBBusEcho, 1)) == 0)

        let mono = TestMixer { t in _ = mb_mixer_set_source(t.m, 3, 2, 1) }
        mono.process(cap)
        let x = (0..<128).map { cap.data[2][$0] }
        let expected = x.map { $0 * Float(0.5.squareRoot()) }
        #expect(maxDiff(mono.bus(MBBusMain, 0), expected) <= 1e-6)
        #expect(maxDiff(mono.bus(MBBusMain, 1), expected) <= 1e-6)
        #expect(mb_strip_in_peak(mono.strip(3)) > 0 && mb_strip_out_peak(mono.strip(3)) > 0)
    }

    @Test func panAndBalanceLaws() {
        let cap = TestCapture(channels: 2, frames: 512)
        cap.fill(0) { _ in 0.5 }
        cap.fill(1) { _ in 0.25 }
        func run(channels: UInt32, balance: Float) -> (Float, Float) {
            let t = TestMixer { t in
                _ = mb_mixer_set_source(t.m, 0, 0, channels)
                mb_strip_set_balance(t.strip(0), balance)
            }
            t.process(cap)
            return (t.bus(MBBusMain, 0)[100], t.bus(MBBusMain, 1)[100])
        }
        let h = Float(0.5.squareRoot())
        var (l, r) = run(channels: 1, balance: 0)
        #expect(abs(l - 0.5 * h) < 1e-6 && abs(r - 0.5 * h) < 1e-6, "mono centre −3 dB")
        (l, r) = run(channels: 1, balance: -1)
        #expect(abs(l - 0.5) < 1e-6 && abs(r) < 1e-6, "mono hard left")
        (l, r) = run(channels: 1, balance: 1)
        #expect(abs(l) < 1e-6 && abs(r - 0.5) < 1e-6, "mono hard right")
        (l, r) = run(channels: 1, balance: 0.5)
        #expect(abs(l * l + r * r - 0.25) < 1e-6, "constant power")
        (l, r) = run(channels: 2, balance: 0)
        #expect(l == 0.5 && r == 0.25, "stereo centre 0 dB")
        (l, r) = run(channels: 2, balance: 1)
        #expect(l == 0 && r == 0.25, "stereo full right")
        (l, r) = run(channels: 2, balance: -1)
        #expect(l == 0.5 && r == 0, "stereo full left")
        (l, r) = run(channels: 2, balance: -0.5)
        #expect(l == 0.5 && abs(r - 0.125) < 1e-7, "stereo half left")
    }

    // MARK: Sends, solo, mute

    @Test func preSendsSurviveFaderDownPostSendsDoNot() {
        let t = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 1)
            let s = t.strip(0)
            mb_strip_set_mon(s, 0, true)
            mb_strip_set_sub(s, 0, false)
            mb_strip_set_reverb(s, 0, false)
            mb_strip_set_echo(s, 0, false)
        }
        let cap = TestCapture(channels: 1, frames: 512)
        cap.fill(0) { sinf(Float($0) * 0.1) * 0.5 }
        t.settle(cap, blocks: 2)
        #expect(maxAbs(t.bus(MBBusSub)) > 0.4, "sub (pre-pan mono) at 0 dB")
        #expect(maxAbs(t.bus(MBBusReverb, 0)) > 0.3 && maxAbs(t.bus(MBBusEcho, 0)) > 0.3)

        mb_strip_set_fader(t.strip(0), -120, false)
        t.settle(cap)
        #expect(maxAbs(t.bus(MBBusMain, 0)) < 1e-5)
        #expect(maxAbs(t.bus(MBBusReverb, 0)) < 1e-5 && maxAbs(t.bus(MBBusReverb, 1)) < 1e-5)
        #expect(maxAbs(t.bus(MBBusEcho, 0)) < 1e-5 && maxAbs(t.bus(MBBusEcho, 1)) < 1e-5)
        #expect(maxAbs(t.bus(MBBusSub)) < 1e-5)
        #expect(maxAbs(t.bus(MBBusMon, 0)) > 0.3 && maxAbs(t.bus(MBBusMon, 1)) > 0.3, "pre-fader MON keeps playing")

        // Mute: same as fader −∞ for post sends; pre-fader MON keeps playing.
        mb_strip_set_fader(t.strip(0), 0, true)
        mb_strip_set_sub(t.strip(0), 0, true)   // SUB now pre-fader too
        t.settle(cap, blocks: 600)   // also lets the output meter's peak hold decay
        #expect(maxAbs(t.bus(MBBusMain, 0)) < 1e-5 && maxAbs(t.bus(MBBusReverb, 0)) < 1e-5 && maxAbs(t.bus(MBBusEcho, 0)) < 1e-5)
        #expect(maxAbs(t.bus(MBBusMon, 0)) > 0.3 && maxAbs(t.bus(MBBusSub)) > 0.4)
        #expect(mb_strip_out_peak(t.strip(0)) < 0.01, "output meter is post-fader")

        // Post MON follows the fader.
        mb_strip_set_fader(t.strip(0), -6.0206, false)
        mb_strip_set_mon(t.strip(0), 0, false)
        t.settle(cap)
        #expect(abs(maxAbs(t.bus(MBBusMon, 0)) - 0.25 * Float(0.5.squareRoot())) < 2e-3)
    }

    @Test func reverbAndEchoSendsArePerChannelAndIndependent() {
        let t = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 1)
            _ = mb_mixer_set_source(t.m, 1, 1, 1)
            mb_strip_set_balance(t.strip(0), -1)
            mb_strip_set_balance(t.strip(1), -1)
            mb_strip_set_reverb(t.strip(0), 0, false)    // A → reverb only
            mb_strip_set_echo(t.strip(1), -6.0206, true)   // B → echo only, pre-fader at −6 dB
        }
        let cap = TestCapture(channels: 2, frames: 512)
        cap.fill(0) { _ in 0.4 }
        cap.fill(1) { _ in 0.2 }
        t.settle(cap, blocks: 4)
        #expect(abs(t.bus(MBBusReverb, 0)[127] - 0.4) < 1e-4 && abs(t.bus(MBBusEcho, 0)[127] - 0.1) < 1e-4)
        // B's fader down: its pre-fader echo send stays; A's post-fader reverb send is not touched.
        mb_strip_set_fader(t.strip(1), -120, false)
        t.settle(cap)
        #expect(abs(t.bus(MBBusEcho, 0)[127] - 0.1) < 1e-4 && abs(t.bus(MBBusReverb, 0)[127] - 0.4) < 1e-4)
        // A's reverb send off: the echo bus does not move.
        mb_strip_set_reverb(t.strip(0), -120, false)
        t.settle(cap)
        #expect(maxAbs(t.bus(MBBusReverb, 0)) < 1e-5 && abs(t.bus(MBBusEcho, 0)[127] - 0.1) < 1e-4)
        #expect(mb_mixer_bus_peak(t.m, Int32(MBBusEcho.rawValue)) > 0)
    }

    @Test func soloPFLReplacesMonitorAndUnsoloRestores() {
        let t = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 2)
            _ = mb_mixer_set_source(t.m, 1, 2, 2)
            mb_strip_set_mon(t.strip(1), 0, true)  // B on MON; A not
            mb_strip_set_fader(t.strip(0), -120, false)   // PFL is pre-fader
        }
        let cap = TestCapture(channels: 4, frames: 512)
        cap.fill(0) { _ in 0.3 }; cap.fill(1) { _ in 0.3 }   // A
        cap.fill(2) { _ in 0.1 }; cap.fill(3) { _ in 0.1 }   // B
        t.settle(cap, blocks: 2)
        #expect(abs(t.bus(MBBusMon, 0)[127] - 0.1) < 1e-6)
        #expect(!mb_mixer_solo_active(t.m))

        mb_strip_set_solo(t.strip(0), true)
        t.settle(cap)
        #expect(mb_mixer_solo_active(t.m))
        #expect(abs(t.bus(MBBusMon, 0)[127] - 0.3) < 1e-5 && abs(t.bus(MBBusMon, 1)[127] - 0.3) < 1e-5, "MON = PFL of A only")
        #expect(abs(t.bus(MBBusMain, 0)[127] - 0.1) < 1e-6, "solo does not change MAIN (B only; A's fader is down)")

        mb_strip_set_solo(t.strip(0), false)
        t.settle(cap)
        #expect(abs(t.bus(MBBusMon, 0)[127] - 0.1) < 1e-5, "un-solo restores the MON sends")

        // A soloed but inactive strip does not take over MON.
        mb_strip_set_solo(t.strip(5), true)
        t.settle(cap)
        #expect(!mb_mixer_solo_active(t.m) && abs(t.bus(MBBusMon, 0)[127] - 0.1) < 1e-5)
    }

    @Test func gainJumpsAreClickFree() {
        let t = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 1)
            mb_strip_set_mon(t.strip(0), 0, false)
            mb_strip_set_reverb(t.strip(0), 0, false)
            mb_strip_set_echo(t.strip(0), 0, false)
            mb_strip_set_sub(t.strip(0), 0, false)
        }
        let cap = TestCapture(channels: 1, frames: 128)
        var last: [Int: Float] = [:]
        var worst: [Int: Float] = [:]
        let buses: [(MBBus, Int32)] = [(MBBusMain, 0), (MBBusMain, 1), (MBBusMon, 0), (MBBusSub, 0), (MBBusReverb, 1), (MBBusEcho, 0)]
        var n = 0
        func run(_ blocks: Int) {
            for _ in 0..<blocks {
                // 0.7 DC plus a slow 20 Hz sine: natural slope ≤ 0.3·2π·20/48000 ≈ 8e-4 per sample.
                cap.fill(0) { i in 0.7 + 0.3 * sinf(2 * .pi * 20 * Float(n + i) / 48_000) }
                n += 128
                t.process(cap)
                for (k, (b, c)) in buses.enumerated() {
                    var prev = last[k] ?? t.bus(b, c)[0]
                    for v in t.bus(b, c) { worst[k] = max(worst[k] ?? 0, abs(v - prev)); prev = v }
                    last[k] = prev
                }
            }
        }
        let s = t.strip(0)
        run(10)
        mb_strip_set_fader(s, -120, false); run(20)
        mb_strip_set_fader(s, 0, false); run(20)
        mb_strip_set_fader(s, 0, true); run(20)
        mb_strip_set_balance(s, 1); run(20)
        mb_strip_set_balance(s, -1); run(20)
        mb_strip_set_trim(s, -6); run(20)
        mb_strip_set_invert(s, true); run(20)
        mb_strip_set_main(s, false); run(20)
        mb_strip_set_main(s, true); run(20)
        mb_strip_set_mon(s, -120, true); run(20)
        mb_strip_set_mon(s, 0, true); run(20)
        mb_strip_set_sub(s, 0, true); run(20)
        mb_strip_set_reverb(s, -6, true); run(20)
        mb_strip_set_echo(s, -120, false); run(20)
        mb_strip_set_echo(s, 0, true); run(20)
        mb_strip_set_solo(s, true); run(20)
        mb_strip_set_solo(s, false); run(20)
        // A hard step of this signal would be ≥ 0.35; smoothed (τ = 10 ms) it is ≤ ~0.006 per sample.
        for (k, (b, c)) in buses.enumerated() {
            #expect((worst[k] ?? 1) < 0.01, "bus \(b.rawValue)/\(c): max sample step \(worst[k] ?? -1)")
        }
    }

    // MARK: Strips sum, inactive strips

    @Test func eightStripsSumAndInactiveStripsAreSilent() {
        let t = TestMixer { t in
            for i in 0..<8 { _ = mb_mixer_set_source(t.m, Int32(i), UInt32(2 * i), 2) }
        }
        let cap = TestCapture(channels: 16, frames: 512)
        for c in 0..<16 { cap.fill(c) { _ in Float(c + 1) * 0.005 } }
        t.process(cap)
        let expectL = (0..<8).reduce(Float(0)) { $0 + Float(2 * $1 + 1) * 0.005 }
        let expectR = (0..<8).reduce(Float(0)) { $0 + Float(2 * $1 + 2) * 0.005 }
        #expect(abs(t.bus(MBBusMain, 0)[64] - expectL) < 1e-5 && abs(t.bus(MBBusMain, 1)[64] - expectR) < 1e-5)
        #expect(mb_mixer_bus_peak(t.m, Int32(MBBusMain.rawValue)) > 0)

        for i in 0..<8 { _ = mb_mixer_set_source(t.m, Int32(i), 0, 0) }
        t.process(cap)
        for (b, c) in [(MBBusMain, 0), (MBBusMain, 1), (MBBusMon, 0), (MBBusSub, 0), (MBBusReverb, 0), (MBBusEcho, 0)] as [(MBBus, Int32)] {
            #expect(maxAbs(t.bus(b, c)) == 0)
        }
        for i in 0..<8 {
            #expect(mb_strip_in_peak(t.strip(Int32(i))) == 0 && mb_strip_out_peak(t.strip(Int32(i))) == 0)
        }
        // Inactive strips cost nothing: an all-off mixer is just clearing the buses.
        let iters = 2000, start = mb_now()
        for _ in 0..<iters { t.process(cap) }
        let perBlock = Double(mb_now() - start) * mb_ticks_to_seconds() / Double(iters)
        #expect(perBlock < 0.01 * 128 / Self.sr, "all-inactive block took \(perBlock * 1e6) µs")
    }

    @Test func missingCaptureChannelsReadAsSilenceAndKernelsRun() {
        let t = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 1, 2)   // channel 2 does not exist in a 2-channel capture
            _ = mb_mixer_set_source(t.m, 1, 0, 1)
            mb_strip_set_fs(t.strip(1), true)
            mb_strip_set_tune(t.strip(1), true, 0, 0xFFF, 0, 1, 1, false)
            mb_strip_set_hpf(t.strip(1), true, 100)
            mb_strip_set_gate(t.strip(1), true, -50, -30, 100)
            mb_strip_set_precomp(t.strip(1), true, 0.5, false, 0)
            mb_strip_set_comp(t.strip(1), true, -20, 4, 6, 5, 100, 0)
            mb_strip_set_peq_enabled(t.strip(1), true)
            mb_strip_set_peq_band(t.strip(1), 1, true, Int32(MBPEQPeak.rawValue), 1000, 6, 1)
        }
        let cap = TestCapture(channels: 2, frames: 512)
        cap.fill(0) { sinf(Float($0) * 0.06) * 0.5 }
        cap.fill(1) { _ in 0.2 }
        t.settle(cap, blocks: 100)
        let r = t.bus(MBBusMain, 1)
        #expect(r.allSatisfy { $0.isFinite })
        #expect(mb_fs_write_pos(mb_strip_fs(t.strip(1))) == 100 * 128, "FS analysis tap is fed")
        #expect(mb_strip_comp_reduction_db(t.strip(1)) < 0)
        #expect(mb_strip_gate_open(t.strip(1)))
    }

    // MARK: Sub aux mode

    private func runSub(_ s: UnsafeMutablePointer<MBSubStage>, mainHz: Double, auxHz: Double?, aux: Bool) -> (sub: Double, main: Double) {
        let block = 256, n = 48_000
        var l = [Float](repeating: 0, count: block), r = l, a = l, ax = l
        var subSq = 0.0, mainSq = 0.0, cnt = 0, t = 0
        while t < n {
            for i in 0..<block {
                let v = Float(0.5 * sin(2 * .pi * mainHz * Double(t + i) / Self.sr))
                l[i] = v; r[i] = v
                ax[i] = auxHz.map { Float(0.5 * sin(2 * .pi * $0 * Double(t + i) / Self.sr)) } ?? 0
            }
            l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                a.withUnsafeMutableBufferPointer { ap in ax.withUnsafeBufferPointer { xp in
                    if aux { mb_sub_process_aux(s, lp.baseAddress, rp.baseAddress, xp.baseAddress, ap.baseAddress, nil, UInt32(block)) }
                    else { mb_sub_process(s, lp.baseAddress, rp.baseAddress, ap.baseAddress, nil, UInt32(block)) }
                }}
            }}
            if t > n / 2 { for i in 0..<block { subSq += Double(a[i] * a[i]); mainSq += Double(l[i] * l[i]); cnt += 1 } }
            t += block
        }
        let ref = 0.125
        return (10 * log10(max(1e-20, subSq / Double(cnt)) / ref), 10 * log10(max(1e-20, mainSq / Double(cnt)) / ref))
    }

    @Test func subAuxModeRoutesAuxAndKeepsMainsFullRange() {
        let s = UnsafeMutablePointer<MBSubStage>.allocate(capacity: 1)
        defer { s.deallocate() }
        mb_sub_init(s)
        mb_sub_set(s, true, 100, true, false, 30, false, 0, 0, false)
        mb_sub_set_aux(s, true)
        mb_sub_reset(s, Self.sr)
        // Aux 40 Hz passes the sub LPF; mains (40 Hz) are not high-passed and do not reach the sub.
        let both = runSub(s, mainHz: 40, auxHz: 40, aux: true)
        #expect(abs(both.sub) < 1, "aux reaches the sub: \(both.sub)")
        #expect(abs(both.main) < 0.1, "mains not high-passed in aux mode: \(both.main)")
        mb_sub_reset(s, Self.sr)
        let mainsOnly = runSub(s, mainHz: 40, auxHz: nil, aux: true)
        #expect(mainsOnly.sub < -100, "mains do not feed the sub in aux mode: \(mainsOnly.sub)")
        mb_sub_reset(s, Self.sr)
        let high = runSub(s, mainHz: 1000, auxHz: 1000, aux: true)
        #expect(high.sub < -40, "aux is still low-passed at the crossover: \(high.sub)")

        // Crossover mode through either entry point: bit-identical to the original mb_sub_process.
        let a = UnsafeMutablePointer<MBSubStage>.allocate(capacity: 1), b = UnsafeMutablePointer<MBSubStage>.allocate(capacity: 1)
        defer { a.deallocate(); b.deallocate() }
        for p in [a, b] {
            mb_sub_init(p)
            mb_sub_set(p, true, 90, true, true, 30, false, 2, -3, false)
            mb_sub_reset(p, Self.sr)
        }
        var l1: [Float] = (0..<512).map { sinf(Float($0) * 0.02) * 0.5 }, r1 = l1.map { $0 * 0.5 }
        var l2 = l1, r2 = r1, s1 = [Float](repeating: 0, count: 512), s2 = s1
        let junk = [Float](repeating: 0.9, count: 512)
        mb_sub_process(a, &l1, &r1, &s1, nil, 512)
        mb_sub_process_aux(b, &l2, &r2, junk, &s2, nil, 512)
        #expect(l1 == l2 && r1 == r2 && s1 == s2)
    }

    // MARK: Monitor stage

    @Test func monitorLimiterAndPanic() {
        let s = UnsafeMutablePointer<MBMonitorStage>.allocate(capacity: 1)
        defer { s.deallocate() }
        mb_monitor_init(s)
        mb_monitor_reset(s, Self.sr)
        let ceiling = powf(10, -1 / 20)
        var peak: Float = 0
        for blk in 0..<160 {
            // 0.2 s quiet, 0.5 s burst at +6 dBFS, quiet again.
            let amp: Float = (blk >= 20 && blk < 70) ? 2.0 : 0.1
            var l: [Float] = (0..<128).map { amp * sinf(2 * .pi * 440 * Float(blk * 128 + $0) / 48_000) }
            var r = l.map { -$0 }
            mb_monitor_process(s, &l, &r, 128)
            peak = max(peak, maxAbs(l), maxAbs(r))
            if blk == 159 { #expect(abs(maxAbs(l) - 0.1) < 0.01, "quiet signal passes untouched after release") }
        }
        #expect(peak <= ceiling * 1.0005, "limited to −1 dBFS: \(peak)")
        #expect(peak > ceiling * 0.99)

        mb_monitor_set_panic(s, true)
        var l = [Float](repeating: 0.5, count: 512), r = l
        mb_monitor_process(s, &l, &r, 512)
        #expect(l[240...].allSatisfy { $0 == 0 } && r[511] == 0, "panic silences within 5 ms")
        mb_monitor_set_panic(s, false)
        mb_monitor_set_level(s, -6.0206)
        for _ in 0..<20 { l = [Float](repeating: 0.5, count: 512); r = l; mb_monitor_process(s, &l, &r, 512) }
        #expect(abs(l[511] - 0.25) < 1e-3)
        mb_monitor_set_muted(s, true)
        mb_monitor_process(s, &l, &r, 512)
        #expect(l[511] == 0)
    }

    // MARK: CPU budget

    @Test func cpuBudgetEightStereoStrips() {
        let frames: UInt32 = 128
        let t = TestMixer(frames: frames) { t in
            for i in 0..<8 {
                _ = mb_mixer_set_source(t.m, Int32(i), UInt32(2 * i), 2)
                let s = t.strip(Int32(i))
                mb_strip_set_hpf(s, true, 100)
                mb_strip_set_gate(s, true, -60, -30, 150)
                mb_strip_set_precomp(s, true, 0.4, false, 0)
                mb_strip_set_peq_enabled(s, true)
                mb_strip_set_peq_band(s, 0, true, Int32(MBPEQLowShelf.rawValue), 120, 3, 0.7)
                mb_strip_set_peq_band(s, 1, true, Int32(MBPEQPeak.rawValue), 800, -4, 1.4)
                mb_strip_set_peq_band(s, 2, true, Int32(MBPEQPeak.rawValue), 3500, 3, 2)
                mb_strip_set_peq_band(s, 3, true, Int32(MBPEQHighShelf.rawValue), 10_000, 2, 0.7)
                mb_strip_set_comp(s, true, -20, 3, 6, 8, 150, 3)
                mb_strip_set_mon(s, -6, true)
                mb_strip_set_sub(s, -6, false)
                mb_strip_set_reverb(s, -12, false)
                mb_strip_set_echo(s, -18, false)
                mb_strip_set_balance(s, Float(i - 4) / 4)
            }
        }
        let cap = TestCapture(channels: 16, frames: Int(frames))
        var seed: UInt32 = 1
        for c in 0..<16 {
            cap.fill(c) { i in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return 0.3 * sinf(Float(i) * 0.05 * Float(c + 1)) + 0.05 * (Float(seed >> 8) / Float(1 << 24) - 0.5)
            }
        }
        // The reverb runs on the REVERB bus every block, as in the engine (heaviest preset).
        guard let rev = mb_reverb_create() else { Issue.record("reverb allocation failed"); return }
        defer { mb_reverb_destroy(rev) }
        var p = mb_reverb_default_params()
        _ = mb_reverb_preset(Int32(MBReverbPresetCathedral.rawValue), &p)
        mb_reverb_set_params(rev, &p)
        mb_reverb_reset(rev, Self.sr)
        let outL = UnsafeMutablePointer<Float>.allocate(capacity: Int(frames)), outR = UnsafeMutablePointer<Float>.allocate(capacity: Int(frames))
        defer { outL.deallocate(); outR.deallocate() }
        func block() {
            t.process(cap)
            mb_reverb_process(rev, mb_mixer_bus(t.m, Int32(MBBusReverb.rawValue), 0), mb_mixer_bus(t.m, Int32(MBBusReverb.rawValue), 1),
                              outL, outR, frames)
        }
        for _ in 0..<200 { block() }   // warm up
        #expect((0..<Int(frames)).contains { outR[$0] != 0 }, "the reverb gets the REVERB bus")
        let iters = 5000, start = mb_now()
        for _ in 0..<iters { block() }
        let perBlock = Double(mb_now() - start) * mb_ticks_to_seconds() / Double(iters)
        let budget = Double(frames) / Self.sr
        let pct = 100 * perBlock / budget
        print(String(format: "Mixer + reverb CPU: %.2f µs per 128-frame block = %.2f %% of %.0f µs", perBlock * 1e6, pct, budget * 1e6))
        #if DEBUG
        let limit = 40.0
        #else
        let limit = 10.0
        #endif
        #expect(pct < limit, "mixer took \(pct) % of the buffer period")
    }

    // MARK: Key tap

    /// Feeds `total` frames in blocks of `block` (capture channel c, global frame g → `gen(c, g)`) and returns
    /// the decimated samples the key tap published, read after every block. Also checks the write position
    /// after each block equals floor(frames so far / MB_KEY_DECIMATION).
    private func runKeyTap(_ t: TestMixer, channels: Int, total: Int, block: Int,
                           gen: (Int, Int) -> Float) -> [Float] {
        let cap = TestCapture(channels: channels, frames: 512)
        var out: [Float] = []
        var done = 0
        while done < total {
            let n = min(block, total - done)
            for c in 0..<channels { for i in 0..<n { cap.data[c][i] = gen(c, done + i) } }
            mb_mixer_process(t.m, cap.list, UInt32(n))
            done += n
            let wp = Int(mb_mixer_key_write_pos(t.m))
            #expect(wp == done / Int(MB_KEY_DECIMATION), "write position after \(done) frames")
            if wp > out.count {
                var chunk = [Float](repeating: 0, count: wp - out.count)
                mb_mixer_key_read(t.m, UInt64(out.count), &chunk, UInt32(chunk.count))
                out += chunk
            }
        }
        return out
    }

    private func sine(_ hz: Double, _ amp: Float, _ g: Int) -> Float {
        amp * Float(sin(2 * Double.pi * hz * Double(g) / Self.sr))
    }

    /// Peak amplitude of a sine in `x` from its RMS, skipping the filter's start-up.
    private func sineAmp(_ x: [Float], skip: Int = 2000) -> Float {
        let tail = x.dropFirst(skip)
        let ms = tail.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(tail.count, 1))
        return Float((2 * ms).squareRoot())
    }

    private func db(_ ratio: Float) -> Float { 20 * log10f(ratio) }

    @Test func keyTapHearsSineAtDecimatedRate() {
        let t = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 1)
            mb_strip_set_key_source(t.strip(0), true)
        }
        #expect(mb_mixer_key_rate(t.m) == Self.sr / Double(MB_KEY_DECIMATION))
        let ring = runKeyTap(t, channels: 1, total: 48_000, block: 128) { _, g in sine(440, 0.5, g) }
        #expect(ring.count == 12_000)
        let amp = sineAmp(ring)
        #expect(abs(db(amp / 0.5)) < 1, "440 Hz amplitude \(amp) vs 0.5")
        // The ring is a 440 Hz sine at 12 kHz: count rising zero crossings (440 Hz over 1 s).
        var crossings = 0
        for i in 2001..<ring.count where ring[i - 1] < 0 && ring[i] >= 0 { crossings += 1 }
        #expect(abs(crossings - 440 * (ring.count - 2001) / 12_000) <= 2, "\(crossings) crossings")
    }

    @Test func keyTapIsPreFaderPreMuteAndOnlyFromKeySources() {
        let on = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 1)
            mb_strip_set_key_source(t.strip(0), true)
            mb_strip_set_fader(t.strip(0), -120, true)   // fader at −∞ and muted
        }
        let ringOn = runKeyTap(on, channels: 1, total: 24_000, block: 128) { _, g in sine(440, 0.5, g) }
        #expect(maxAbs(on.bus(MBBusMain, 0)) < 1e-5, "the strip itself is silent on MAIN")
        #expect(abs(db(sineAmp(ringOn) / 0.5)) < 1, "muted strip still feeds the tap")

        let off = TestMixer { t in _ = mb_mixer_set_source(t.m, 0, 0, 1) }   // keySource off
        let ringOff = runKeyTap(off, channels: 1, total: 24_000, block: 128) { _, g in sine(440, 0.5, g) }
        #expect(ringOff.count == 6_000 && maxAbs(ringOff) == 0, "no key source → silence, time still advances")
    }

    @Test func keyTapAntiAliasFilterAttenuatesAbove4k5() {
        let t = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 1)
            mb_strip_set_key_source(t.strip(0), true)
        }
        let ring = runKeyTap(t, channels: 1, total: 48_000, block: 128) { _, g in sine(10_000, 0.5, g) }
        let att = -db(sineAmp(ring) / 0.5)
        #expect(att >= 25, "10 kHz attenuated by \(att) dB")
    }

    @Test func keyTapWritePositionAndWrapAround() {
        // Block sizes that are not multiples of 4; ring stays correct across the wrap (65536 samples).
        let t = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 1)
            mb_strip_set_key_source(t.strip(0), true)
        }
        let total = 4 * MB_KEY_RING + 80_000
        let ring = runKeyTap(t, channels: 1, total: Int(total), block: 127) { _, g in sine(440, 0.5, g) }
        let wp = mb_mixer_key_write_pos(t.m)
        #expect(wp == UInt64(total / 4) && ring.count == Int(wp))
        let from = UInt64(MB_KEY_RING) - 100   // straddles the wrap
        #expect(from >= wp - UInt64(MB_KEY_RING))
        var chunk = [Float](repeating: 0, count: 300)
        mb_mixer_key_read(t.m, from, &chunk, 300)
        #expect(chunk == Array(ring[Int(from)..<(Int(from) + 300)]), "read across the wrap returns the written samples")
        #expect(maxAbs(chunk) > 0.4)

        // Other block sizes, including 1 and 3: the position is always floor(frames / 4).
        for block in [1, 3, 5, 130, 509] {
            let u = TestMixer { u in _ = mb_mixer_set_source(u.m, 0, 0, 1) }
            let r = runKeyTap(u, channels: 1, total: 4_001, block: block) { _, _ in 0 }
            #expect(r.count == 1_000)
        }
    }

    @Test func keyTapStereoStripContributesMidSignal() {
        let t = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 2)
            mb_strip_set_key_source(t.strip(0), true)
        }
        let ring = runKeyTap(t, channels: 2, total: 48_000, block: 128) { c, g in
            c == 0 ? sine(440, 0.6, g) : sine(440, 0.2, g)
        }
        #expect(abs(db(sineAmp(ring) / 0.4)) < 0.2, "(L+R)/2 = 0.4, got \(sineAmp(ring))")

        let anti = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 2)
            mb_strip_set_key_source(t.strip(0), true)
        }
        let ringAnti = runKeyTap(anti, channels: 2, total: 12_000, block: 128) { c, g in
            c == 0 ? sine(440, 0.5, g) : -sine(440, 0.5, g)
        }
        #expect(maxAbs(ringAnti) < 1e-6, "opposite phase cancels in the mid signal")
    }
}
