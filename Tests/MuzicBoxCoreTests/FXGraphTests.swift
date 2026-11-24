import AVFoundation
import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

/// The echo / reverb part of the engine graph, rendered in manual-rendering realtime mode with the real
/// stage units: delay ─┬→ echo return ─────────────────────────────┐
///                     └→ echo → reverb → reverbIn → FDN → reverb return ┴→ bus
@Suite struct FXGraphTests {
    final class Phase: @unchecked Sendable { var n = 0 }

    struct Result { let out: Float; let reverbReturn: Float }

    static func render(echoReturn: Bool, toReverb: Bool) async throws -> Result {
        _ = StageUnits.register
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.realtime, format: fmt, maximumFrameCount: 512)
        let phase = Phase()
        let src = AVAudioSourceNode(format: fmt) { _, _, frames, abl in
            for b in UnsafeMutableAudioBufferListPointer(abl) {
                let p = b.mData!.assumingMemoryBound(to: Float.self)
                for i in 0..<Int(frames) { p[i] = 0.5 * sinf(Float(phase.n + i) * 0.05) }
            }
            phase.n += Int(frames)
            return noErr
        }
        let echoRetAV = try await AVAudioUnit.instantiate(with: StageUnits.gainDescription, options: [])
        let echoToRevAV = try await AVAudioUnit.instantiate(with: StageUnits.gainDescription, options: [])
        let revRetAV = try await AVAudioUnit.instantiate(with: StageUnits.gainDescription, options: [])
        let reverbAV = try await AVAudioUnit.instantiate(with: StageUnits.reverbDescription, options: [])
        let echoRet = try #require(echoRetAV.auAudioUnit as? GainStageUnit)
        let echoToRev = try #require(echoToRevAV.auAudioUnit as? GainStageUnit)
        let revRet = try #require(revRetAV.auAudioUnit as? GainStageUnit)
        let reverb = try #require(reverbAV.auAudioUnit as? ReverbStageUnit)
        mb_gain_set(echoRet.kernel, 0, !echoReturn)
        mb_gain_set(echoToRev.kernel, 0, !toReverb)
        mb_gain_set(revRet.kernel, 0, false)
        var p = ReverbSettings(preset: .largeHall).kernelParams
        mb_reverb_stage_set_params(reverb.kernel, &p)
        mb_reverb_stage_set_enabled(reverb.kernel, true)
        let delay = AVAudioUnitDelay()
        delay.wetDryMix = 100
        delay.delayTime = 0.02
        delay.feedback = 0

        let bus = AVAudioMixerNode(), reverbIn = AVAudioMixerNode()
        [src, delay, echoRetAV, echoToRevAV, revRetAV, reverbAV, bus, reverbIn].forEach(engine.attach)
        engine.connect(src, to: delay, format: fmt)
        engine.connect(delay, to: [AVAudioConnectionPoint(node: echoRetAV, bus: 0), AVAudioConnectionPoint(node: echoToRevAV, bus: 0)],
                       fromBus: 0, format: fmt)
        engine.connect(echoToRevAV, to: reverbIn, fromBus: 0, toBus: 1, format: fmt)
        engine.connect(reverbIn, to: reverbAV, format: fmt)
        engine.connect(reverbAV, to: revRetAV, format: fmt)
        engine.connect(revRetAV, to: bus, fromBus: 0, toBus: 1, format: fmt)
        engine.connect(echoRetAV, to: bus, fromBus: 0, toBus: 2, format: fmt)
        engine.connect(bus, to: engine.mainMixerNode, format: fmt)
        engine.prepare()
        try engine.start()
        defer { engine.stop() }

        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 256)!
        buf.frameLength = 256
        let renderBlock = engine.manualRenderingBlock
        var peak: Float = 0
        for block in 0..<200 {
            var err: OSStatus = noErr
            let status = renderBlock(256, buf.mutableAudioBufferList, &err)
            #expect(status == .success && err == noErr)
            guard block >= 100 else { continue }
            for c in 0..<2 {
                let d = buf.floatChannelData![c]
                for i in 0..<Int(buf.frameLength) { peak = max(peak, abs(d[i])) }
            }
        }
        #expect(engine.outputConnectionPoints(for: delay, outputBus: 0).count == 2)
        return Result(out: peak, reverbReturn: mb_gain_peak(revRet.kernel))
    }

    @Test func echoHeardOnlyThroughTheReverb() async throws {
        let r = try await Self.render(echoReturn: false, toReverb: true)
        #expect(r.out > 0.01 && r.reverbReturn > 0.01, "out \(r.out), reverb return \(r.reverbReturn)")
    }

    @Test func echoReturnWithoutTheReverbSend() async throws {
        let r = try await Self.render(echoReturn: true, toReverb: false)
        #expect(r.out > 0.1, "out \(r.out)")
        #expect(r.reverbReturn < 1e-4, "nothing reaches the reverb: \(r.reverbReturn)")
    }

    @Test func bothBranchesMutedIsSilent() async throws {
        let r = try await Self.render(echoReturn: false, toReverb: false)
        #expect(r.out < 1e-4, "out \(r.out)")
    }
}
