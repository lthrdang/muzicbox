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
            for t in 1...seconds {
                try? await Task.sleep(for: .seconds(1))
                if let r = restartAt, t == r || t == r + 2 {
                    let before = engine.log.count
                    await engine.setMicEnabled(!engine.micEnabled)
                    print("── restart (MIC \(engine.micEnabled ? "ON" : "OFF")) → \(engine.runState)")
                    engine.log.dropFirst(before).filter { $0.contains("tap") }.forEach { print("   \($0)") }
                }
                engine.isMuted = true  // belt and braces
                let s = engine.stats
                // CH 1 = the mic strip, CH 2 = the app strip (the defaults; `--app` sets CH 2's source).
                let in1 = engine.live.channels[0].input, in2 = engine.live.channels[1].input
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
            print("")
            print(engine.debugReport())
            engine.stop()
            exit(0)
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

    /// Active strips' in/out peaks and every bus (MAIN/MON/SUB/FX send, FX return, monitor out).
    static func meterLine(_ engine: AudioEngineManager) -> String {
        let l = engine.live
        let strips = l.channels.indices.filter { engine.channelActive[$0] }.map { i in
            String(format: "CH%d in %5.1f out %5.1f", i + 1, l.channels[i].input.peakDb, l.channels[i].output.peakDb)
        }
        let b = l.buses
        let buses = String(format: "MAIN %5.1f MON %5.1f SUB %5.1f FX %5.1f FXret %5.1f MONout %5.1f",
                           b.main.peakDb, b.mon.peakDb, b.sub.peakDb, b.fx.peakDb, b.fxReturn.peakDb, b.monitor.peakDb)
        return (strips.isEmpty ? "no active channel" : strips.joined(separator: " | ")) + " || " + buses
            + (engine.monitorStatus.map { " (monitor: \($0))" } ?? "")
    }

    static func peakHz(_ s: [Float]) -> Double {
        guard let i = s.indices.max(by: { s[$0] < s[$1] }) else { return 0 }
        return FeedbackSnapshot.frequency(ofPoint: i)
    }
}
