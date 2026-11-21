import Testing
@testable import MuzicBox

@Suite struct MeterBallisticsTests {
    private func run<T>(_ state: inout T, frames: Int, rate: Double, target: Double,
                        step: (inout T, Double, Double) -> Double) -> Double {
        var v = 0.0
        for _ in 0..<frames { v = step(&state, target, 1 / rate) }
        return v
    }

    @Test func releaseAttacksInstantly() {
        var r = MeterRelease(value: -60, perSecond: 20)
        #expect(r.step(to: -6, dt: 1.0 / 60) == -6)
    }

    @Test func releaseFallsTwentyDbPerSecond() {
        var r = MeterRelease(value: 0, perSecond: 20)
        let v = run(&r, frames: 60, rate: 60, target: -60) { $0.step(to: $1, dt: $2) }
        #expect(abs(v - -20) < 1e-9)
    }

    @Test func releaseStopsAtTarget() {
        var r = MeterRelease(value: 0, perSecond: 20)
        #expect(r.step(to: -10, dt: 5) == -10)
    }

    @Test(arguments: [60.0, 120.0, 144.0])
    func releaseIsFrameRateIndependent(rate: Double) {
        var r = MeterRelease(value: 0, perSecond: 20)
        let v = run(&r, frames: Int(rate * 1.5), rate: rate, target: -60) { $0.step(to: $1, dt: $2) }
        #expect(abs(v - -30) < 1e-6)
    }

    @Test func releaseIgnoresNegativeTime() {
        var r = MeterRelease(value: -3, perSecond: 20)
        #expect(r.step(to: -60, dt: -1) == -3)
    }

    @Test func holdStaysForHoldTime() {
        var h = MeterPeakHold(value: -60, perSecond: 20, holdSeconds: 1.5)
        _ = h.step(to: -3, dt: 0)
        let v = run(&h, frames: 89, rate: 60, target: -60) { $0.step(to: $1, dt: $2) }
        #expect(v == -3)
    }

    @Test(arguments: [60.0, 120.0])
    func holdThenFalls(rate: Double) {
        var h = MeterPeakHold(value: -60, perSecond: 20, holdSeconds: 1.5)
        _ = h.step(to: 0, dt: 0)
        let v = run(&h, frames: Int(rate * 2), rate: rate, target: -60) { $0.step(to: $1, dt: $2) }
        #expect(abs(v - -10) < 1e-6)
    }

    @Test func holdSplitsTheBoundaryFrame() {
        var h = MeterPeakHold(value: 0, perSecond: 20, holdSeconds: 1.5)
        #expect(h.step(to: -60, dt: 1.4) == 0)
        #expect(abs(h.step(to: -60, dt: 0.2) - -2) < 1e-9)
    }

    @Test func newPeakRestartsHold() {
        var h = MeterPeakHold(value: 0, perSecond: 20, holdSeconds: 1.5)
        _ = h.step(to: -60, dt: 2)
        #expect(h.value == -10)
        #expect(h.step(to: -5, dt: 1.0 / 60) == -5)
        #expect(h.step(to: -60, dt: 1.4) == -5)
    }

    @Test func holdNeverFallsBelowTarget() {
        var h = MeterPeakHold(value: 0, perSecond: 20, holdSeconds: 1.5)
        #expect(h.step(to: -4, dt: 10) == -4)
    }

    @Test func barRatesMatchTwentyDbPerSecond() {
        #expect(abs(MeterBallistics.levelFallPerSecond * 60 - 20) < 1e-9)
        #expect(abs(MeterBallistics.grFallPerSecond * 20 - 20) < 1e-9)
    }
}
