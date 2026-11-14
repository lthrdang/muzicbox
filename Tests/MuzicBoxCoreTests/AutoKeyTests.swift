import CMuzicBoxDSP
import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct AutoKeyTests {
    // MARK: Lock → autotune settings

    @Test(arguments: TuneScale.allCases)
    func lockMapsKeyAndScale(current: TuneScale) {
        for minor in [false, true] {
            var t = ChainSettings.AutoTune()
            t.enabled = true
            t.autoKey = true
            t.key = 3
            t.scale = current
            t.retuneMs = 25
            t.amountPercent = 70
            t.mixPercent = 80
            t.hardTune = true
            let out = AutoKey.applying(KeyStabilizer.Lock(key: 9, minor: minor), to: t)
            let expected: TuneScale
            switch current {
            case .majorPentatonic, .minorPentatonic: expected = minor ? .minorPentatonic : .majorPentatonic
            case .chromatic, .major, .minor: expected = minor ? .minor : .major
            }
            #expect(out.key == 9, "\(current) minor=\(minor)")
            #expect(out.scale == expected, "\(current) minor=\(minor) → \(out.scale)")
            #expect(AutoKey.scale(for: KeyStabilizer.Lock(key: 9, minor: minor), current: current) == expected)
            // Everything else is untouched.
            var rest = out
            rest.key = t.key
            rest.scale = t.scale
            #expect(rest == t)
        }
    }

    @Test func lockKeyIsWrappedAndIdempotent() {
        var t = ChainSettings.AutoTune()
        t.scale = .major
        let once = AutoKey.applying(KeyStabilizer.Lock(key: 14, minor: false), to: t)
        #expect(once.key == 2)
        #expect(AutoKey.applying(KeyStabilizer.Lock(key: 2, minor: false), to: once) == once, "already equal → no change")
    }

    @Test func autoKeyChannelsRespectTheTuneLimit() {
        var m = MixerSettings()
        for i in m.channels.indices { m.channels[i].autotune.enabled = false }
        for i in [1, 3, 5] { m.channels[i].autotune.enabled = true; m.channels[i].autotune.autoKey = true }
        #expect(AutoKey.channels(in: m) == [1, 3], "only the first two autotune channels run")
        m.channels[3].autotune.autoKey = false
        #expect(AutoKey.channels(in: m) == [1])
        m.channels[1].autotune.enabled = false
        #expect(AutoKey.channels(in: m) == [5], "CH 6 is now among the first two")
    }

    // MARK: Labels

    @Test func labels() {
        let s = KeySnapshot(status: .locked, key: 6, minor: false, confidence: 0.8, lockedKey: 9, lockedMinor: true)
        #expect(s.lock == KeyStabilizer.Lock(key: 9, minor: true))
        #expect(s.lockedLabel?.note == "A" && s.lockedLabel?.minor == true && s.lockedLabel?.mode == KeySnapshot.modeLabel(minor: true))
        #expect(s.estimateLabel?.note == "F♯")
        #expect(KeySnapshot.noteName(-1) == "B" && KeySnapshot.noteName(12) == "C")
        #expect(KeySnapshot.logName(key: 9, minor: true) == "A minor")
        #expect(KeySnapshot.off.lock == nil && KeySnapshot.listening.estimateLabel == nil)
    }

    // MARK: Presets

    @Test func autoKeyRoundTripsAndOldPresetsDecode() throws {
        var m = MixerSettings()
        m.channels[0].autotune.enabled = true
        m.channels[0].autotune.autoKey = true
        let data = try JSONEncoder().encode(m)
        #expect(try MixerSettings.decodeLenient(from: data) == m)
        #expect(try JSONDecoder().decode(MixerSettings.self, from: data).channels[0].autotune.autoKey)

        // A scene saved before the field existed.
        var obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var chans = try #require(obj["channels"] as? [[String: Any]])
        var tune = try #require(chans[0]["autotune"] as? [String: Any])
        tune.removeValue(forKey: "autoKey")
        tune["key"] = 4
        chans[0]["autotune"] = tune
        obj["channels"] = chans
        let old = try MixerSettings.decodeLenient(from: JSONSerialization.data(withJSONObject: obj))
        #expect(old.channels[0].autotune.enabled && !old.channels[0].autotune.autoKey && old.channels[0].autotune.key == 4)

        // The single-channel format too.
        let legacy = #"{"autotune": {"enabled": true, "key": 2, "scale": "minor"}}"#
        let c = try ChainSettings.decodeLenient(from: Data(legacy.utf8))
        #expect(c.autotune.enabled && !c.autotune.autoKey && c.autotune.key == 2 && c.autotune.scale == .minor)
    }

    @Test func detectedKeyDoesNotMarkThePresetModified() {
        var preset = MixerSettings()
        preset.channels[0].autotune.enabled = true
        preset.channels[0].autotune.autoKey = true
        preset.channels[0].autotune.scale = .chromatic
        var live = preset
        live.channels[0].autotune = AutoKey.applying(KeyStabilizer.Lock(key: 9, minor: true), to: live.channels[0].autotune)
        #expect(live != preset)
        #expect(live.matchesIgnoringDetectedKey(preset) && preset.matchesIgnoringDetectedKey(live))

        // Pentatonic vs not is the user's choice: it counts.
        var penta = live
        penta.channels[0].autotune.scale = .minorPentatonic
        #expect(!penta.matchesIgnoringDetectedKey(preset))
        // Any other edit counts.
        var edited = live
        edited.channels[0].autotune.retuneMs = 10
        #expect(!edited.matchesIgnoringDetectedKey(preset))
        // Without auto key the key is a user edit.
        var manual = preset
        manual.channels[0].autotune.autoKey = false
        var manualLive = manual
        manualLive.channels[0].autotune.key = 5
        #expect(!manualLive.matchesIgnoringDetectedKey(manual))
        // Turning auto key on/off is an edit.
        var off = preset
        off.channels[0].autotune.autoKey = false
        #expect(!off.matchesIgnoringDetectedKey(preset))
    }

    // MARK: Remote

    @Test func remoteTuneAutoPatch() throws {
        let c = try RemoteCommand.decode(Data(#"{"channels": {"0": {"tuneAuto": true}}}"#.utf8))
        let p = try #require(c.channels[0])
        #expect(p.bools["tuneAuto"] == true)
        var m = MixerSettings()
        var r = ChannelRouting.defaults()
        #expect(try p.apply(channel: 0, mixer: &m, routing: &r).isEmpty)
        #expect(m.channels[0].autotune.autoKey)
        let one = try RemoteCommand.decode(Data(#"{"cmd": "channel", "ch": 0, "param": "tuneAuto", "value": false}"#.utf8))
        try #require(one.channels[0]).apply(channel: 0, mixer: &m, routing: &r)
        #expect(!m.channels[0].autotune.autoKey)
        #expect(throws: RemoteCommand.Invalid.self) { try RemoteCommand.decode(Data(#"{"channels": {"0": {"tuneAuto": 1}}}"#.utf8)) }

        // The old single-channel settings patch carries it as part of `autotune`.
        _ = try RemoteLegacy.apply(patch: ["autotune": ["autoKey": true]], to: &m)
        #expect(m.channels[0].autotune.autoKey)
        #expect(RemoteLegacy.chain(from: m).autotune.autoKey)
    }

    @Test func remoteStateEncodesTuneAutoAndKey() throws {
        var st = RemoteState(run: "running", runError: nil, muted: false, masterDb: -20, channelDb: 0, channelMuted: false,
                             learning: false, latencyMs: 5, input: "In", output: "Out", preset: "Mặc định", presets: [],
                             modified: false, settings: RemoteLegacy.chain(from: MixerSettings()))
        var m = MixerSettings()
        m.channels[0].autotune.autoKey = true
        st.channels = RemoteState.channels(mixer: m, routing: ChannelRouting.defaults(appSource: .allApps))
        st.key = RemoteState.Key(KeySnapshot(status: .locked, key: 2, minor: false, confidence: 0.876,
                                             lockedKey: 9, lockedMinor: true))
        let obj = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(st)) as? [String: Any])
        let chans = try #require(obj["channels"] as? [[String: Any]])
        #expect(chans[0]["tuneAuto"] as? Bool == true && chans[1]["tuneAuto"] as? Bool == false)
        let key = try #require(obj["key"] as? [String: Any])
        #expect(key["status"] as? String == "locked")
        #expect(key["key"] as? Int == 2 && key["minor"] as? Bool == false && key["name"] as? String == "D")
        #expect(key["lockedKey"] as? Int == 9 && key["lockedMinor"] as? Bool == true && key["lockedName"] as? String == "A")
        #expect(abs((key["confidence"] as? Double ?? 0) - 0.88) < 1e-4, "rounded to 2 decimals")
        #expect(try JSONDecoder().decode(RemoteState.self, from: JSONEncoder().encode(st)) == st)

        let idle = RemoteState.Key()
        #expect(idle.status == "off" && idle.key == nil && idle.lockedKey == nil && idle.name == "")
        #expect(RemoteState.Key(.noSource).status == "noSource")
    }

    // MARK: Tracker core (real mixer key ring, injected clock)

    /// Renders a 12 kHz signal into a test mixer at 48 kHz (each sample held for 4 frames) through a
    /// key-source strip, draining the key ring into `core` every ~100 ms of audio. `now` = audio time.
    /// Returns the audio times at which the lock changed.
    private func feed(_ signal: [Float], into core: KeyTrackerCore, mixer t: TestMixer, startTime: Double) -> [Double] {
        let cap = TestCapture(channels: 1, frames: 512)
        let block = 480   // 10 ms
        let total = signal.count * Int(MB_KEY_DECIMATION)
        var done = 0
        var changes: [Double] = []
        while done < total {
            let n = min(block, total - done)
            for i in 0..<n { cap.data[0][i] = signal[(done + i) / Int(MB_KEY_DECIMATION)] }
            mb_mixer_process(t.m, cap.list, UInt32(n))
            done += n
            if done % 4800 == 0 || done == total {
                let now = startTime + Double(done) / 48_000
                let changed = core.drain(writePos: mb_mixer_key_write_pos(t.m), now: now) { from, dst, count in
                    mb_mixer_key_read(t.m, from, dst, count)
                }
                if changed { changes.append(now) }
            }
        }
        return changes
    }

    @Test func trackerCoreLocksOnTheMixerKeyRingAndDropsTheLockOnSilence() {
        let t = TestMixer { t in
            _ = mb_mixer_set_source(t.m, 0, 0, 1)
            mb_strip_set_key_source(t.strip(0), true)
        }
        let core = KeyTrackerCore(sampleRate: mb_mixer_key_rate(t.m))
        core.start(at: mb_mixer_key_write_pos(t.m))
        #expect(core.snapshot.status == .listening && core.snapshot.lock == nil)

        let song = KeySynth.song(tonic: 7, minor: false, degrees: KeyDetectorTests.I_IV_V_I, seconds: 24, seed: 11)
        let changes = feed(song, into: core, mixer: t, startTime: 0)
        let snap = core.snapshot
        print("auto-key | G major through the mixer: lock changes at \(changes.map { String(format: "%.1f s", $0) }) → "
              + (snap.lockedKey.map { KeySnapshot.logName(key: $0, minor: snap.lockedMinor) } ?? "none")
              + String(format: ", confidence %.2f", snap.confidence))
        #expect(snap.status == .locked)
        #expect(snap.lock?.noteSet == 7, "G major note set")
        #expect(changes.first.map { $0 <= 20 } == true, "first lock within 20 s")
        #expect(snap.key != nil && snap.confidence >= KeyStabilizer.defaultMinConfidence)

        // A pause longer than the detector's silence reset: a new song is starting.
        let silence = [Float](repeating: 0, count: Int(3.5 * KeySynth.rate))
        let after = feed(silence, into: core, mixer: t, startTime: 24)
        #expect(after.count == 1, "lock dropped once")
        #expect(core.snapshot.status == .listening && core.snapshot.lock == nil && core.snapshot.key == nil)
    }

    @Test func trackerCoreSkipsAheadWhenBehindAndResets() {
        let core = KeyTrackerCore(sampleRate: KeySynth.rate, ringSize: 1024)
        core.start(at: 0)
        var firstRead: UInt64?
        var total: UInt64 = 0
        let changed = core.drain(writePos: 10_000, now: 1) { from, dst, count in
            if firstRead == nil { firstRead = from }
            total += UInt64(count)
            for i in 0..<Int(count) { dst[i] = 0 }
        }
        #expect(!changed)
        #expect(firstRead == 10_000 - 512, "kept only the newest half ring")
        #expect(total == 512 && core.readPos == 10_000)
        // Nothing new: nothing read.
        _ = core.drain(writePos: 10_000, now: 2) { _, _, _ in Issue.record("no read expected") }
        #expect(core.reset() == false, "no lock to drop")
        #expect(core.snapshot == KeySnapshot.listening)
    }

    @Test func trackerStartsAndStopsOnAMixer() {
        let t = TestMixer { t in _ = mb_mixer_set_source(t.m, 0, 0, 1) }
        let tracker = KeyTracker(mixer: t.m) { _ in }
        tracker.start()
        let cap = TestCapture(channels: 1, frames: 512)
        for _ in 0..<20 { mb_mixer_process(t.m, cap.list, 480) }
        tracker.reset()
        tracker.stop()   // synchronous: the mixer may be freed after this
    }
}
