import AVFoundation
import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct AppChannelTests {
    /// Runs the app stage for `blocks` × 480 frames reading `source`; returns the last left/right samples.
    private func run(_ s: UnsafeMutablePointer<MBAppStage>, _ source: AVAudioPCMBuffer?, blocks: Int = 20) -> (Float, Float) {
        let f = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let out = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 480)!
        out.frameLength = 480
        mb_app_set_source(s, source.map { UnsafePointer($0.mutableAudioBufferList) })
        for _ in 0..<blocks { mb_app_process(s, out.mutableAudioBufferList, 480) }
        return (out.floatChannelData![0][479], out.floatChannelData![1][479])
    }

    private func source(_ channels: AVAudioChannelCount, _ values: [Float]) -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: channels)!, frameCapacity: 480)!
        b.frameLength = 480
        for c in 0..<Int(channels) { for i in 0..<480 { b.floatChannelData![c][i] = values[c] } }
        return b
    }

    @Test func passesStereoAndAppliesTrimFaderMute() {
        let s = UnsafeMutablePointer<MBAppStage>.allocate(capacity: 1)
        defer { mb_app_deallocate(s); s.deallocate() }
        mb_app_init(s)
        #expect(mb_app_allocate(s, 2, 4096, 48_000))
        let src = source(2, [0.5, -0.25])
        var (l, r) = run(s, src)
        #expect(abs(l - 0.5) < 1e-4 && abs(r + 0.25) < 1e-4, "unity by default")
        mb_app_set(s, 6, -6, false)
        (l, _) = run(s, src)
        #expect(abs(l - 0.5) < 1e-3, "+6 trim −6 fader ≈ unity, got \(l)")
        #expect(abs(20 * log10f(mb_app_peak(s)) - (20 * log10f(0.5) + 6)) < 0.2, "meter is post-trim, pre-fader")
        mb_app_set(s, 0, 0, true)
        (l, r) = run(s, src)
        #expect(l == 0 && r == 0, "mute")
        mb_app_set(s, 0, -95, false)
        (l, _) = run(s, src)
        #expect(l == 0, "fader at −∞")
    }

    @Test func monoSourceFeedsBothSidesAndNoSourceIsSilence() {
        let s = UnsafeMutablePointer<MBAppStage>.allocate(capacity: 1)
        defer { mb_app_deallocate(s); s.deallocate() }
        mb_app_init(s)
        #expect(mb_app_allocate(s, 2, 4096, 48_000))
        let (l, r) = run(s, source(1, [0.3]))
        #expect(abs(l - 0.3) < 1e-4 && abs(r - 0.3) < 1e-4)
        let (l2, r2) = run(s, nil)
        #expect(l2 == 0 && r2 == 0)
    }

    @Test func remoteAppCommands() throws {
        let c = try RemoteCommand.decode(Data(#"{"appSource": "bundle:com.spotify.client", "appDb": 50, "appMuted": true}"#.utf8))
        #expect(c.appSource == "bundle:com.spotify.client" && c.appDb == 10 && c.appMuted == true)
        #expect(throws: RemoteCommand.Invalid.self) { try RemoteCommand.decode(Data(#"{"appSource": "rm -rf"}"#.utf8)) }
        #expect(AppInputSource.from(key: "bundle:com.x", apps: [AudioApp(bundleID: "com.x", name: "X", isPlaying: true)]) == .app(bundleID: "com.x", name: "X"))
        let s = try ChainSettings().applying(patch: ["appChannel": ["trimDb": 40, "eq": ["lowGainDb": -30]]])
        #expect(s.appChannel.trimDb == 12 && s.appChannel.eq.lowGainDb == -12)
    }
}
