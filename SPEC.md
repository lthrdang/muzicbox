# Claude Code prompt — the "MuzicBox" app (macOS)

How to use: create an empty project folder, save this file in it as `SPEC.md`, open Claude Code in
that folder and type: "Read SPEC.md and follow it, starting with Phase 0. Stop after each phase so I
can test."

This is the original specification. What was actually built (and how it evolved, e.g. the 8-channel
mixer) is described in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) and [docs/design/](docs/design/); the user manual is [README.md](README.md).

## Context

I need a native macOS app that sends my voice from a mic to the speakers in real time (low latency),
with voice effects (reverb, echo, EQ…) and feedback suppression, for light karaoke or speaking in my
office.

Hardware:

* Mac mini M4 (Apple Silicon, latest macOS).
* Maono DGM20 mic: USB-C condenser, cardioid, 48 kHz/24-bit, with an ENC noise-cancelling button on its
  body (I turn ENC off when singing).
* Edifier MR4 studio monitors (+ Edifier T5 sub), connected to the Mac through the analog output /
  the output device I pick in the app.

Because the mic and the speakers are two different audio devices, each with its own clock, the app
must handle clock drift so there are no clicks and no growing latency on long runs.

## Technical requirements

* Language: Swift 5.9+, SwiftUI for the UI, AVAudioEngine + Core Audio (AudioToolbox) where needed.
* Target: macOS 14+. Buildable from the command line (`xcodebuild` or a Swift package + app bundle).
  After every change, build until there are no compile errors.
* Microphone permission: `NSMicrophoneUsageDescription` in Info.plist; with the sandbox on, add the
  `com.apple.security.device.audio-input` entitlement.
* No third-party libraries unless truly necessary, and ask me first.
* Clearly separated modules: `AudioEngineManager`, `DeviceManager`, `DSP/` (one per effect),
  `FeedbackSuppressor/`, `UI/`, `Presets/`.
* No memory allocation, no locks and no heavy Swift runtime calls on the audio render thread.
  Parameters go from the UI to the audio thread through atomics or AUParameters.

## Signal chain (in order)

```
Mic input
 → Input gain + meter
 → High-pass filter (default 100 Hz, adjustable 60–200 Hz)
 → Noise gate (on/off, adjustable threshold)
 → Feedback Suppressor (custom, see below)
 → 3-band EQ (low shelf / mid peak with adjustable frequency / high shelf)
 → Compressor (Apple's DynamicsProcessor AU)
 → [Third-party AU plugin slot — optional, e.g. Waves X-FDBK]
 → Delay/Echo (AVAudioUnitDelay: time, feedback, mix)
 → Reverb (AVAudioUnitReverb: preset + wet/dry)
 → Final limiter (PeakLimiter AU) — always on, to protect the speakers
 → Master volume + meter
 → Output device
```

Every block has a bypass button.

## Feedback suppression — algorithm requirements

Write it as its own DSP node (for example an in-process `AUAudioUnit` subclass, or an equivalent
low-latency approach), in two parts:

1. Detector (off the render thread, or very light on it):
   * FFT of the post-high-pass signal (e.g. 4096-sample window, hop 512 at 48 kHz, Hann window). Use
     `Accelerate/vDSP`.
   * A spectral peak is "suspected feedback" only when all of these hold:
      * It stands above the surrounding average by ≥ a PAPR threshold (default ~15 dB, adjustable);
      * It persists for ≥ N frames (default ~300 ms);
      * Its frequency is stable (a few Hz at most between frames; a human voice has vibrato and moves
        more);
      * It has no clear voice-like harmonic series (feedback is usually a single frequency);
      * Its level is rising or staying high.
2. Filters:
   * Up to 12 notch filters (biquad, high Q ~20–40), cut deepening in steps (−3 dB each time, at most
     −18 dB).
   * A fixed-notch mode — kept after "ring out" — and live notches that release gradually after a while
     without feedback.
   * A "Ring out / Learn" button: I raise the volume slowly, the app places fixed notches at the
     frequencies that ring and saves them in the preset.
   * A notch reset button.
3. The UI shows a spectrum graph and the position and depth of the active notches.
4. Unit tests with synthetic signals:
   * A steady, rising sine → MUST be detected and cut.
   * A fake voice (harmonics + ±5 Hz vibrato) held for 2 seconds → must NOT be cut.
   * White noise → no notches.

## User interface

* Choose the input and output devices (listed through Core Audio, updated when devices are plugged in
  or removed).
* Show: sample rate, buffer size, estimated round-trip latency (ms).
* Buffer size choice: 64 / 128 / 256 / 512 (default 128).
* A slider for each parameter; input/output meters; spectrum analyzer.
* A big START/STOP button and an emergency MUTE button (shortcut: Space or Esc) — mutes at once when
  it rings.
* At launch the last session is resumed; Advanced mode always opens muted, Simple mode with the mic off.
  Without a saved session the master volume is low (Advanced mode).
* Presets: save/load as JSON (e.g. "Nói" (speech), "Karaoke", "Ballad nhiều reverb" (ballad, lots of
  reverb)), including the learned fixed notches.

## Devices and clock drift

* The mic and the speakers are different devices. Check whether AVAudioEngine runs stably with input
  and output on two separate devices. If not (drift, clicks, format errors), create a private Aggregate
  Device in code (`AudioHardwareCreateAggregateDevice`) with the output as the main clock and drift
  compensation enabled for the mic; destroy the aggregate device when the app quits.
* Use 48 kHz for both devices when both support it.
* Handle `AVAudioEngineConfigurationChange` (devices plugged in or removed) without crashing.

## Roadmap — STOP after each phase so I can test by ear

* Phase 0: set up the project, request mic permission, list devices, build and run. Write a short
  README on how to build and run.
* Phase 1: mic straight to the speakers (no effects) + device choice + buffer size + meters + mute +
  latency display. Criteria: the voice is audible, no clicks after 10 minutes, displayed latency
  < 15 ms at buffer 128.
* Phase 2: high-pass, gate, EQ, compressor, delay, reverb, limiter + bypass + presets.
* Phase 3: spectrum analyzer + Feedback Suppressor + unit tests + Ring out mode.
* Phase 4: third-party AU plugin slot (list installed effect AUs with `AVAudioUnitComponentManager`,
  load one into the chain and open the plugin's own UI).
* Phase 5: polish: shortcuts, remembering the last configuration, error handling, CPU optimisation.

## Working with me

* You can't hear audio. After each phase, list exactly how I should test and what I should report
  back (e.g. a screenshot of the spectrum, the displayed latency, whether there are clicks, which
  frequency range rings).
* Add a log/debug overlay (audio-thread CPU, buffer underrun/overrun counts) that I can send back when
  something goes wrong.
* For important architecture choices, briefly list the options, then pick the simplest, most stable
  one.
* Commit to git with a clear message after each phase.
