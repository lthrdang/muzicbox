import Testing
@testable import MuzicBoxCore

@MainActor @Suite struct RemoveChannelTests {
    private func engine() -> AudioEngineManager {
        let e = AudioEngineManager(devices: DeviceManager(listen: false))
        e.channelRouting[0] = ChannelRouting(source: .interface(firstChannel: 0, stereo: false), faderDb: -12, muted: true, solo: true)
        e.channelRouting[1] = ChannelRouting(source: .app(.allApps), faderDb: -3)
        e.mixer.channels[0].name = "Vocal"
        e.mixer.channels[0].eq.low.gainDb = 6
        e.mixer.channels[0].notches = [ChainSettings.FixedNotch(frequency: 1000, depthDb: -12, q: 30)]
        e.mixer.setFeedback(true, channel: 0)
        e.mixer.setAutotune(true, channel: 0)
        return e
    }

    @Test func removingClearsTheStripButKeepsItsMute() async {
        let e = engine()
        e.learning[0] = true
        await e.removeChannel(0)
        #expect(e.channelRouting[0] == ChannelRouting(muted: true))
        #expect(e.mixer.channels[0] == MixerSettings.blankChannel(0))
        #expect(e.mixer.feedbackChannels.isEmpty && e.mixer.tuneChannels.isEmpty)
        #expect(!e.learning[0] && e.channelStatus[0] == nil)
        #expect(!e.isRunning, "a stopped engine stays stopped")
    }

    @Test func removingLeavesTheOtherChannelsAndBusesAlone() async {
        let e = engine()
        let routing = e.channelRouting, mixer = e.mixer
        await e.removeChannel(0)
        #expect(Array(e.channelRouting.dropFirst()) == Array(routing.dropFirst()))
        #expect(Array(e.mixer.channels.dropFirst()) == Array(mixer.channels.dropFirst()))
        #expect(e.mixer.reverb == mixer.reverb && e.mixer.echo == mixer.echo && e.mixer.limiter == mixer.limiter)
    }

    @Test func removingAnEmptyOrUnknownChannelDoesNothing() async {
        let e = engine()
        e.mixer.channels[4].eq.low.gainDb = 3
        let routing = e.channelRouting, mixer = e.mixer
        for i in [4, -1, 8] { await e.removeChannel(i) }
        #expect(e.channelRouting == routing && e.mixer == mixer)
    }

    @Test func removalIsReportedOnceForSaving() async {
        let e = engine()
        var saved: [[ChannelRouting]] = []
        e.onRoutingChange = { saved.append($0) }
        await e.removeChannel(1)
        #expect(saved.count == 1 && saved.first?[1].source.isOff == true)
    }

    @Test func blankChannelsAreNeutral() {
        for i in 0..<MixerSettings.channelCount {
            var expected = ChannelSettings()
            expected.name = "CH \(i + 1)"
            #expect(MixerSettings.blankChannel(i) == expected)
        }
    }
}
