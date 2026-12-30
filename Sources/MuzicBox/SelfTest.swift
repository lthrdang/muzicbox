import AVFoundation
import AppKit
import Foundation
import MuzicBoxCore

/// `MuzicBox --selftest [seconds] [--in <name>] [--out <name>] [--buffer <frames>] [--precomp] [--micoff]
///  [--app <bundle id>|all] [--sub <name>] [--subaux] [--monitor <name>] [--autotune|--hardtune|--autokey]`
///
/// Runs the real engine headless and ALWAYS MUTED (the output stage writes silence), printing
/// meters and glitch counters once a second. Lets the pipeline be checked without making sound.
/// Run it through the app bundle so macOS attributes mic permission to MuzicBox:
///   open -W --stdout /tmp/selftest.txt build/MuzicBox.app --args --selftest 30
/// `--micoff`: MIC OFF — the mic device must stay closed; every line reports its IsRunningSomewhere.
@MainActor
enum SelfTest {
    static func run(arguments: [String]) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        // Headless: no Dock icon (otherwise a window-less app looks hung and gets force-quit).
        NSApplication.shared.setActivationPolicy(.prohibited)
        signal(SIGTERM) { _ in print("SELFTEST: got SIGTERM — stopped from outside"); exit(2) }
        func value(after flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        let seconds = value(after: "--selftest").flatMap(Int.init) ?? 20
        let devices = DeviceManager()
        if let name = value(after: "--in"),
           let d = devices.inputDevices.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) {
            devices.selectedInputUID = d.uid
        }
        if let name = value(after: "--out"),
           let d = devices.outputDevices.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) {
            devices.selectedOutputUID = d.uid
        }
        let engine = AudioEngineManager(devices: devices)
        engine.isMuted = true
        engine.requiresMicPermission = false
        if let b = value(after: "--buffer").flatMap(UInt32.init) { engine.bufferSize = b }
        let presetName = value(after: "--preset") ?? PresetStore.defaultPresetName
        if let p = PresetStore().preset(named: presetName) { engine.mixer = p.mixer }
        if arguments.contains("--autotune") { engine.mixer.channels[0].autotune.enabled = true }
        // `--autokey`: CH 1 autotune follows the detected key of the app channels (use with `--app`).
        if arguments.contains("--autokey") {
            engine.mixer.channels[0].autotune.enabled = true
            engine.mixer.channels[0].autotune.autoKey = true
        }
        if arguments.contains("--hardtune") {
            engine.mixer.channels[0].autotune.enabled = true
            engine.mixer.channels[0].autotune.hardTune = true
        }
        if let key = value(after: "--app"), let src = AppInputSource.from(key: key == "all" ? "all" : "bundle:" + key, apps: ProcessTap.audioApps()) {
            engine.channelRouting[1].source = src == .off ? .off : .app(src)
        }
        if let name = value(after: "--sub"),
           let d = devices.outputDevices.first(where: { $0.name.localizedCaseInsensitiveContains(name) && $0.uid != devices.selectedOutputUID }) {
            devices.selectedSubOutputUID = d.uid
            engine.sub.enabled = true
        }
        if arguments.contains("--subaux") { engine.sub.source = .aux }
        if let name = value(after: "--monitor"),
           let d = devices.outputDevices.first(where: { $0.name.localizedCaseInsensitiveContains(name) && $0.uid != devices.selectedOutputUID }) {
            devices.selectedMonitorOutputUID = d.uid
        }
        if arguments.contains("--micoff") { engine.micEnabled = false }
        if arguments.contains("--precomp") {
            engine.mixer.channels[0].preampComp.enabled = true
            engine.mixer.channels[0].preampComp.amountPercent = 80
        }
        var recordSettings: RecordingSettings?
        if let list = value(after: "--record") {
            guard let sources = RecordingSource.list(list) else {
                print("REC: FAIL — bad --record list \"\(list)\" (expected e.g. mix,ch1,ch2)")
                exit(1)
            }
            let formatName = value(after: "--recformat") ?? "wav24"
            guard let format = RecordingFormat(cliName: formatName) else {
                print("REC: FAIL — bad --recformat \"\(formatName)\" (wav24, wavf32 or m4a)")
                exit(1)
            }
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("MuzicBoxSelfTest-\(UUID().uuidString)", isDirectory: true)
            recordSettings = RecordingSettings(sources: sources, format: format, destination: folder)
            engine.recording.updateSettings(recordSettings!)
            print("REC: \(sources.map(\.key).joined(separator: ",")) as \(format.rawValue) → \(folder.path)")
        }
        let ch1 = engine.mixer.channels[0]
        print("preset: \(presetName)\(ch1.preampComp.enabled ? " + preamp comp" : "")\(ch1.autotune.enabled ? " + autotune" : "")\(ch1.autotune.hardTune ? " (hard)" : "")")

        print("SELFTEST (muted) \(seconds)s — mic permission: \(MicPermission.current)")
        if MicPermission.current != .granted { print("WARNING: no mic permission → input will be silence; engine/clock checks still valid") }
        print("in:  \(devices.selectedInput?.name ?? "none")" + (engine.micEnabled ? "" : " — MIC OFF (not opened)"))
        if !engine.micEnabled {
            print("before START: \(engine.micUsageLine())")
            print("before START: \(micOffProbe(devices))")
        }
        print("out: \(devices.selectedOutput?.name ?? "none")")

        Task { @MainActor in
            await engine.start()
            guard engine.isRunning else {
                print("FAILED: \(engine.runState)")
                engine.log.forEach { print("  \($0)") }
                exit(1)
            }
            if let l = engine.layout { print("layout: \(l.summary)") }
            engine.channelSummary().forEach { print("  \($0)") }
            // `--restart-at N`: at second N toggle MIC (a restart), at N + 2 toggle it back — checks that
            // app taps are kept (the tapped app must stay muted through the gap).
            let restartAt = value(after: "--restart-at").flatMap(Int.init)
            let bufferFrames = engine.session?.bufferFrames ?? engine.bufferSize
            var inputPeakDb = MeterReading.floorDb
            if recordSettings != nil, let e = engine.recording.start() {
                print("REC: FAIL — cannot start: \(e) (\(e.userMessage))")
                engine.stop()
                exit(1)
            }
            // `--remove-at N`: removes CH 2 at N and CH 1 at N + 2; the engine must keep running with no channel left.
            let removeAt = value(after: "--remove-at").flatMap(Int.init)
            // `--unplug-at N`: simulated unplug of the mic at N, back at N + 3, output unplugged at N + 6, back at N + 9.
            let unplugAt = value(after: "--unplug-at").flatMap(Int.init)
            // `--sleep-at N`: system sleep at N, wake at N + 2 (stays muted throughout). With `--sleep-unplug` the
            // output is gone during sleep and comes back at N + 4.
            let sleepAt = value(after: "--sleep-at").flatMap(Int.init)
            let micUID = devices.selectedInputUID, outUID = devices.selectedOutputUID
            for t in 1...seconds {
                try? await Task.sleep(for: .seconds(1))
                let sleepUnplug = arguments.contains("--sleep-unplug")
                if let z = sleepAt, t == z || t == z + 2 || (sleepUnplug && t == z + 4) {
                    let before = engine.log.count
                    if t == z {
                        engine.prepareForSleep()
                        if sleepUnplug { devices.simulatedUnplugged = Set([outUID].compactMap { $0 }) }
                    } else if t == z + 2 {
                        await engine.resumeAfterWake(delay: .milliseconds(500))
                    } else {
                        devices.simulatedUnplugged = []
                        try? await Task.sleep(for: .milliseconds(2000))
                    }
                    try? await Task.sleep(for: .milliseconds(1000))
                    print("── \(t == z ? "sleep" : t == z + 2 ? "wake" : "output back"): \(engine.runState) muted \(engine.isMuted) taps \(ProcessTap.ownTapCount())")
                    engine.log.dropFirst(before).filter { !$0.contains("latency") }.forEach { print("   \($0)") }
                }
                if let u = unplugAt, [u, u + 3, u + 6, u + 9].contains(t) {
                    let before = engine.log.count
                    switch t - u {
                    case 0: devices.simulatedUnplugged = Set([micUID].compactMap { $0 })
                    case 3, 9: devices.simulatedUnplugged = []
                    default: devices.simulatedUnplugged = Set([outUID].compactMap { $0 })
                    }
                    try? await Task.sleep(for: .milliseconds(t - u == 9 ? 3500 : 1500))
                    print("── unplug step \(t - u): \(engine.runState) muted \(engine.isMuted) micMissing \(engine.micMissing) taps \(ProcessTap.ownTapCount())"
                          + (engine.micStatus.map { " — \($0)" } ?? ""))
                    engine.log.dropFirst(before).forEach { print("   \($0)") }
                }
                if let r = restartAt, t == r || t == r + 2 {
                    let before = engine.log.count
                    await engine.setMicEnabled(!engine.micEnabled)
                    print("── restart (MIC \(engine.micEnabled ? "ON" : "OFF")) → \(engine.runState)")
                    engine.log.dropFirst(before).filter { $0.contains("tap") }.forEach { print("   \($0)") }
                }
                if let r = removeAt, t == r || t == r + 2 {
                    let channel = t == r ? 1 : 0, before = engine.log.count
                    await engine.removeChannel(channel)
                    print("── remove CH \(channel + 1) → \(engine.runState) active \(engine.channelActive.filter { $0 }.count) taps \(ProcessTap.ownTapCount())")
                    engine.log.dropFirst(before).forEach { print("   \($0)") }
                }
                engine.isMuted = true  // belt and braces
                let s = engine.stats
                // CH 1 = the mic strip, CH 2 = the app strip (the defaults; `--app` sets CH 2's source).
                let in1 = engine.live.channels[0].input, in2 = engine.live.channels[1].input
                inputPeakDb = max(inputPeakDb, in1.peakDb, in2.peakDb)
                if engine.recording.isLocked {
                    print(String(format: "       REC %@ %.1f s, %lld bytes, dropped %llu frames, remaining %@",
                                 String(describing: engine.recording.state), engine.recording.elapsed, engine.recording.bytesWritten,
                                 engine.recording.droppedFrames, engine.recording.remainingSeconds.map { String(format: "%.0f s", $0) } ?? "?"))
                }
                let d = engine.stripDynamics[0], fb = engine.channelFeedback[0]
                let app = engine.channelRouting[1].source
                print(String(format: "t=%3ds in pk %6.1f rms %6.1f | out pk %6.1f | gate %@ comp GR %5.1f | cpu %5.2f%% pk %5.2f%% | disc %llu ovl %llu over %llu io-err %llu | cycles %llu | restarts %d | fs: %d notch, %d det, spectrum max %.0f dB @ %.0f Hz | tune %.1f Hz → %@ %+.0f¢",
                             t, in1.peakDb, in1.rmsDb, engine.outputMeter.peakDb,
                             d.gateOpen ? "open  " : "closed", d.compressorReductionDb,
                             s.cpuLoad * 100, s.cpuPeak * 100, s.discontinuities, s.overloads, s.overBudget, s.ioErrors,
                             s.renderCycles, s.restarts, fb.notches.count, fb.detections,
                             fb.spectrum.max() ?? -120, Self.peakHz(fb.spectrum),
                             d.tuneHz, TuneScale.name(ofMidi: d.tuneTargetMidi), d.tuneCents)
                      + (devices.selectedSubOutputUID == nil ? "" : String(format: " | SUB %@ pk %6.1f%@", engine.subActive ? "on" : "OFF",
                                                                              engine.subMeter.peakDb, engine.subStatus.map { " (\($0))" } ?? ""))
                      + (app.isOff ? "" : String(format: " | CH2 %@ pk %6.1f rms %6.1f%@", engine.channelActive[1] ? "on" : "OFF",
                                                                 in2.peakDb, in2.rmsDb, engine.channelStatus[1].map { " (\($0))" } ?? ""))
                      + (engine.micEnabled ? "" : " | " + micOffProbe(devices)))
                print("       " + Self.meterLine(engine))
            }
            print("")
            let k = engine.keySnapshot
            print(String(format: "KEY: status %@ | estimate %@ | lock %@ | confidence %.2f | CH 1 tune %@ %@",
                         k.status.rawValue,
                         k.key.map { KeySnapshot.logName(key: $0, minor: k.minor) } ?? "none",
                         k.lockedKey.map { KeySnapshot.logName(key: $0, minor: k.lockedMinor) } ?? "none",
                         k.confidence, KeySnapshot.noteName(engine.mixer.channels[0].autotune.key),
                         engine.mixer.channels[0].autotune.scale.rawValue))
            var recordingPassed = true
            if let settings = recordSettings {
                engine.recording.stop()
                for _ in 0..<100 where engine.recording.isLocked { try? await Task.sleep(for: .milliseconds(50)) }
                print("")
                recordingPassed = RecordingCheck.verify(engine.recording, settings: settings, bufferFrames: bufferFrames,
                                                        inputPeakDb: inputPeakDb)
            }
            print("")
            print(engine.debugReport())
            engine.stop()
            exit(recordingPassed ? 0 : 1)
        }
        RunLoop.main.run()
        exit(0)
    }

    /// MIC OFF probes: the mic device running in any process, and MuzicBox itself doing input IO
    /// (a tap counts as input too, so "self in" is only conclusive without `--app`).
    static func micOffProbe(_ devices: DeviceManager) -> String {
        func bit(_ b: Bool?) -> String { b.map { $0 ? "1" : "0" } ?? "?" }
        let mic = bit(devices.selectedInput.flatMap { AudioDevice.isRunningSomewhere($0.id) })
        return "mic running: \(mic) self in: \(bit(ProcessTap.ownProcessIsRunningInput()))"
    }

    /// Active strips' in/out peaks and every bus (MAIN/MON/SUB, reverb and echo sends and returns, monitor out).
    static func meterLine(_ engine: AudioEngineManager) -> String {
        let l = engine.live
        let strips = l.channels.indices.filter { engine.channelActive[$0] }.map { i in
            String(format: "CH%d in %5.1f out %5.1f", i + 1, l.channels[i].input.peakDb, l.channels[i].output.peakDb)
        }
        let b = l.buses
        let buses = String(format: "MAIN %5.1f MON %5.1f SUB %5.1f REV %5.1f REVret %5.1f ECHO %5.1f ECHOret %5.1f MONout %5.1f",
                           b.main.peakDb, b.mon.peakDb, b.sub.peakDb, b.reverb.peakDb, b.reverbReturn.peakDb,
                           b.echo.peakDb, b.echoReturn.peakDb, b.monitor.peakDb)
        return (strips.isEmpty ? "no active channel" : strips.joined(separator: " | ")) + " || " + buses
            + (engine.monitorStatus.map { " (monitor: \($0))" } ?? "")
    }

    static func peakHz(_ s: [Float]) -> Double {
        guard let i = s.indices.max(by: { s[$0] < s[$1] }) else { return 0 }
        return FeedbackSnapshot.frequency(ofPoint: i)
    }
}

/// Reopens every file of every take and prints one line per file, then `REC: PASS` or `REC: FAIL`.
@MainActor
enum RecordingCheck {
    static let aacPriming: Int64 = 2_112

    static func verify(_ recording: RecordingController, settings: RecordingSettings, bufferFrames: UInt32,
                       inputPeakDb: Float) -> Bool {
        var failures: [String] = []
        var warnings: [String] = []
        if recording.isLocked { failures.append("still \(recording.state) 5 s after STOP") }
        let takes = Array(recording.lastTakes.reversed())
        if takes.isEmpty { failures.append("no take was recorded (\(recording.lastError.map { "\($0)" } ?? "no error"))") }
        for take in takes {
            let rate = take.sampleRate
            let expected = Int64((take.wallSeconds * rate).rounded())
            var tolerance = Int64(2 * bufferFrames) + Int64(rate / 1000)
            if take.format == .m4a { tolerance += aacPriming }
            print(String(format: "REC take %ld: %.0f Hz, %.2f s wall, %lld timeline frames, dropped %llu frames (%llu cycles)%@",
                         take.id, rate, take.wallSeconds, take.progress.frames, take.progress.droppedFrames,
                         take.progress.droppedCycles, take.error.map { " — ERROR \($0)" } ?? ""))
            if let e = take.error { failures.append("take \(take.id): \(e)") }
            if take.progress.droppedFrames > 0 { warnings.append("take \(take.id) dropped \(take.progress.droppedFrames) frames") }
            let missing = Set(settings.sources).subtracting(take.stems.map(\.source))
            if !missing.isEmpty {
                failures.append("take \(take.id): no file for \(missing.sorted().map(\.key).joined(separator: ", ")) (no active input)")
            }
            for (stem, files) in zip(take.stems, take.stemFiles) {
                guard let url = files.first else { continue }
                guard let file = FileReport(url) else {
                    failures.append("\(url.lastPathComponent): cannot open")
                    print("  \(url.lastPathComponent): CANNOT OPEN")
                    continue
                }
                let formatOK = file.matches(take.format) && file.channels == stem.channelCount && file.sampleRate == rate
                let timelineSlack = take.format == .m4a ? aacPriming : 0
                let lengthOK = abs(file.frames - expected) <= tolerance && abs(file.frames - take.progress.frames) <= timelineSlack
                print(String(format: "  %@: %@ %ld ch %.0f Hz | frames %lld, expected %lld ± %lld | peak %.1f dB | %@",
                             url.lastPathComponent, file.formatName, file.channels, file.sampleRate, file.frames, expected, tolerance,
                             file.peakDb, formatOK && lengthOK ? "ok" : "MISMATCH"))
                if !formatOK { failures.append("\(url.lastPathComponent): format \(file.formatName) \(file.channels) ch \(file.sampleRate) Hz") }
                if !lengthOK { failures.append("\(url.lastPathComponent): \(file.frames) frames, expected \(expected) ± \(tolerance)") }
                if stem.source == .mix && file.peakDb == -.infinity {
                    let message = "\(url.lastPathComponent) is digital silence"
                    if MicPermission.current == .granted && inputPeakDb > -80 {
                        failures.append(message + " although the inputs peaked at \(Int(inputPeakDb)) dB")
                    } else {
                        warnings.append(message + " (no input signal: play audio or grant mic permission to prove record-while-muted)")
                    }
                }
            }
        }
        warnings.forEach { print("REC WARNING: \($0)") }
        failures.forEach { print("REC FAILURE: \($0)") }
        print(failures.isEmpty ? "REC: PASS" : "REC: FAIL")
        return failures.isEmpty
    }

    struct FileReport {
        let formatID: UInt32
        let bits: Int
        let isFloat: Bool
        let channels: Int
        let sampleRate: Double
        let frames: Int64
        let peakDb: Float

        init?(_ url: URL) {
            guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { return nil }
            let s = file.fileFormat.settings
            formatID = (s[AVFormatIDKey] as? NSNumber)?.uint32Value ?? 0
            bits = (s[AVLinearPCMBitDepthKey] as? NSNumber)?.intValue ?? 0
            isFloat = (s[AVLinearPCMIsFloatKey] as? NSNumber)?.boolValue ?? false
            channels = Int(file.fileFormat.channelCount)
            sampleRate = file.fileFormat.sampleRate
            frames = file.length
            var peak: Float = 0
            while file.framePosition < file.length {
                guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
                for c in 0..<Int(buffer.format.channelCount) {
                    for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[c][i])) }
                }
            }
            peakDb = peak > 0 ? 20 * log10f(peak) : -.infinity
        }

        var formatName: String {
            if formatID == kAudioFormatMPEG4AAC { return "AAC" }
            if formatID == kAudioFormatLinearPCM { return "PCM \(bits)-bit" + (isFloat ? " float" : "") }
            return "format \(formatID)"
        }

        func matches(_ format: RecordingFormat) -> Bool {
            switch format {
            case .wav24: return formatID == kAudioFormatLinearPCM && bits == 24 && !isFloat
            case .wavFloat32: return formatID == kAudioFormatLinearPCM && bits == 32 && isFloat
            case .m4a: return formatID == kAudioFormatMPEG4AAC
            }
        }
    }
}
