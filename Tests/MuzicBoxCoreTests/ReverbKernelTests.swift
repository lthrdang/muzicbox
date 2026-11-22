import CMuzicBoxDSP
import Darwin
import Foundation
import MuzicBoxCore
import Testing

private final class TestReverb {
    let r: OpaquePointer
    let rate: Double

    init(_ params: MBReverbParams, rate: Double = 48_000) {
        r = mb_reverb_create()!
        self.rate = rate
        set(params)
        mb_reverb_reset(r, rate)
    }

    deinit { mb_reverb_destroy(r) }

    func set(_ params: MBReverbParams) {
        var p = params
        mb_reverb_set_params(r, &p)
    }

    /// `beforeBlock` gets the first frame index of every block.
    func run(_ inL: [Float], _ inR: [Float]?, block: Int = 128, beforeBlock: ((Int) -> Void)? = nil) -> (l: [Float], r: [Float]) {
        let n = inL.count
        var outL = [Float](repeating: 0, count: n)
        var outR = [Float](repeating: 0, count: n)
        let right = inR ?? inL
        inL.withUnsafeBufferPointer { il in
            right.withUnsafeBufferPointer { ir in
                outL.withUnsafeMutableBufferPointer { ol in
                    outR.withUnsafeMutableBufferPointer { orr in
                        var i = 0
                        while i < n {
                            let m = min(block, n - i)
                            beforeBlock?(i)
                            mb_reverb_process(r, il.baseAddress! + i, ir.baseAddress! + i, ol.baseAddress! + i,
                                              orr.baseAddress! + i, UInt32(m))
                            i += m
                        }
                    }
                }
            }
        }
        return (outL, outR)
    }
}

private struct ReverbNoise {
    var state: UInt32

    mutating func next() -> Float {
        state = state &* 1_664_525 &+ 1_013_904_223
        return Float(state >> 8) / Float(1 << 24) * 2 - 1
    }

    mutating func samples(_ n: Int, gain: Float = 0.5) -> [Float] { (0..<n).map { _ in gain * next() } }
}

private typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

private struct AllocWatch {
    var thread: pthread_t?
    var count: Int
}

private let allocWatch: UnsafeMutablePointer<AllocWatch> = {
    let p = UnsafeMutablePointer<AllocWatch>.allocate(capacity: 1)
    p.initialize(to: AllocWatch(thread: nil, count: 0))
    return p
}()

private let countAllocations: MallocLogger = { type, _, _, _, _, _ in
    let watch = allocWatch
    guard type & 2 != 0, let thread = watch.pointee.thread, pthread_equal(thread, pthread_self()) != 0 else { return }
    watch.pointee.count += 1
}

/// Allocations made by this thread during `body`, seen through libmalloc's `malloc_logger` hook.
private func allocations(during body: () -> Void) -> Int? {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
    let slot = symbol.assumingMemoryBound(to: MallocLogger?.self)
    let hook = countAllocations
    allocWatch.pointee = AllocWatch(thread: pthread_self(), count: 0)
    let previous = slot.pointee
    slot.pointee = hook
    body()
    slot.pointee = previous
    let count = allocWatch.pointee.count
    allocWatch.pointee.thread = nil
    return count
}

@Suite struct ReverbKernelTests {
    static let rate = 48_000.0

    static func dry(decay: Float) -> MBReverbParams {
        var p = mb_reverb_default_params()
        p.preDelayMs = 0
        p.size = 0.5
        p.decaySeconds = decay
        p.damping = 0
        p.lowCutHz = 20
        p.highCutHz = 20_000
        p.earlyLevel = 0
        p.modDepth = 0
        return p
    }

    static func isSubnormal(_ x: Float) -> Bool { x != 0 && abs(x) < Float.leastNormalMagnitude }

    // MARK: Decay

    @Test(arguments: [0.5, 1.5, 4.0] as [Float])
    func impulseDecaysToMinus60dBAtTheSetTime(decay: Float) {
        let t = TestReverb(Self.dry(decay: decay))
        let n = Int((2 * Double(decay) + 0.5) * t.rate)
        var x = [Float](repeating: 0, count: n)
        x[0] = 1
        let (l, r) = t.run(x, x)
        var edc = [Double](repeating: 0, count: n)
        var acc = 0.0
        for i in stride(from: n - 1, through: 0, by: -1) {
            acc += Double(l[i]) * Double(l[i]) + Double(r[i]) * Double(r[i])
            edc[i] = acc
        }
        let total = edc[0]
        #expect(total > 0)
        let first = l.indices.first { abs(l[$0]) + abs(r[$0]) > 1e-6 } ?? 0
        func seconds(atDb db: Double) -> Double {
            let threshold = total * pow(10, db / 10)
            return Double(edc.firstIndex { $0 <= threshold } ?? n) / t.rate
        }
        let t60 = seconds(atDb: -60) - Double(first) / t.rate
        let t30 = 2 * (seconds(atDb: -35) - seconds(atDb: -5))
        print(String(format: "Reverb decay %.2f s: EDC −60 dB at %.3f s, T30 × 2 = %.3f s", decay, t60, t30))
        #expect(abs(t60 - Double(decay)) <= 0.15 * Double(decay), "EDC −60 dB at \(t60) s for decay \(decay) s")
        #expect(abs(t30 - Double(decay)) <= 0.15 * Double(decay), "T30 estimate \(t30) s for decay \(decay) s")
    }

    // MARK: Stability

    @Test func sixtySecondsOfNoiseAtMaximumDecayStayFinite() {
        var p = mb_reverb_default_params()
        p.size = 1
        p.decaySeconds = 10
        p.damping = 0
        p.modDepth = 1
        p.earlyLevel = 1
        let t = TestReverb(p)
        var noise = ReverbNoise(state: 7)
        let block = 512
        let inL = UnsafeMutablePointer<Float>.allocate(capacity: block)
        let inR = UnsafeMutablePointer<Float>.allocate(capacity: block)
        let outL = UnsafeMutablePointer<Float>.allocate(capacity: block)
        let outR = UnsafeMutablePointer<Float>.allocate(capacity: block)
        defer { [inL, inR, outL, outR].forEach { $0.deallocate() } }
        var nonFinite = 0, subnormal = 0
        var peak: Float = 0
        func check(_ y: Float) {
            if !y.isFinite { nonFinite += 1 } else if Self.isSubnormal(y) { subnormal += 1 }
            peak = max(peak, abs(y))
        }
        func pass(seconds: Double, silent: Bool) {
            for _ in 0..<Int(seconds * t.rate) / block {
                for i in 0..<block {
                    inL[i] = silent ? 0 : 0.5 * noise.next()
                    inR[i] = silent ? 0 : 0.5 * noise.next()
                }
                mb_reverb_process(t.r, inL, inR, outL, outR, UInt32(block))
                for i in 0..<block {
                    check(outL[i])
                    check(outR[i])
                }
            }
        }
        pass(seconds: 60, silent: false)
        pass(seconds: 20, silent: true)
        var stateDenormals: UInt64 = 0, stateNonFinite: UInt64 = 0
        mb_reverb_scan_state(t.r, &stateDenormals, &stateNonFinite)
        print(String(format: "Reverb 60 s noise at decay 10 s: output peak %.2f", peak))
        #expect(nonFinite == 0)
        #expect(subnormal == 0)
        #expect(stateNonFinite == 0)
        #expect(stateDenormals == 0)
        #expect(mb_reverb_faults(t.r) == 0)
        #expect(peak > 0.01 && peak < 50)
    }

    @Test func aDecayedTailNeverGoesSubnormal() {
        var p = mb_reverb_default_params()
        p.decaySeconds = 0.2
        p.size = 0
        let t = TestReverb(p)
        var noise = ReverbNoise(state: 11)
        _ = t.run(noise.samples(24_000), noise.samples(24_000))
        let (l, r) = t.run([Float](repeating: 0, count: 480_000), nil)
        var stateDenormals: UInt64 = 0, stateNonFinite: UInt64 = 0
        mb_reverb_scan_state(t.r, &stateDenormals, &stateNonFinite)
        #expect(!(l + r).contains { Self.isSubnormal($0) || !$0.isFinite })
        #expect(stateDenormals == 0)
        #expect(stateNonFinite == 0)
    }

    @Test func nonFiniteInputActsAsSilence() {
        var noise = ReverbNoise(state: 3)
        var clean = noise.samples(4800)
        clean[100] = 0
        clean[200] = 0
        var poisoned = clean
        poisoned[100] = .nan
        poisoned[200] = .infinity
        let a = TestReverb(mb_reverb_default_params()).run(clean, clean)
        let t = TestReverb(mb_reverb_default_params())
        let b = t.run(poisoned, poisoned)
        #expect(a.l == b.l && a.r == b.r)
        #expect(a.l.contains { $0 != 0 })
        #expect(mb_reverb_faults(t.r) == 0)
    }

    @Test(arguments: [8_000.0, 44_100.0, 192_000.0])
    func decayAndStabilityHoldAtEveryRate(rate: Double) {
        var p = Self.dry(decay: 1.5)
        let t = TestReverb(p, rate: rate)
        let n = Int(3.5 * rate)
        var x = [Float](repeating: 0, count: n)
        x[0] = 1
        let (l, r) = t.run(x, x)
        var edc = [Double](repeating: 0, count: n)
        var acc = 0.0
        for i in stride(from: n - 1, through: 0, by: -1) {
            acc += Double(l[i]) * Double(l[i]) + Double(r[i]) * Double(r[i])
            edc[i] = acc
        }
        let at35 = edc.firstIndex { $0 <= acc * pow(10, -3.5) } ?? n
        let at5 = edc.firstIndex { $0 <= acc * pow(10, -0.5) } ?? n
        let t30 = 2 * Double(at35 - at5) / rate
        #expect(abs(t30 - 1.5) <= 0.15 * 1.5, "T30 × 2 = \(t30) s at \(rate) Hz")

        var noise = ReverbNoise(state: 21)
        for (size, decay) in [(Float(0), Float(0.2)), (1, 10)] {
            p = mb_reverb_default_params()
            p.size = size
            p.decaySeconds = decay
            p.modDepth = 1
            p.earlyLevel = 1
            let s = TestReverb(p, rate: rate)
            let m = Int(5 * rate)
            _ = s.run(noise.samples(m), noise.samples(m), block: 512)
            let tail = s.run([Float](repeating: 0, count: m), nil, block: 512)
            var den: UInt64 = 0, bad: UInt64 = 0
            mb_reverb_scan_state(s.r, &den, &bad)
            #expect(den == 0 && bad == 0, "state at \(rate) Hz, size \(size), decay \(decay)")
            #expect(!(tail.l + tail.r).contains { !$0.isFinite || Self.isSubnormal($0) })
            #expect(mb_reverb_faults(s.r) == 0)
        }
    }

    @Test func clearDropsTheTail() {
        let t = TestReverb(mb_reverb_default_params())
        var noise = ReverbNoise(state: 17)
        _ = t.run(noise.samples(9600), noise.samples(9600))
        mb_reverb_clear(t.r)
        let (l, r) = t.run([Float](repeating: 0, count: 4800), nil)
        #expect((l + r).allSatisfy { abs($0) < 1e-6 })
        #expect(mb_reverb_faults(t.r) == 0)
    }

    // MARK: Width

    @Test func widthZeroIsMonoAndWidthOneIsWide() {
        var p = mb_reverb_default_params()
        p.width = 0
        var noise = ReverbNoise(state: 5)
        let inL = noise.samples(96_000), inR = noise.samples(96_000)
        let mono = TestReverb(p).run(inL, inR)
        let peak = mono.l.map { abs($0) }.max() ?? 0
        let diff = zip(mono.l, mono.r).map { abs($0 - $1) }.max() ?? 0
        #expect(peak > 0.01)
        #expect(diff <= 1e-6 * peak, "max |L − R| \(diff) at peak \(peak)")

        p.width = 1
        let wide = TestReverb(p).run(inL, inR)
        let half = wide.l.count / 2
        let a = wide.l[half...], b = wide.r[half...]
        let dot = zip(a, b).reduce(0.0) { $0 + Double($1.0) * Double($1.1) }
        let ea = a.reduce(0.0) { $0 + Double($1) * Double($1) }
        let eb = b.reduce(0.0) { $0 + Double($1) * Double($1) }
        let corr = dot / sqrt(ea * eb)
        #expect(abs(corr) < 0.5, "L/R correlation \(corr) at width 1")
    }

    // MARK: Pre-delay

    @Test func preDelayShiftsTheOnsetByTheSetTime() {
        func onset(_ preMs: Float) -> Int {
            var p = mb_reverb_default_params()
            p.preDelayMs = preMs
            let t = TestReverb(p)
            var x = [Float](repeating: 0, count: 12_000)
            x[0] = 1
            let (l, r) = t.run(x, x)
            return l.indices.first { abs(l[$0]) + abs(r[$0]) > 1e-6 } ?? -1
        }
        let base = onset(0)
        #expect(base >= 0)
        #expect(abs(onset(50) - base - 2400) <= 1, "50 ms pre-delay")
        #expect(abs(onset(150) - base - 7200) <= 1, "150 ms pre-delay")
    }

    // MARK: Parameter changes

    @Test func parameterSweepsAndJumpsAreClickFree() {
        let fs = Float(Self.rate), f: Float = 100
        let n = 8 * Int(Self.rate)
        let fade = Int(0.05 * Self.rate)
        let x: [Float] = (0..<n).map { i in
            let env: Float = i < fade ? 0.5 - 0.5 * cos(Float.pi * Float(i) / Float(fade)) : 1
            return 0.5 * env * sin(2 * Float.pi * f * Float(i) / fs)
        }
        var base = mb_reverb_default_params()
        base.decaySeconds = 1
        let low = MBReverbParams(preDelayMs: 0, size: 0, decaySeconds: 0.2, damping: 0, lowCutHz: 20,
                                 highCutHz: 20_000, width: 0, earlyLevel: 0, modDepth: 0)
        let high = MBReverbParams(preDelayMs: 200, size: 1, decaySeconds: 10, damping: 1, lowCutHz: 1000,
                                  highCutHz: 1000, width: 1, earlyLevel: 1, modDepth: 1)
        func mix(_ a: Float, _ b: Float, _ s: Float) -> Float { a + (b - a) * s }
        func tri(_ t: Float, _ period: Float) -> Float { let u = (t / period).truncatingRemainder(dividingBy: 1); return u < 0.5 ? 2 * u : 2 - 2 * u }
        let t = TestReverb(base)
        let (l, r) = t.run(x, x) { i in
            let s = Float(i) / fs
            if s >= 2 && s < 5 {
                let u = s - 2
                t.set(MBReverbParams(
                    preDelayMs: mix(low.preDelayMs, high.preDelayMs, tri(u, 1.3)),
                    size: tri(u, 1.7),
                    decaySeconds: mix(low.decaySeconds, high.decaySeconds, tri(u, 2.9)),
                    damping: tri(u, 0.9),
                    lowCutHz: mix(low.lowCutHz, high.lowCutHz, tri(u, 1.1)),
                    highCutHz: mix(low.highCutHz, high.highCutHz, tri(u, 2.3)),
                    width: tri(u, 0.7),
                    earlyLevel: tri(u, 0.5),
                    modDepth: tri(u, 1.9)))
            } else if s >= 5 {
                t.set(Int((s - 5) / 0.25) % 2 == 0 ? high : low)
            }
        }
        let start = Int(1.5 * Self.rate)
        let block = 512
        let slope = 2 * Float.pi * f / fs
        var worst: Float = 0
        for y in [l, r] {
            let peaks: [Float] = stride(from: 0, to: n, by: block).map { b in
                y[b..<min(b + block, n)].map { abs($0) }.max() ?? 0
            }
            let bounds: [Float] = peaks.indices.map { b in
                max(10 * slope * (peaks[max(0, b - 4)...min(peaks.count - 1, b + 4)].max() ?? 0), 1e-4)
            }
            for i in max(start, 1)..<n {
                worst = max(worst, abs(y[i] - y[i - 1]) / bounds[i / block])
            }
        }
        print(String(format: "Reverb sweeps: worst sample step %.2f × the click bound", worst))
        #expect(worst <= 1, "a sample step exceeds 10 × the steepest slope of a \(f) Hz tone at the local level")
    }

    // MARK: Real-time

    @Test func processDoesNotAllocate() {
        var p = mb_reverb_default_params()
        let t = TestReverb(p)
        let frames = 128
        let inL = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        let inR = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        let out = UnsafeMutablePointer<Float>.allocate(capacity: 2 * frames)
        defer { [inL, inR, out].forEach { $0.deallocate() } }
        var noise = ReverbNoise(state: 9)
        for i in 0..<frames {
            inL[i] = 0.5 * noise.next()
            inR[i] = 0.5 * noise.next()
        }
        let control = allocations { free(malloc(64)) }
        #expect(control != nil && control! > 0, "the malloc_logger hook must see a control allocation")
        let r = t.r
        var q = MBReverbParams()
        func loop(process: Bool) -> Int? {
            allocations {
                for k in 0..<2000 {
                    if k % 100 == 0 {
                        p.size = Float(k % 700) / 700
                        p.decaySeconds = 0.2 + Float(k % 900) / 100
                        p.lowCutHz = 20 + Float(k % 500)
                        p.highCutHz = 20_000 - Float(k % 1300) * 10
                        p.preDelayMs = Float(k % 1100) / 10
                        mb_reverb_set_params(r, &p)
                    }
                    if process {
                        mb_reverb_process(r, inL, inR, out, out + frames, UInt32(frames))
                    } else {
                        mb_reverb_get_params(r, &q)
                    }
                }
            }
        }
        let baseline = loop(process: false) ?? -1
        let counted = loop(process: true) ?? -1
        print("Reverb allocation probe: \(counted) events with process, \(baseline) with the same loop without it")
        #expect(counted - baseline == 0, "mb_reverb_process allocated \(counted - baseline) times")
    }

    @Test func cpuCostPerBlock() {
        var p = mb_reverb_default_params()
        p.size = 1
        p.decaySeconds = 10
        p.modDepth = 1
        p.earlyLevel = 1
        let t = TestReverb(p)
        let frames = 128
        var noise = ReverbNoise(state: 13)
        let inL = noise.samples(frames), inR = noise.samples(frames)
        var outL = [Float](repeating: 0, count: frames), outR = outL
        let iters = 5000
        var perBlock = 0.0
        inL.withUnsafeBufferPointer { il in
            inR.withUnsafeBufferPointer { ir in
                outL.withUnsafeMutableBufferPointer { ol in
                    outR.withUnsafeMutableBufferPointer { orr in
                        for _ in 0..<200 { mb_reverb_process(t.r, il.baseAddress, ir.baseAddress, ol.baseAddress, orr.baseAddress, UInt32(frames)) }
                        let start = mb_now()
                        for _ in 0..<iters { mb_reverb_process(t.r, il.baseAddress, ir.baseAddress, ol.baseAddress, orr.baseAddress, UInt32(frames)) }
                        perBlock = Double(mb_now() - start) * mb_ticks_to_seconds() / Double(iters)
                    }
                }
            }
        }
        let budget = Double(frames) / Self.rate
        let pct = 100 * perBlock / budget
        print(String(format: "Reverb CPU: %.2f µs per 128-frame block at 48 kHz = %.2f %% of %.0f µs", perBlock * 1e6, pct, budget * 1e6))
        #expect(pct < 10)
    }

    // MARK: Parameters and presets

    @Test func parametersAreClamped() {
        let t = TestReverb(mb_reverb_default_params())
        t.set(MBReverbParams(preDelayMs: 500, size: -1, decaySeconds: .nan, damping: 2, lowCutHz: 1,
                             highCutHz: 90_000, width: .infinity, earlyLevel: -3, modDepth: 7))
        var p = MBReverbParams()
        mb_reverb_get_params(t.r, &p)
        let d = mb_reverb_default_params()
        #expect(p.preDelayMs == 200)
        #expect(p.size == 0)
        #expect(p.decaySeconds == d.decaySeconds)
        #expect(p.damping == 1)
        #expect(p.lowCutHz == 20)
        #expect(p.highCutHz == 20_000)
        #expect(p.width == d.width)
        #expect(p.earlyLevel == 0)
        #expect(p.modDepth == 1)
    }

    @Test func everyReverbPresetHasAKernelPreset() {
        let count = Int32(MBReverbPresetCount.rawValue)
        #expect(Int(count) == ReverbPreset.allCases.count)
        var byKey: [String: MBReverbParams] = [:]
        let t = TestReverb(mb_reverb_default_params())
        for i in 0..<count {
            var p = MBReverbParams()
            #expect(mb_reverb_preset(i, &p))
            let key = String(cString: mb_reverb_preset_key(i))
            #expect(key == ReverbPreset.allCases[Int(i)].rawValue, "C preset \(i) is \(key)")
            byKey[key] = p
            t.set(p)
            var back = MBReverbParams()
            mb_reverb_get_params(t.r, &back)
            #expect(back.preDelayMs == p.preDelayMs && back.size == p.size && back.decaySeconds == p.decaySeconds
                        && back.damping == p.damping && back.lowCutHz == p.lowCutHz && back.highCutHz == p.highCutHz
                        && back.width == p.width && back.earlyLevel == p.earlyLevel && back.modDepth == p.modDepth,
                    "\(key) is within the parameter ranges")
        }
        for preset in ReverbPreset.allCases { #expect(byKey[preset.rawValue] != nil, "\(preset.rawValue)") }
        let decay = { (k: String) in byKey[k]?.decaySeconds ?? 0 }
        #expect(decay("smallRoom") < decay("largeRoom"))
        #expect(decay("largeRoom") < decay("largeHall"))
        #expect(decay("largeHall") < decay("cathedral"))
        var p = MBReverbParams()
        #expect(!mb_reverb_preset(-1, &p))
        #expect(!mb_reverb_preset(count, &p))
        #expect(mb_reverb_preset_key(count) == nil)
    }
}
