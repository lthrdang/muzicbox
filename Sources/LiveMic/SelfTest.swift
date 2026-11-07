import AppKit
import Foundation
import LiveMicCore

/// `LiveMic --selftest [seconds] [--in <name>] [--out <name>] [--buffer <frames>] [--precomp]`
///
/// Runs the real engine headless and ALWAYS MUTED (the output stage writes silence), printing
/// meters and glitch counters once a second. Lets the pipeline be checked without making sound.
/// Run it through the app bundle so macOS attributes mic permission to MuzicBox:
///   open -W --stdout /tmp/selftest.txt build/MuzicBox.app --args --selftest 30
@MainActor
enum SelfTest {
    static func run(arguments: [String]) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        // Headless: no Dock icon (otherwise a window-less app looks hung and gets force-quit).
        NSApplication.shared.setActivationPolicy(.prohibited)
        signal(SIGTERM) { _ in print("SELFTEST: nhận SIGTERM — bị dừng từ bên ngoài"); exit(2) }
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
        if let p = PresetStore().preset(named: presetName) { engine.settings = p.settings }
        if arguments.contains("--autotune") { engine.settings.autotune.enabled = true }
        if arguments.contains("--hardtune") {
            engine.settings.autotune.enabled = true
            engine.settings.autotune.hardTune = true
        }
        if let key = value(after: "--app"), let src = AppInputSource.from(key: key == "all" ? "all" : "bundle:" + key, apps: ProcessTap.audioApps()) {
            engine.appSource = src
        }
        if let name = value(after: "--sub"),
           let d = devices.outputDevices.first(where: { $0.name.localizedCaseInsensitiveContains(name) && $0.uid != devices.selectedOutputUID }) {
            devices.selectedSubOutputUID = d.uid
            engine.sub.enabled = true
        }
        if arguments.contains("--precomp") {
            engine.settings.preampComp.enabled = true
            engine.settings.preampComp.amountPercent = 80
        }
        print("preset: \(presetName)\(engine.settings.preampComp.enabled ? " + preamp comp" : "")\(engine.settings.autotune.enabled ? " + autotune" : "")\(engine.settings.autotune.hardTune ? " (hard)" : "")")

        print("SELFTEST (muted) \(seconds)s — mic permission: \(MicPermission.current)")
        if MicPermission.current != .granted { print("WARNING: no mic permission → input will be silence; engine/clock checks still valid") }
        print("in:  \(devices.selectedInput?.name ?? "none")")
        print("out: \(devices.selectedOutput?.name ?? "none")")

        Task { @MainActor in
            await engine.start()
            guard engine.isRunning else {
                print("FAILED: \(engine.runState)")
                engine.log.forEach { print("  \($0)") }
                exit(1)
            }
            for t in 1...seconds {
                try? await Task.sleep(for: .seconds(1))
                engine.isMuted = true  // belt and braces
                let s = engine.stats
                print(String(format: "t=%3ds in pk %6.1f rms %6.1f | out pk %6.1f | gate %@ comp GR %5.1f | cpu %5.2f%% pk %5.2f%% | disc %llu ovl %llu over %llu io-err %llu | cycles %llu | restarts %d | fs: %d notch, %d det, spectrum max %.0f dB @ %.0f Hz | tune %.1f Hz → %@ %+.0f¢",
                             t, engine.inputMeter.peakDb, engine.inputMeter.rmsDb, engine.outputMeter.peakDb,
                             engine.dynamics.gateOpen ? "open  " : "closed", engine.dynamics.compressorReductionDb,
                             s.cpuLoad * 100, s.cpuPeak * 100, s.discontinuities, s.overloads, s.overBudget, s.ioErrors,
                             s.renderCycles, s.restarts, engine.feedback.notches.count, engine.feedback.detections,
                             engine.feedback.spectrum.max() ?? -120, Self.peakHz(engine.feedback.spectrum),
                             engine.dynamics.tuneHz, TuneScale.name(ofMidi: engine.dynamics.tuneTargetMidi), engine.dynamics.tuneCents)
                      + (devices.selectedSubOutputUID == nil ? "" : String(format: " | SUB %@ pk %6.1f%@", engine.subActive ? "on" : "OFF",
                                                                              engine.subMeter.peakDb, engine.subStatus.map { " (\($0))" } ?? ""))
                      + (engine.appSource == .off ? "" : String(format: " | CH2 %@ pk %6.1f rms %6.1f%@", engine.appActive ? "on" : "OFF",
                                                                 engine.appMeter.peakDb, engine.appMeter.rmsDb, engine.appStatus.map { " (\($0))" } ?? "")))
            }
            print("")
            print(engine.debugReport())
            engine.stop()
            exit(0)
        }
        RunLoop.main.run()
        exit(0)
    }

    static func peakHz(_ s: [Float]) -> Double {
        guard let i = s.indices.max(by: { s[$0] < s[$1] }) else { return 0 }
        return FeedbackSnapshot.frequency(ofPoint: i)
    }
}
