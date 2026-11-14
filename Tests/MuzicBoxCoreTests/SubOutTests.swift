import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct SubOutTests {
    /// Feeds a sine of `hz` (amplitude 0.5) to both main channels for 1 s; returns steady-state
    /// RMS (dB) of the sub output and of main L (after the optional main high-pass).
    private func measure(_ s: UnsafeMutablePointer<MBSubStage>, hz: Double, invertCheck: Bool = false) -> (sub: Double, main: Double) {
        let sr = 48_000.0, n = 48_000, block = 256
        var l = [Float](repeating: 0, count: block), r = l, a = l, b = l
        var subSq = 0.0, mainSq = 0.0, count = 0
        var t = 0
        while t < n {
            for i in 0..<block {
                let v = Float(0.5 * sin(2 * .pi * hz * Double(t + i) / sr))
                l[i] = v; r[i] = v
            }
            l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                a.withUnsafeMutableBufferPointer { ap in b.withUnsafeMutableBufferPointer { bp in
                    mb_sub_process(s, lp.baseAddress, rp.baseAddress, ap.baseAddress, bp.baseAddress, UInt32(block))
                }}
            }}
            if t > n / 2 {
                for i in 0..<block { subSq += Double(a[i] * a[i]); mainSq += Double(l[i] * l[i]); count += 1 }
            }
            t += block
        }
        let ref = 0.5 * 0.5 / 2   // RMS² of the input sine
        return (10 * log10(max(1e-20, subSq / Double(count)) / ref), 10 * log10(max(1e-20, mainSq / Double(count)) / ref))
    }

    private func make(_ configure: (UnsafeMutablePointer<MBSubStage>) -> Void) -> UnsafeMutablePointer<MBSubStage> {
        let s = UnsafeMutablePointer<MBSubStage>.allocate(capacity: 1)
        mb_sub_init(s)
        configure(s)
        mb_sub_reset(s, 48_000)
        return s
    }

    @Test func crossoverSplitsBands() {
        let s = make { mb_sub_set($0, true, 100, true, false, 30, false, 0, 0, false) }
        defer { s.deallocate() }
        let low = measure(s, hz: 40)
        mb_sub_reset(s, 48_000)
        let high = measure(s, hz: 1000)
        mb_sub_reset(s, 48_000)
        let at = measure(s, hz: 100)
        #expect(abs(low.sub) < 1, "sub passes 40 Hz: \(low.sub)")
        #expect(high.sub < -40, "sub rejects 1 kHz: \(high.sub)")
        #expect(abs(high.main) < 0.5, "main passes 1 kHz: \(high.main)")
        #expect(low.main < -20, "main high-passed at 40 Hz: \(low.main)")
        #expect(abs(at.sub + 6) < 0.5 && abs(at.main + 6) < 0.5, "LR4: both −6 dB at the crossover (\(at.sub), \(at.main))")
    }

    @Test func mainUntouchedWithoutHighPassOrWhenDisabled() {
        let s = make { mb_sub_set($0, true, 100, false, false, 30, false, 0, 0, false) }
        defer { s.deallocate() }
        #expect(abs(measure(s, hz: 40).main) < 0.1)
        mb_sub_set(s, false, 100, true, false, 30, false, 0, 0, false)
        mb_sub_reset(s, 48_000)
        let off = measure(s, hz: 40)
        #expect(abs(off.main) < 0.1 && off.sub < -100, "disabled: main dry, sub silent")
    }

    @Test func subsonicLevelEqPolarityDelay() {
        let s = make { mb_sub_set($0, true, 120, false, true, 40, false, 0, -6, false) }
        defer { s.deallocate() }
        #expect(measure(s, hz: 15).sub < -20, "subsonic cuts 15 Hz")
        mb_sub_reset(s, 48_000)
        let lv = measure(s, hz: 70).sub
        #expect(lv < -6 && lv > -7.5, "level −6 dB (plus ~1 dB of filter slope at 70 Hz): \(lv)")
        mb_sub_set_eq(s, 0, 70, 6, 1.4)
        mb_sub_reset(s, 48_000)
        let eqv = measure(s, hz: 70).sub
        #expect(abs(eqv - lv - 6) < 0.5, "EQ +6 dB at 70 Hz: \(eqv) vs \(lv)")

        // Polarity + delay on an impulse.
        let p = make { mb_sub_set($0, true, 200, false, false, 30, true, 1, 0, false) }
        defer { p.deallocate() }
        var l = [Float](repeating: 0, count: 256), r = l, a = l
        l[0] = 1; r[0] = 1
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in a.withUnsafeMutableBufferPointer { ap in
            mb_sub_process(p, lp.baseAddress, rp.baseAddress, ap.baseAddress, nil, 256)
        }}}
        let firstNonZero = a.firstIndex { abs($0) > 1e-12 } ?? -1
        #expect(firstNonZero == 48, "1 ms delay = 48 samples, got \(firstNonZero), \(Array(a.prefix(4)))")
        #expect((a.max { abs($0) < abs($1) } ?? 0) < 0, "inverted polarity")
    }

    @Test func settingsClampAndLenientDecode() {
        var s = SubOutSettings()
        s.crossoverHz = 500; s.delayMs = -3; s.eq1.gainDb = 40
        let c = s.clamped()
        #expect(c.crossoverHz == 200 && c.delayMs == 0 && c.eq1.gainDb == 12)
        let d = SubOutSettings.decodeLenient(Data(#"{"enabled": true, "crossoverHz": 80}"#.utf8))
        #expect(d?.enabled == true && d?.crossoverHz == 80 && d?.subsonicHz == 30)
    }
}

@Suite struct SubRemoteTests {
    @Test func remoteSubPatchAndDecode() throws {
        let c = try RemoteCommand.decode(Data(#"{"sub": {"enabled": true, "crossoverHz": 999, "eq1": {"gainDb": 3}}, "subDevice": ""}"#.utf8))
        #expect(c.subDevice == "")
        let s = try SubOutSettings().applying(patch: c.subPatch!)
        #expect(s.enabled && s.crossoverHz == 200 && s.eq1.gainDb == 3 && s.eq1.frequency == 50)
        #expect(throws: RemoteCommand.Invalid.self) { try RemoteCommand.decode(Data(#"{"sub": 5}"#.utf8)) }
    }
}
