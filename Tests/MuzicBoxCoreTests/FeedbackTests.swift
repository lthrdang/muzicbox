import AVFoundation
import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

/// Synthetic-signal tests from SPEC Phase 3.
@Suite struct FeedbackDetectorTests {
    static let rate = 48_000.0

    /// Deterministic noise in [-1, 1].
    struct Noise {
        var state: UInt64
        init(seed: UInt64 = 0x1234_5678) { state = seed }
        mutating func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int64(bitPattern: state) >> 11) / Float(1 << 52)
        }
    }

    static func dbToLin(_ db: Float) -> Float { powf(10, db / 20) }

    /// Runs detector + notch bank over `signal` (open loop) and returns the bank.
    static func runOpenLoop(_ signal: [Float], params: ChainSettings.Feedback = .init()) -> NotchBank {
        let det = FeedbackDetector(sampleRate: rate, params: params)
        let bank = NotchBank(params: params, framesPerSecond: rate / Double(det.hop))
        var i = 0
        while i < signal.count {
            let chunk = Array(signal[i..<min(i + 512, signal.count)])
            for d in det.push(chunk) { _ = bank.handle(d, frame: det.frameIndex) }
            _ = bank.tick(frame: det.frameIndex)
            i += 512
        }
        return bank
    }

    // MARK: 1. Steady sine, rising → MUST be detected and cut

    @Test(arguments: [315.0, 1234.5, 4200.0])
    func risingSineIsDetectedAndNotched(freq: Double) {
        var noise = Noise()
        let n = Int(2.0 * Self.rate)
        var signal = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / Self.rate
            let db = -60 + 54 * Float(t / 2.0)   // −60 → −6 dBFS over 2 s
            signal[i] = Self.dbToLin(db) * Float(sin(2 * .pi * freq * t)) + 0.0001 * noise.next()
        }
        let bank = Self.runOpenLoop(signal)
        let near = bank.active.filter { abs(Double($0.frequency) - freq) < 3 }
        #expect(!near.isEmpty, "no notch near \(freq) Hz; got \(bank.active.map(\.frequency))")
        #expect((near.first?.depthDb ?? 0) <= -3)
        #expect(bank.active.count == near.count, "spurious notches: \(bank.active.map(\.frequency))")
    }

    // MARK: 2. Voice-like (harmonics + vibrato ±5 Hz), sustained 2 s → must NOT be cut

    @Test(arguments: [110.0, 220.0, 330.0])
    func sungNoteWithVibratoIsNotNotched(f0: Double) {
        let n = Int(2.0 * Self.rate)
        var signal = [Float](repeating: 0, count: n)
        var phase = [Double](repeating: 0, count: 9)
        for i in 0..<n {
            let t = Double(i) / Self.rate
            let f = f0 + 5 * sin(2 * .pi * 5.5 * t)   // vibrato ±5 Hz at 5.5 Hz
            var v = 0.0
            for h in 1...8 {
                phase[h] += 2 * .pi * f * Double(h) / Self.rate
                v += sin(phase[h]) / Double(h)
            }
            signal[i] = Float(0.15 * v)               // ≈ −12 dBFS
        }
        let bank = Self.runOpenLoop(signal)
        #expect(bank.active.isEmpty, "voice was notched at \(bank.active.map(\.frequency))")
    }

    @Test func sungNoteWithoutVibratoIsProtectedByHarmonics() {
        // Even a perfectly steady sung note must survive thanks to the harmonic-series check.
        let n = Int(2.0 * Self.rate)
        var signal = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / Self.rate
            var v = 0.0
            for h in 1...6 { v += sin(2 * .pi * 196 * Double(h) * t) / Double(h) }
            signal[i] = Float(0.15 * v)
        }
        let bank = Self.runOpenLoop(signal)
        #expect(bank.active.isEmpty, "steady voice was notched at \(bank.active.map(\.frequency))")
    }

    // MARK: 3. White noise → no notch

    @Test func whiteNoiseIsNotNotched() {
        var noise = Noise(seed: 42)
        let signal = (0..<Int(3.0 * Self.rate)).map { _ in 0.3 * noise.next() }
        let bank = Self.runOpenLoop(signal)
        #expect(bank.active.isEmpty, "noise was notched at \(bank.active.map(\.frequency))")
        #expect(bank.detections == 0)
    }

    // MARK: Closed loop: a simulated room that howls at 2 kHz must be tamed

    @Test func closedLoopHowlIsTamed() {
        let fs = Self.fsStage()
        defer { mb_fs_deallocate(fs); fs.deallocate() }
        let params = ChainSettings.Feedback()
        let det = FeedbackDetector(sampleRate: Self.rate, params: params)
        let bank = NotchBank(params: params, framesPerSecond: Self.rate / 512)

        // Room: 5 ms acoustic delay, resonance at 2 kHz giving loop gain ≈ 1.01 there (≈ +17 dB/s growth).
        let delay = 240
        let room = mb_biquad_peaking(Self.rate, 2000, 8, 0)
        var bp = BandPass(freq: 2000, q: 8, rate: Self.rate)
        _ = room
        var ring = [Float](repeating: 0, count: delay)
        var rp = 0
        var noise = Noise(seed: 7)
        let block = 128
        let total = Int(8.0 * Self.rate) / block
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 2)!
        let inBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block))!
        let outBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block))!
        inBuf.frameLength = AVAudioFrameCount(block)
        outBuf.frameLength = AVAudioFrameCount(block)
        var peakLate: Float = 0
        var peakAt3s: Float = 0

        for b in 0..<total {
            // Mic = small room noise + what the speaker played `delay` samples ago, through the room.
            for i in 0..<block {
                let fromSpeaker = ring[rp]
                let mic = 0.001 * noise.next() + 1.01 * bp.process(fromSpeaker)
                inBuf.floatChannelData![0][i] = mic
                inBuf.floatChannelData![1][i] = mic
                rp = (rp + 1) % delay
            }
            mb_fs_process(fs, inBuf.audioBufferList, outBuf.mutableAudioBufferList, UInt32(block))
            // Detector reads the stage's analysis tap (its input).
            let tap = Array(UnsafeBufferPointer(start: inBuf.floatChannelData![0], count: block))
            for d in det.push(tap) { Self.apply(bank.handle(d, frame: det.frameIndex), to: fs) }
            Self.apply(bank.tick(frame: det.frameIndex), to: fs)
            // Speaker plays the processed signal (soft-clipped like a real amp), into the delay line.
            var w = (rp + delay - block) % delay
            for i in 0..<block {
                let y = tanhf(outBuf.floatChannelData![0][i])
                ring[w] = y
                w = (w + 1) % delay
                let a = abs(y)
                if b * block > Int(3.0 * Self.rate) - block, b * block < Int(3.0 * Self.rate) { peakAt3s = max(peakAt3s, a) }
                if b > total - Int(Self.rate) / block { peakLate = max(peakLate, a) }
            }
        }
        let near = bank.active.filter { abs($0.frequency - 2000) < 40 }
        #expect(!near.isEmpty, "no notch near 2 kHz; got \(bank.active.map(\.frequency))")
        #expect(peakLate < 0.05, "howl not tamed: late peak \(peakLate) (at 3 s: \(peakAt3s))")
    }

    // MARK: Notch filter itself

    @Test func notchCutsOnlyItsFrequency() {
        let fs = Self.fsStage()
        defer { mb_fs_deallocate(fs); fs.deallocate() }
        mb_fs_assign(fs, 0, 1000, -12, 30)
        func gain(at freq: Double) -> Float {
            let block = 480
            let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 2)!
            let i = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block))!
            let o = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block))!
            i.frameLength = AVAudioFrameCount(block); o.frameLength = AVAudioFrameCount(block)
            var phase = 0.0
            var peak: Float = 0
            for b in 0..<100 {   // 1 s: ramp (≈120 ms) + settling
                for n in 0..<block {
                    let v = Float(0.5 * sin(phase))
                    phase += 2 * .pi * freq / Self.rate
                    i.floatChannelData![0][n] = v; i.floatChannelData![1][n] = v
                }
                mb_fs_process(fs, i.audioBufferList, o.mutableAudioBufferList, UInt32(block))
                if b >= 80 { for n in 0..<block { peak = max(peak, abs(o.floatChannelData![0][n])) } }
            }
            return 20 * log10f(peak / 0.5)
        }
        let at1k = gain(at: 1000)
        let at1300 = gain(at: 1300)
        #expect(abs(at1k + 12) < 0.5, "1 kHz: \(at1k) dB")
        #expect(at1300 > -0.5, "1.3 kHz should be untouched: \(at1300) dB")
        #expect(abs(mb_fs_current_db(fs, 0) + 12) < 0.01)
    }

    // MARK: Notch bank logic

    @Test func bankStepsDepthAndReleasesLiveNotches() {
        var p = ChainSettings.Feedback()
        p.liveReleaseSeconds = 1
        let bank = NotchBank(params: p, framesPerSecond: 100)
        let d = FeedbackDetection(frequency: 1500, levelDb: -10, paprDb: 30)
        _ = bank.handle(d, frame: 0)
        for k in 1...10 { _ = bank.handle(d, frame: k) }
        #expect(bank.active.count == 1)
        #expect(bank.active[0].depthDb == -18, "capped at max depth")
        // 1 s idle, then +3 dB every 2 s → cleared after 6 steps.
        var cleared = false
        for frame in 11...2000 where bank.tick(frame: frame).contains(.clear(slot: 0)) { cleared = true }
        #expect(cleared)
        #expect(bank.active.isEmpty)
    }

    @Test func learningMakesFixedNotchesThatNeverRelease() {
        var p = ChainSettings.Feedback()
        p.liveReleaseSeconds = 1
        let bank = NotchBank(params: p, framesPerSecond: 100)
        bank.learning = true
        _ = bank.handle(FeedbackDetection(frequency: 800, levelDb: -10, paprDb: 30), frame: 0)
        bank.learning = false
        for frame in 1...5000 { _ = bank.tick(frame: frame) }
        #expect(bank.fixed == [.init(frequency: 800, depthDb: -3, q: 30)])
        #expect(bank.setFixed(bank.fixed, frame: 5001).isEmpty, "echoing the same set is a no-op")
        _ = bank.reset(includeFixed: false)
        #expect(bank.fixed.count == 1, "reset of live notches keeps fixed ones")
        _ = bank.reset(includeFixed: true)
        #expect(bank.active.isEmpty)
    }

    // MARK: helpers

    static func fsStage() -> UnsafeMutablePointer<MBFSStage> {
        let s = UnsafeMutablePointer<MBFSStage>.allocate(capacity: 1)
        mb_fs_init(s)
        _ = mb_fs_allocate(s, 2, 2, 4096, rate)
        return s
    }

    static func apply(_ cmds: [SlotCommand], to fs: UnsafeMutablePointer<MBFSStage>) {
        for c in cmds {
            switch c {
            case let .assign(slot, f, d, q): mb_fs_assign(fs, Int32(slot), f, d, q)
            case let .depth(slot, d): mb_fs_set_target(fs, Int32(slot), d)
            case let .clear(slot): mb_fs_set_target(fs, Int32(slot), 0)
            }
        }
    }

    /// Constant-peak-gain band-pass (0 dB at centre) for the simulated room.
    struct BandPass {
        var b0: Float, b2: Float, a1: Float, a2: Float
        var z1: Float = 0, z2: Float = 0
        init(freq: Double, q: Double, rate: Double) {
            let w0 = 2 * Double.pi * freq / rate
            let alpha = sin(w0) / (2 * q)
            let a0 = 1 + alpha
            b0 = Float(alpha / a0); b2 = Float(-alpha / a0)
            a1 = Float(-2 * cos(w0) / a0); a2 = Float((1 - alpha) / a0)
        }
        mutating func process(_ x: Float) -> Float {
            let y = b0 * x + z1
            z1 = -a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }
}

@Suite struct NotchBankDiffTests {
    @Test func removingOneFixedNotchLeavesOthersUntouched() {
        let bank = NotchBank(params: .init(), framesPerSecond: 100)
        let a = ChainSettings.FixedNotch(frequency: 500, depthDb: -9, q: 30)
        let b = ChainSettings.FixedNotch(frequency: 2500, depthDb: -6, q: 30)
        _ = bank.setFixed([a, b], frame: 0)
        let cmds = bank.setFixed([b], frame: 1)
        #expect(cmds.count == 1)
        if case .clear = cmds.first {} else { Issue.record("expected a single clear, got \(cmds)") }
        #expect(bank.fixed == [b])
    }
}

@Suite struct NotchLimitAndClusterTests {
    /// The 12 notches from the user's first Ring out (2026-11-06).
    static let reported: [(Float, Float)] = [
        (156.36, -6), (3058.68, -6), (4009.98, -9), (5364.70, -18), (5698.75, -9), (6200.41, -12),
        (6487.50, -18), (6892.96, -18), (7137.39, -9), (7399.40, -9), (7757.13, -18), (8195.67, -6),
    ]

    @Test func learningStopsAtFixedLimitAndKeepsLiveSlots() {
        let bank = NotchBank(params: .init(), framesPerSecond: 100)
        bank.learning = true
        for (k, f) in stride(from: 500.0, to: 500.0 + 12 * 400, by: 400).enumerated() {
            _ = bank.handle(FeedbackDetection(frequency: Float(f), levelDb: -10, paprDb: 30), frame: k)
        }
        #expect(bank.fixedCount == 8)
        #expect(bank.active.count == 12)
        #expect(bank.fixedLimitHits == 4)
        // A new howl during use still gets a notch: the oldest live one is recycled, fixed ones stay.
        bank.learning = false
        let cmds = bank.handle(FeedbackDetection(frequency: 9500, levelDb: -10, paprDb: 30), frame: 100)
        #expect(!cmds.isEmpty)
        #expect(bank.fixedCount == 8)
        #expect(bank.active.contains { abs($0.frequency - 9500) < 1 })
    }

    @Test func oldPresetWithTwelveFixedKeepsTheDeepestEight() {
        let bank = NotchBank(params: .init(), framesPerSecond: 100)
        let notches = Self.reported.map { ChainSettings.FixedNotch(frequency: $0.0, depthDb: $0.1, q: 30) }
        _ = bank.setFixed(notches, frame: 0)
        #expect(bank.fixedCount == 8)
        #expect(bank.fixed.allSatisfy { $0.depthDb <= -9 })
        #expect(bank.setFixed(notches, frame: 1).isEmpty, "re-sending the same 12 is a no-op")
    }

    @Test func reportedRingOutIsRecognisedAsCluster() {
        let infos = Self.reported.enumerated().map {
            NotchInfo(slot: $0.offset, frequency: $0.element.0, depthDb: $0.element.1, q: 30, isFixed: true, hits: 1)
        }
        let clusters = NotchBank.clusters(of: infos)
        #expect(clusters.count == 1)
        let c = clusters[0]
        #expect(c.lowHz < 5400 && c.highHz > 7700, "cluster \(c.lowHz)–\(c.highHz)")
        #expect(c.count >= 8)
        #expect(c.centerHz > 5000 && c.centerHz < 7000, "center \(c.centerHz)")
        // Scattered notches are not a cluster.
        let spread = [200, 800, 3000, 9000].enumerated().map {
            NotchInfo(slot: $0.offset, frequency: Float($0.element), depthDb: -18, q: 30, isFixed: true, hits: 1)
        }
        #expect(NotchBank.clusters(of: spread).isEmpty)
    }
}
