import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct PEQTests {
    @Test func yamahaDefaultsAndRanges() {
        let e = PEQ()
        #expect(e.bands.map(\.frequency) == [125, 1000, 4000, 10_000])
        #expect(e.low.type == .lowShelf && e.high.type == .highShelf && e.lowMid.type == .peak)
        #expect(PEQ.gainRange == -18...18 && PEQ.qRange == 0.1...16)
        #expect(PEQ.types(forBand: 0).contains(.highPass) && PEQ.types(forBand: 3).contains(.lowPass))
        #expect(!PEQ.types(forBand: 1).contains(.highPass))
    }

    @Test func frequencyGridIsTwelfthOctave() {
        let g = PEQ.gridFrequencies
        #expect(g.first == 20 && g.last == 20_000)
        #expect(g.count == 121, "10 octaves × 12 + 1, got \(g.count)")
        for (a, b) in zip(g, g.dropFirst()) {
            let oct = log2(b / a)
            #expect(abs(oct - 1.0 / 12) < 0.02, "nominal R40 values: \(a) → \(b) is \(oct) oct")
        }
        #expect(PEQ.snapFrequency(1003) == 1000)
        #expect(PEQ.snapFrequency(123) == 125)
        #expect(PEQ.snapFrequency(9_700) == 9_500)
        #expect(PEQ.stepFrequency(1000, by: 1) == 1060)
        #expect(PEQ.snapFrequency(5) == 20 && PEQ.snapFrequency(40_000) == 20_000)
    }

    @Test func clampFixesTypesAndValues() {
        var e = PEQ()
        e.lowMid.type = .highPass
        e.high.type = .highPass
        e.low.gainDb = 40
        e.highMid.q = 100
        e.highMid.frequency = 3333
        let c = e.clamped()
        #expect(c.lowMid.type == .peak && c.high.type == .highShelf)
        #expect(c.low.gainDb == 18 && c.highMid.q == 16 && c.highMid.frequency == 3350)
    }

    @Test func oldThreeBandPresetsMigrate() throws {
        let old = #"{"eq": {"enabled": true, "lowFrequency": 180, "lowGainDb": -2, "midFrequency": 3000, "midGainDb": 2, "midBandwidth": 1.2, "highFrequency": 9000, "highGainDb": 1.5}}"#
        let s = try ChainSettings.decodeLenient(from: Data(old.utf8))
        #expect(s.eq.low == PEQ.Band(type: .lowShelf, frequency: 180, gainDb: -2))
        #expect(s.eq.highMid.frequency == 3000 && s.eq.highMid.gainDb == 2 && abs(s.eq.highMid.q - 1.17) < 0.01)
        #expect(s.eq.lowMid.gainDb == 0)
        #expect(s.eq.high.frequency == 9000 && s.eq.high.gainDb == 1.5)
        // Same response at the old mid band's centre.
        let oldEQ = ChainSettings.EQ(enabled: true, lowFrequency: 180, lowGainDb: -2, midFrequency: 3000, midGainDb: 2,
                                     midBandwidth: 1.2, highFrequency: 9000, highGainDb: 1.5)
        for f in [100.0, 1000, 3000, 12_000] {
            #expect(abs(Response.eqDb(oldEQ, at: f) - Response.peqDb(s.eq, at: f)) < 0.3, "at \(f) Hz")
        }
    }

    @Test func remoteMainEQPatch() throws {
        let c = try RemoteCommand.decode(Data(#"{"mainEQ": {"high": {"type": "lowPass", "frequency": 12345}}, "mainOutMuted": true}"#.utf8))
        #expect(c.mainOutMuted == true)
        let e = try PEQ().applying(patch: c.mainEQPatch!)
        #expect(e.high.type == .lowPass && e.high.frequency == 12_500)
        #expect(throws: (any Error).self) { try PEQ().applying(patch: ["low": ["type": "notch"]]) }
    }
}
