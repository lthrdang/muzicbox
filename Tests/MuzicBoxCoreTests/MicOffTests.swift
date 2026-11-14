import AVFoundation
import CMuzicBoxDSP
import CoreAudio
import Foundation
import Testing
@testable import MuzicBoxCore

/// MIC OFF ("mic eject"): no input device in the I/O, CH 1 fed with silence.
@Suite struct MicOffTests {
    private func makeIO() -> UnsafeMutablePointer<MBIO> {
        let io = UnsafeMutablePointer<MBIO>.allocate(capacity: 1)
        mb_io_init(io)
        return io
    }

    private func free(_ io: UnsafeMutablePointer<MBIO>) {
        mb_io_unbind_engine(io)
        mb_io_deallocate(io)
        io.deallocate()
    }

    @Test func allocateWithoutInputs() {
        let io = makeIO()
        defer { free(io) }
        // MIC OFF, no tap: output-only I/O is valid.
        #expect(mb_io_allocate(io, 0, false, 0, 1, 0, 0, 4096, 48_000))
        #expect(io.pointee.inputChannels == 0 && io.pointee.capture.abl == nil)
        // MIC ON needs the mic's channels in the capture.
        #expect(!mb_io_allocate(io, 0, true, 0, 1, 0, 0, 4096, 48_000))
        #expect(!mb_io_allocate(io, 2, true, 2, 1, 0, 0, 4096, 48_000))
        // MIC OFF + tap: only the tap's channels; the mic offset is ignored.
        #expect(mb_io_allocate(io, 2, false, 99, 1, 0, 2, 4096, 48_000))
        #expect(!mb_io_allocate(io, 0, false, 0, 1, 0, 2, 4096, 48_000), "tap channels must exist")
        #expect(!mb_io_allocate(io, 0, false, 0, 0, 0, 0, 4096, 48_000), "engine still needs ≥ 1 mic channel")
    }

    /// Output-only render: no AudioUnitRender (there is no AUHAL here at all — a call would fail and
    /// count an input error), the engine gets zeros on the mic view, and the outputs are silent.
    @Test func renderWithoutInputServesSilence() throws {
        let io = makeIO()
        defer { free(io) }
        let frames: UInt32 = 256
        #expect(mb_io_allocate(io, 0, false, 0, 1, 0, 0, 4096, 48_000))
        // Garbage in the silence buffer must not reach the engine.
        let silence = io.pointee.micSilence.storage!
        for i in 0..<Int(frames) { silence[i] = 0.7 }

        let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let mono = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.realtime, format: stereo, maximumFrameCount: 4096)
        #expect(mb_io_bind_engine(io, engine, mono))
        engine.connect(engine.inputNode, to: engine.mainMixerNode, format: mono)
        engine.prepare()
        try engine.start()
        defer { engine.stop() }

        let out = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: frames)!
        out.frameLength = frames
        for c in 0..<2 { for i in 0..<Int(frames) { out.floatChannelData![c][i] = 0.5 } }
        var flags = AudioUnitRenderActionFlags()
        var ts = AudioTimeStamp()
        ts.mFlags = .sampleTimeValid
        for cycle in 0..<4 {
            ts.mSampleTime = Double(cycle) * Double(frames)
            _ = mb_io_render(io, &flags, &ts, 0, frames, out.mutableAudioBufferList)
        }

        #expect(mb_io_input_errors(io) == 0, "AudioUnitRender must not be called without inputs")
        #expect(mb_io_render_errors(io) == 0)
        #expect(mb_io_cycles(io) == 4)
        let mic = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: mb_io_mic_view(io)!))
        #expect(mic.count == 1)
        let m = mic[0].mData!.assumingMemoryBound(to: Float.self)
        #expect((0..<Int(frames)).allSatisfy { m[$0] == 0 }, "mic view is silence")
        #expect(mb_io_app_view(io)!.pointee.mNumberBuffers == 0, "no app channels")
        for c in 0..<2 {
            #expect((0..<Int(frames)).allSatisfy { out.floatChannelData![c][$0] == 0 }, "outputs silent (ch \(c))")
        }
    }

    @Test func aggregateWithoutMic() throws {
        func subs(_ d: [String: Any]) -> [String] {
            (d[kAudioAggregateDeviceSubDeviceListKey] as? [[String: Any]] ?? []).compactMap { $0[kAudioSubDeviceUIDKey] as? String }
        }
        // MIC OFF: only the output (+ sub); the tap still joins.
        let off = AggregateDevice.description(uid: "u", inputUID: nil, outputUID: "out", tapUID: "tap", subUID: "sub")
        #expect(subs(off) == ["out", "sub"])
        #expect((off[kAudioAggregateDeviceTapListKey] as? [[String: Any]])?.first?[kAudioSubTapUIDKey] as? String == "tap")
        #expect(off[kAudioAggregateDeviceClockDeviceKey] as? String == "out")
        // Tap auto-start must stay off: with it on, the aggregate only runs while a tapped app plays, so
        // with no app audio the whole mixer (mic included) stood still.
        #expect(off[kAudioAggregateDeviceTapAutoStartKey] as? Int == 0)
        // MIC ON: mic after the output; same device is not listed twice.
        #expect(subs(AggregateDevice.description(uid: "u", inputUID: "mic", outputUID: "out", tapUID: nil, subUID: nil)) == ["out", "mic"])
        #expect(subs(AggregateDevice.description(uid: "u", inputUID: "out", outputUID: "out", tapUID: "tap", subUID: nil)) == ["out"])
        #expect(AggregateDevice.description(uid: "u", inputUID: nil, outputUID: "out", tapUID: nil, subUID: "sub")[kAudioAggregateDeviceTapListKey] == nil)
    }

    private func device(_ name: String, inputs: Int, outputs: Int) -> AudioDevice {
        AudioDevice(id: 1, uid: name, name: name, manufacturer: "", transport: .usb, inputChannels: inputs, outputChannels: outputs,
                    nominalSampleRate: 48_000, availableSampleRates: [48_000...48_000], bufferFrameSize: 128,
                    bufferFrameSizeRange: nil, inputLatencyFrames: 0, outputLatencyFrames: 0, inputSafetyOffset: 0,
                    outputSafetyOffset: 0, inputStreamLatency: 0, outputStreamLatency: 0, isHidden: false)
    }

    @Test func warnsWhenAnAggregateMemberHasInputs() {
        #expect(AudioEngineManager.micOffWarning(output: device("Speakers", inputs: 0, outputs: 2), sub: nil) == nil)
        let w = AudioEngineManager.micOffWarning(output: device("USB Interface", inputs: 2, outputs: 2),
                                                 sub: device("Sub", inputs: 0, outputs: 2))
        #expect(w?.contains("USB Interface") == true && w?.contains("Sub") == false)
        #expect(AudioEngineManager.micOffWarning(output: device("Spk", inputs: 0, outputs: 2), sub: device("Sub amp", inputs: 1, outputs: 2))?
            .contains("Sub amp") == true)
    }

    @Test func remoteMicCommand() throws {
        #expect(try RemoteCommand.decode(Data(#"{"micEnabled": false}"#.utf8)).micEnabled == false)
        #expect(try RemoteCommand.decode(Data(#"{"micEnabled": true}"#.utf8)).micEnabled == true)
        #expect(try RemoteCommand.decode(Data(#"{"muted": true}"#.utf8)).micEnabled == nil)
        #expect(throws: RemoteCommand.Invalid.self) { try RemoteCommand.decode(Data(#"{"micEnabled": 0}"#.utf8)) }
        #expect(throws: RemoteCommand.Invalid.self) { try RemoteCommand.decode(Data(#"{"micEnabled": "off"}"#.utf8)) }
    }
}
