# Design: mic eject + 8-input mixer

Status: implemented (Phases 1–4), 2026-11-09. Owner: principal engineer session. Implemented in phases by sub-agents.

## Decisions (from the user)

| Topic | Decision |
|---|---|
| Mic eject | **Manual button only** (MIC ON / MIC OFF). No auto-eject. |
| Channel sources | Each of 8 channels: Off / channel(s) of the selected audio interface (mono or stereo pair) / one app (process tap). One interface at a time. |
| Buses | MONITOR = its own output device (headphones / wedge) with its own master. SUB send = aux-fed sub bus; the existing crossover-from-MAIN mode stays as an option. |
| FX | Standard strip on every channel + one shared FX bus (delay + reverb) fed by an FX send. Feedback suppressor and autotune are per-channel options, **max 2 channels each**. |

## Phase 1 — Mic eject (on the current architecture)

Goal: when MIC is OFF the input device is never opened by MuzicBox (macOS orange mic indicator off), while app audio (CH 2), sub and main out keep working.

- `AudioEngineManager.micEnabled: Bool` (default `true` for existing users; persisted by the app layer like other system settings). Toggling while running restarts the engine (~1 s gap, same as changing CH 2 source).
- Mic OFF ⇒
  - the input device is **not** a sub-device of the aggregate; no mic permission is required to START;
  - the AUHAL input element is enabled only if some input exists (a tap). No tap ⇒ output-only AUHAL (`EnableIO` input = 0, `lm_io_render` skips `AudioUnitRender` and feeds the engine silence);
  - `AggregateDevice.waitUntilReady` must not require input channels when none are expected;
  - CH 1 processes silence; its strip shows `MIC OFF`; the input meter is idle.
- Edge case: when the **output** device itself has input streams (USB interface used as output), enabling the AUHAL input for a tap may also start that device's input. Investigate (stream usage / channel map); if it cannot be avoided, surface a one-line warning in the UI and the log.
- Verification criterion (objective): while running with MIC OFF, the mic device's `kAudioDevicePropertyDeviceIsRunningSomewhere` is 0. Add a `SelfTest`/log line that reports it.
- UI: MIC ON/OFF button in the mixer top bar and the menu-bar panel; remote protocol + web page get the toggle too.

## Phase 2+ — 8-input mixer

### Signal flow (all strips and bus sums in C, inside the IO callback)

```
lm_io_render
 1. AudioUnitRender(capture)              (skipped when there are no inputs)
 2. lm_mixer_process(capture views)       ← NEW: 8 strips + bus sums, RT-safe C
      strip: source pick → trim/gain → polarity → HPF+gate+preamp comp (LMCleanStage)
             → [feedback suppressor LMFSStage, if assigned] → [autotune LMTuneStage, if assigned]
             → PEQ 4-band (NEW C biquads) → compressor + fader + mute (LMCompStage)
             → balance/pan → meters → sends
      buses: MAIN (stereo, post-fader assign), MON (stereo, pre/post per send; PFL solo replaces it),
             SUB (mono), FX (stereo)
 3. AVAudioEngine render:
      inputNode (serves mixer MAIN bus) ────────────────┐
      FXSource AU (reads mixer FX bus, same cycle)       │
        → delay → reverb (100 % wet) → FX return gain ───┤→ bus mixer → main PEQ → limiter → output stage (master/mute)
 4. after the engine: main → outs 1-2; sub stage (crossover from main, or aux from SUB bus);
    monitor stage (level, mute, safety limiter, meter) → monitor device outs.
```

Why C and not AVAudioEngine nodes per strip: deterministic bus ordering (sends computed before the engine runs), click-free smoothed send/pan/fader gains, no per-destination AVAudioMixing quirks, and 8 strips cost far less than 8×5 AU nodes. The engine keeps only what needs Apple AUs: FX (delay/reverb), main PEQ, limiter.

### C mixer core (`Sources/CMuzicBoxDSP/mixer.c`, `include/LMMixer.h`)

- `LMStrip` owns permanent instances of the existing kernels (`LMCleanStage`, `LMFSStage`, `LMTuneStage`, `LMCompStage`) + a new `LMPEQ` (4 RBJ biquads, coefficient formulas identical to `Response.swift` so the UI curve is exact) + scratch buffers. Allocated once per run (`lm_mixer_allocate`), never in the render loop.
- Strip channel count 1 (mono source) or 2 (stereo pair / app tap). Mono → stereo with constant-power pan (−3 dB centre); stereo → balance (attenuate the opposite side, 0 dB at centre).
- Parameters UI → audio through `lm_store_*` atomics; every gain (trim, fader, mute, sends, balance, FX return, monitor level) is one-pole smoothed (~10 ms) ⇒ no zipper/clicks.
- Sends: MAIN assign (on/off, post-fader), MON level + pre/post (default pre), SUB level + pre/post (default post), FX level + pre/post (default post).
- Solo = PFL: when any strip is soloed, MON carries only soloed strips (pre-fader, post-comp) instead of the mon sends.
- Meters per strip: input (post-trim) peak/RMS, output (post-fader) peak/RMS, comp GR, gate state. Bus meters MAIN/MON/SUB/FX.
- Source mapping: each strip gets `(captureOffset, channels)` into the capture ABL, set before the AUHAL starts (not RT). Unassigned strip = skipped (zero CPU).
- `LM_MAX_CHANNELS` raised to 64 (8 taps × 2 + a large interface).
- CPU budget: 8 stereo strips with HPF+gate+PEQ+comp (FS/tune off) at 128 frames / 48 kHz must take < 10 % of the buffer period in a release build (test).

### Swift model (`MuzicBoxCore`)

- `MixerSettings` (a scene): `channels: [ChannelSettings]` (always 8), `fx: FXBusSettings` (delay, reverb, return level/mute), `limiter`, `version`.
- `ChannelSettings`: name, inputGainDb, polarity, highPass, gate, preampComp, feedback(+ fixed notches), autotune, eq (`PEQ`), compressor (C only; legacy `.apple` migrates to `.muzicBox`), balance, sends (main/mon/sub/fx levels + pre flags).
- Not in presets (system/routing state, persisted separately): each channel's **source**, **fader**, **mute**, solo; master volume/mute; monitor master; sub settings; main PEQ; mic enabled; devices (input, output, sub, monitor).
- Migration (lenient decode stays): old `ChainSettings` preset → channel 1 = old mic chain; old delay/reverb → FX bus with CH 1 FX send derived from the old mix %; old `appChannel` (trim + 3-band EQ) → channel 2 (low shelf / peak / high shelf PEQ). Old routing (`appSource`) → channel 2 source.
- FS / autotune: at most 2 channels each (model enforces; UI explains). One `FeedbackSuppressor` (detector thread) per FS-enabled strip.

### Devices / aggregate

- New `DeviceManager.selectedMonitorOutputUID`. Aggregate = output (clock) + [input device if MIC ON and different] + [sub] + [monitor] (drift-compensated) + one tap per app channel.
- Channel offsets are computed from the aggregate's actual per-sub-device stream layout, not assumed.
- "All apps" tap excludes MuzicBox **and the apps tapped by other channels**, so nothing is heard twice.

### UI

- Mixer window: 8 compact channel strips (source picker, gain, input meter, EQ/COMP/FX indicators, MON/SUB/FX send knobs, MAIN assign, balance, mute/solo, fader, output meter), then FX return, MON master, SUB, MAIN. Clicking a strip selects it; the existing detail screen (HPF/GATE/EQ/COMP/TUNE/FEEDBACK pages) edits the selected channel.
- Top bar and menu-bar panel: MIC ON/OFF.
- Remote web page + protocol: channel-indexed parameters, same ranges.

## Phases and gates

| Phase | Scope | Gate |
|---|---|---|
| 1 | Mic eject | `scripts/test.sh` green, release build, IsRunningSomewhere check documented |
| 2 | C mixer core + tests (no app wiring) | new tests green incl. CPU budget, PEQ vs `Response` ≤ 0.1 dB |
| 3 | Engine + model + migration wiring | all tests green; old presets load; app starts with 1 mic + 1 app channel identical in sound to before |
| 4 | Native UI + remote | builds; manual run |
| 5 | Review, README, installer | `scripts/make-installer.sh` |

## Phase 3 implementation notes (as built)

- `lm_io_set_mixer` attaches the permanent `LMMixer` to `LMIO`; with a mixer the engine's input node serves the MAIN bus (stereo) and an `AppSourceUnit` (FX source) reads the FX bus view. Without a mixer `LMIO` keeps the legacy single-mic path (still used by `MicOffTests`).
- FX bus: FX source → `AVAudioUnitDelay` → `AVAudioUnitReverb` (both `wetDryMix` 100, disabled = bypass) → `GainStageUnit` (C `LMGainStage`, 10 ms smoothed return level/mute) → bus mixer input 1. With delay **and** reverb off the return is muted (`FXBusSettings.returnsSilence`), otherwise the bypassed units would return the dry send.
- Sound differences vs the single-channel app: (1) delay/reverb are on a send, so the dry voice stays at unity and delay echoes feed the reverb (series, as before) but there is no dry-through-reverb path when the delay is on; the old mix % → CH 1 FX send keeps the old wet/dry ratio (`MixerSettings.fxSendDb`: W = 1 − (1−d)(1−r), send = W/(1−W)); (2) a mono strip (CH 1 mic) uses the constant-power pan law, i.e. −3.01 dB per main side at centre vs the old dual-mono 0 dB — the stereo app channel is unchanged; (3) the Apple DynamicsProcessor option is gone (`.apple` → C compressor, ratio = 1 + 20/headroom).
- Latency readout = limiter look-ahead + the slowest strip (autotune). Strips without autotune are not delay-compensated against a tuned strip.
- Channel offsets come from `AggregateLayout.read` (active sub-devices' stream configuration + sub-taps) through the pure `ChannelPlanner` (unit-tested). A device that plays several roles (interface = mic + monitor headphones) is one aggregate member.
- Routing (`[ChannelRouting]`, key `mixer.routing`), monitor device (`monitor.deviceUID`) and monitor master (`monitor.master`) are persisted by `AppModel`; on first launch the old `app.source` key becomes CH 2's source. Mutes are saved but every channel starts muted.
- The Phase-4 compatibility shims on the engine (`settings: ChainSettings`, `channelFaderDb`, `appSource`, …) are removed. The remote protocol keeps accepting the old `settings`/`app`/`channelDb` commands: `RemoteLegacy` (RemoteMixer.swift) maps them onto CH 1 / CH 2 / the FX bus.
