# MuzicBox — developer guide and technical reference

Building, testing, releasing, and how each part works inside. The user manual is the
[README](../README.md). Full specification: [SPEC.md](../SPEC.md).

**Status:** 8-channel mixer (phases 1–4 done): MIC ON/OFF, 8 channel strips, FX / MONITOR / SUB
buses, per-channel control from the Mac UI and the web remote. Detailed design:
[docs/design/mixer-8ch.md](design/mixer-8ch.md).

The app's user interface is in Vietnamese; everything else (code, docs, logs, commits) is in English
(see [CLAUDE.md](../CLAUDE.md)). UI labels quoted below are given as they appear in the app, with an
English gloss.

## Requirements

- macOS 14 or later, Apple Silicon.
- Swift 5.9 or later. **Command Line Tools** are enough (`xcode-select --install`); Xcode is not required.

## Build and run

```bash
scripts/build-app.sh                 # release build → build/MuzicBox.app
scripts/build-app.sh release --run   # build, then open the app
open build/MuzicBox.app
```

### Installer (.pkg)

```bash
scripts/make-installer.sh              # release build → build/MuzicBox-<version>.pkg
scripts/make-installer.sh --no-build   # package the existing build/MuzicBox.app only
```

Open the `.pkg` and click through (an admin password is required), or run
`sudo installer -pkg build/MuzicBox-0.0.3.pkg -target /`. The app is installed to
`/Applications/MuzicBox.app`. If MuzicBox is running, the installer quits it before replacing it.
The package is not signed with a Developer ID certificate, so it is meant for the build machine.
On another Mac, Gatekeeper blocks it: right-click → Open, or System Settings → Privacy & Security →
Open Anyway.

On first launch macOS asks for microphone access. Click **Allow**. If it was denied: System Settings →
Privacy & Security → Microphone → enable MuzicBox (the app has a button that opens this page).

> The app is ad-hoc signed (no Apple Developer account needed) with a designated requirement based on
> the bundle id, so macOS keeps the microphone permission across rebuilds.
> If the permission gets stuck: `tccutil reset Microphone local.muzicbox.MuzicBox`.

### Keyboard shortcuts

| Key | Action |
|---|---|
| Space | Toggle mute |
| Esc | Mute now (5 ms fade) |

In Advanced mode the app always starts **MUTED** (MUTE ALL). The first launch has the master at −30 dB;
later launches resume the last level.

### Self-test (makes no sound)

Runs the real engine, **always muted**, printing meters, CPU, dropouts and overloads every second:

```bash
open -n -W --stdout /tmp/selftest.txt build/MuzicBox.app --args --selftest 60 --in DGM20 --out "External Headphones" --buffer 128
cat /tmp/selftest.txt
```

- `--preset "Karaoke"` runs it with a given preset.
- `--app all` (or `--app <bundle id>`) puts an app source on CH 2; `--micoff` runs with MIC OFF;
  `--restart-at N` toggles MIC at second N and N + 2 to check that app taps survive restarts.
- `--record mix,ch1,ch2 --recformat wav24|wavf32|m4a` also records, still muted, into a temporary
  folder. At the end it stops and reopens every file. Per file it prints the format, the frames written
  against the expected count, the peak level and the dropped frames, then `REC: PASS` or `REC: FAIL`.
  A non-silent Mix file proves that recording works while muted (play some audio, or speak into the
  mic). See `docs/design/recording.md`.

  ```bash
  open -n -W --stdout out.txt build/MuzicBox.app --args --selftest 15 --in DGM20 --app all --record mix,ch1,ch2 --recformat wav24
  ```
- Run it through the app bundle with `open` as above. Run directly from a shell, macOS attributes the
  microphone and system-audio permissions to the shell, and app taps stay silent.

### Presets

- Three built-in presets: **Nói** (speech), **Karaoke**, **Ballad nhiều reverb** (ballad, lots of
  reverb). They are read-only. "Nói" is loaded at the first launch in
  Advanced mode; later launches resume the live scene, saved or not (see [Session](#session)).
- Your presets are saved as JSON files in `~/Library/Application Support/MuzicBox/Presets/` (the app
  has a button that opens the folder). You can edit the JSON by hand or use the import button to load
  a JSON file from elsewhere.
- A preset is a mixer **scene**. A scene stores the processing of all 8 channels (gain, Ø, HPF, gate,
  preamp comp, feedback suppression + fixed notches, TUNE, 4-band EQ, comp, balance/pan,
  MAIN/MON/SUB/REV/ECHO send levels and PRE flags), the reverb and echo buses (parameters, return
  level and mute) and the limiter.
- A scene does **not** store: each channel's source (routing), channel faders and mutes, solo, master
  volume and mute, the MONITOR master, the SUB setup, the MAIN EQ, MIC ON/OFF, input/output devices.
  Loading a preset therefore never makes the speakers louder and never changes a running source.
  These settings are remembered separately between launches.
- **Old single-channel presets are converted on load**, nothing to do: the old mic chain → CH 1; the
  old delay → the echo bus, the old reverb preset → the reverb's parameters, and each old mix % → CH 1's
  send to that effect (same dry/wet balance); the old `appChannel` (trim + 3-band EQ) → CH 2 (4-band EQ);
  the old Apple compressor → the C compressor. On first launch of the new version, the previously
  chosen app source becomes CH 2's source.
- **Scenes from before the reverb / echo split are converted on load too.** The single FX bus ran
  delay → reverb in series. Reverb only → each channel's FX send becomes its REV send; delay only → its
  ECHO send; both on → its ECHO send, with "Echo vào reverb" on at 0 dB and the echo return at −∞ (the
  same reverb-of-the-echo sound); both off → both sends. The old return level and mute go to both
  returns (the echo return stays at −∞ in the series case).
- Feedback suppression and TUNE can each be enabled on **at most 2 channels**; a preset with more has
  the extra channels turned off on load.
- Preset files are read leniently: missing keys take their defaults, unknown keys are ignored. Old
  presets keep working when later phases add parameters (for example the fixed notches learned by
  Ring out in phase 3).

### List devices from the command line (no UI)

```bash
swift build && .build/debug/MuzicBox --list-devices
```

### Unit tests

```bash
scripts/test.sh
```

The script loads the swift-testing macro plugin, which `swift test` does not load by itself when only
the Command Line Tools are installed. There are currently **123 tests** in 26 suites.

## Releases

Releases are cut by GitHub Actions ([.github/workflows/release.yml](../.github/workflows/release.yml));
nobody bumps a version by hand.

- **How the version is computed.** On every push to `main`, `scripts/next-version.sh` reads the
  commits since the last `vX.Y.Z` tag (Conventional Commits, see [CLAUDE.md](../CLAUDE.md)): `feat` →
  minor, `fix` / `perf` → patch, `type!:` or a `BREAKING CHANGE:` footer → major (minor while the
  version is `0.x`). If only `docs` / `chore` / `ci` / `test` / `refactor` / `style` / `build` (or
  non-conventional) commits landed, nothing is released. With no tag yet the base is `0.0.3`.
  `scripts/next-version.sh --base` prints the version it starts from.
- **Merge setting.** CI checks the PR title, and the version is computed from the commit subjects on
  `main`. They match only with **squash merge, defaulting to the PR title** (Settings → General →
  Pull Requests: allow squash merging only, default message "Pull request title"). With merge
  commits, every commit of the branch counts and its subjects are not checked.
- **Re-runs.** Only the commit at the tip of `main` is released: re-running an old release run fails
  instead of publishing an older version. If publishing failed, use "Re-run failed jobs".
- **What a release contains.** The tag `vX.Y.Z`, a GitHub release with generated notes, and the
  assets `MuzicBox-X.Y.Z.pkg`, `MuzicBox-X.Y.Z.zip` (the ad-hoc signed app) and `SHA256SUMS.txt`.
  The version is stamped into the bundle only (`MUZICBOX_VERSION` / `MUZICBOX_BUILD` in
  `scripts/build-app.sh`); `Support/Info.plist` keeps the value for local builds.
- **Dry run.** Actions → Release → Run workflow, pick a branch, leave **dry_run** ticked (the
  default), or from a terminal:

  ```bash
  gh workflow run release.yml --ref <branch> -f dry_run=true
  ```

  It runs the tests, builds and packages exactly like a release and uploads the assets as a workflow
  artifact kept for 3 days, with no tag and no release. When no commit warrants a release, the dry
  run builds the current version. A manual run with dry_run off publishes from `main` only.
- **Pull requests.** [.github/workflows/ci.yml](../.github/workflows/ci.yml) checks the PR title, runs
  the `next-version.sh` fixture test (`bash scripts/tests/next-version-test.sh`) on Linux, and the unit
  tests plus a release build on macOS. Changes that only touch Markdown or `docs/` skip CI.
- **Optional self-hosted runner.** GitHub-hosted macOS minutes count ×10 against the free monthly
  allowance of a private repository. To run the macOS jobs on your own Mac instead (free, unlimited,
  real audio devices): Settings → Actions → Runners → New self-hosted runner, follow the steps on the
  Mac, then add the repository variable `MACOS_RUNNER` (Settings → Secrets and variables → Actions →
  Variables) set to the runner's label, e.g. `self-hosted`. Without the variable the jobs use
  `macos-26` (the code needs the macOS 26 SDK). The runner executes the code of every pull request in the repository, so use it only
  while you are the only one who can open pull requests, ideally as a separate macOS user account.

## MIC ON / OFF (releasing the mic)

The **MIC ON/OFF** button is in the mixer window's top bar and in the menu-bar panel. It is manual
only; nothing releases the mic automatically.

- **MIC OFF**: MuzicBox **does not open the mic device** (macOS's orange mic indicator goes off, and
  START does not need the microphone permission). App audio (taps), the sub and the main speakers keep
  running. Channels whose source is the interface show `MIC OFF` and process nothing.
- Switching while running restarts the engine (~1 s of silence), like a source change.
- Check: with MIC OFF, the mic device's `DeviceIsRunningSomewhere` must be 0 (unless another app is
  using the mic). This line is written to the log and the self-test.
- **Caveat:** if the output device (or the sub or monitor device) has inputs of its own, for example a
  USB interface used as the output, macOS may still open those inputs while an app tap is active, so
  the mic indicator can light up. Core Audio has no way to exclude one device's inputs from an
  aggregate, so the app shows a warning line in the UI and the log instead of hiding it.

## 8-channel mixer UI

The window is laid out like a digital console in a dark "Console" theme (graphite panels, one colour
per processing block, red only for mute/clip/error, amber LCD level readouts, LED-segment meters; see
[docs/design/ui-redesign.md](design/ui-redesign.md)). Three zones, top to bottom: the top bar,
the editor ("màn hình") and the console. The console is always visible.

- **Top bar:** wordmark, START/STOP, MIC ON/OFF, the engine state light (`ĐÃ DỪNG`, `ĐANG MỞ…`,
  `MUTED`, `ON AIR`, `LỖI`), **MUTE ALL** (Space; reads `MUTED ALL` while on) and **PANIC** (Esc),
  the scene picker with `Lưu…`, health (latency, CPU, dropouts; click to open `Chẩn đoán`), the
  `IN → OUT` route (click to open `THIẾT LẬP`), the remote indicator, `Thiết lập` and minimise.
- **Editor:** a context selector `KÊNH · FX · MON · SUB · MAIN`; in the `KÊNH` context, a chip per
  channel with a source picks the channel (underlined in the source colour). Under it the **signal-chain bar** shows the blocks
  of the context in signal order, for example `NGUỒN › HPF › GATE › PRE COMP › CHỐNG HÚ › TUNE › EQ ›
  COMP › FADER` for a channel. Each block has a bypass LED (toggles the block without leaving the page),
  a one-line readout, and opens its page when clicked. `THIẾT LẬP` (tabs `Thiết bị & kết nối` and
  `Chẩn đoán`) and `SCENE` open in the same place, with a `Về mixer` key back to the last mixer page.
- **Console:** only channels with a source are shown, in both modes, then one `+ Thêm nguồn` slot that
  fills the lowest free channel (`ChannelBank`). A hidden channel gives up its feedback suppressor or
  autotune when a shown one needs the place. The FX, MON, SUB and MAIN masters are pinned on the right. Click a strip's
  scribble (name) to select it in the editor.
- **Source of each channel** (one interface at a time): off / a channel of the selected interface
  (**mono** or a **stereo pair**) / **one app** (or **Tất cả app**, all apps). Changing a source while
  running restarts the engine (~1.5 s). "All apps" leaves out MuzicBox itself and the apps other
  channels already take on their own, so nothing is heard twice. Defaults: CH 1 = input 1 (mic),
  CH 2 = the previously chosen app source.
- **Removing a channel** (`AppModel.removeChannel`, after a confirmation): the source goes off and the strip
  becomes neutral (`MixerSettings.blankChannel`), with its genre, recording and menu-bar selections
  cleared. The engine stops the I/O before it resets the strip, so a live mic never plays without its
  feedback suppressor or at a higher fader level. MUTE is kept. Refused while recording.
- **Each strip, in signal order:** GAIN and Ø (polarity) → HPF → GATE → PRE COMP (one-knob preamp
  compressor) → feedback suppression (if assigned) → TUNE (if assigned) → 4-band EQ → COMP → pan (mono
  source) or balance (stereo source) → MUTE / SOLO → fader → **MAIN / MON / SUB / FX** sends. Each
  block's light button enables or bypasses it.
- **EQ beside the fader:** each strip has an EQ on/off switch and LOW / L-MID / H-MID / HIGH gain
  knobs in the space next to its fader. The column sizes itself to the window (band names when there
  is room, knobs only when tight) and hides when too short. Click a band name to open the EQ page.
- **Sends:** MAIN is an on/off post-fader assign. MON, SUB and FX are level knobs, each with a **PRE**
  (pre-fader) switch. Defaults: MON = pre, SUB and FX = post.
- **SOLO = PFL:** while any channel is soloed, the MON bus carries only the soloed channels (pre-fader,
  post-comp) instead of the MON sends. MAIN is not affected.
- **Pan law:** **mono** sources use constant power, **−3 dB** per side of MAIN at centre (the old
  single-channel version played dual-mono at 0 dB, so the mic can be ~3 dB quieter at the same fader).
  Stereo sources use balance: 0 dB at centre, the opposite side is attenuated when offset.
- **Feedback suppression and TUNE:** each can be enabled on **at most 2 channels**; a third is refused
  with an explanation. Every feedback-suppressed channel has its own detector.
- **REVERB and ECHO:** two buses shared by all 8 channels, each fed by its own per-channel send
  (REV, ECHO, pre or post fader) and with its own return level and mute into MAIN. The reverb is
  MuzicBox's own FDN reverb (pre-delay, decay, size, damping, low/high cut, width, early reflections,
  modulation; 13 presets named like the old ones). The echo is a delay (time, feedback, low-pass) that
  can also feed the reverb ("Echo vào reverb", off by default). A switched-off effect's return is
  silent; neither adds latency to MAIN.
- **MONITOR:** a separate output device (headphones / monitor speakers) with its own master, mute,
  safety limiter and meter. Chosen on the MON strip or the MON page; without one the MON bus is unused.
- **SUB:** taken from the **MAIN crossover** (see SUB below) or used as an **aux** bus fed by each
  channel's SUB send.
- **MAIN:** MAIN OUT mute, `MAIN EQ` and `LIMIT` keys (open their pages), limiter GR (the limiter is
  always on), master fader, L/R meters and the large level readout. MUTE ALL and PANIC are in the top
  bar; SUB OUT mute is only on the SUB strip.

Knobs and faders: drag up/down, hold ⌥ for fine control, double-click for the default value. The MAIN
fader has no default, so a double-click never makes the speakers louder. Faders and mutes (channel,
master) are not stored in presets.

`MuzicBox --snapshot DIR` renders every editor page of the UI to PNG files without opening a window
(also at the 900 × 600 minimum window size, as `page-<name>-900x600.png`).

## Mac apps as sources (process taps)

Mix background music or video (Spotify, YouTube in Chrome/Safari, Apple Music…) into the speakers
together with the mic, without a virtual audio driver. Any channel can take an app as its source
(CH 2 by default).

- Choose the source **off / all apps / one app** on the strip (Mac and web). App strips are stereo, so
  they use balance instead of pan.
- Uses Core Audio *process taps* (macOS 14.2+; on macOS 26+ apps are matched by bundle ID, so an app
  that quits and relaunches is still captured). The taps join MuzicBox's private aggregate device:
  same I/O cycle and same clock as the mic.
- A tapped app's own output is muted for as long as MuzicBox holds the tap (so it isn't heard twice).
  The tap is kept across engine restarts (source change, MIC ON/OFF, device change or loss, failed
  start), so the app never bursts out of the default output during the gap. STOP, turning the channel
  off or quitting MuzicBox gives the app its normal output back.
- The aggregate does not use tap auto-start: MuzicBox starts the I/O itself, so the mixer (mic
  included) runs whether or not a tapped app is playing.
- macOS asks once for **system audio recording** permission → Allow (System Settings → Privacy &
  Security → Screen & System Audio Recording).
- App channels go through the same strip as every channel (EQ, comp, sends…).
- Browsers play audio through helper processes: Chrome = "Google Chrome" (helper), Safari =
  "Safari / WebKit".

## Yamaha-style EQ (4-band PEQ) — channels and the MAIN bus

- **Every channel (CH 1…8)** and **MAIN** use a 4-band PEQ laid out like the EQ of Yamaha digital
  consoles (CL/QL/Rivage, TF): **LOW / LOW-MID / HIGH-MID / HIGH**, defaults
  **125 Hz / 1 kHz / 4 kHz / 10 kHz**.
- Frequency 20 Hz–20 kHz in **1/12-octave steps** (ISO R40 preferred numbers: …, 100, 106, 112, 118,
  125, 132, 140, …), gain **±18 dB** in 0.1 dB steps, **Q 0.10–16**.
- LOW: **SHELF / PEAK / HPF**; HIGH: **SHELF / PEAK / LPF**; LOW-MID and HIGH-MID: PEAK.
- Drag the points on the graph (horizontal = frequency, vertical = gain) or turn the FREQ/GAIN/Q
  knobs. Available on the Mac and the web.
- The **MAIN EQ** sits on the sum of the channels, before the limiter, and feeds both the main speakers
  and the sub (like a sub fed from a matrix after the stereo-bus EQ). It is a system setting: not part
  of presets, remembered between launches.
- Old presets (3-band EQ) are converted to 4 bands on load: low shelf → LOW, mid → LOW-MID (< 1.5 kHz)
  or HIGH-MID, high shelf → HIGH; the response stays nearly the same.

## Session

`SessionState` is the live state: scene, scene name, channel routing (source, fader, mute, solo), master
level, MAIN OUT mute, sub, monitor mute, MIC ON/OFF and buffer size.

- `AppModel` saves it as JSON in `UserDefaults` (`session.state`) at most once a second while it changes,
  and when the app quits. The installer kills the running app, so saving only on quit would lose changes.
- The defaults live in `~/Library/Preferences/local.muzicbox.MuzicBox.plist`, which the installer does
  not touch: the session survives updates and reinstalls as long as the bundle ID stays the same.
- `SessionState.decodeLenient` reads each part on its own, so a field added, removed or damaged between
  versions only resets that field, to its safe-start value.
- `LaunchState.resuming` applies the safety latches: Advanced opens with MUTE ALL on and the engine
  stopped; Simple starts the engine with MIC OFF and the interface channels muted.
- The main input and output devices are stored only when the user picks them (`input.deviceUID`,
  `output.deviceUID`); otherwise they follow the macOS default. A picked output that is absent at launch
  is kept for the next launch, and this run uses the default.

## Output mutes

- **Advanced mode always launches with MUTE ALL on.** The other mutes are resumed as they were left; at
  the first launch all 8 channels, MAIN OUT, SUB OUT and MON are muted too.
- **MUTE ALL** (Space): silences everything (main speakers + sub). **PANIC** (Esc): like MUTE ALL,
  immediately.
- **MAIN OUT:** mutes only the main speakers (the sub keeps playing). **SUB OUT:** mutes only the sub
  (the main speakers keep playing). Both ramp over 5–10 ms, without clicks.
- After every engine (re)start the output fades in over 200 ms.

## SUB — a separate subwoofer output

- Sub modes: crossover from MAIN (below) or **aux** from the channels' SUB sends. The **SUB** strip
  (Mac and web): choose the **sub output device** (any output device other than the main output, for
  example "USB Audio Device"), ON, Ø (polarity), MUTE, level fader + meter. The **SUB** page has a
  response graph and every parameter.
- Sub signal = the main mix **after MASTER** (MUTE/PANIC silence the sub too), summed to mono →
  **subsonic HPF** (15–60 Hz, 24 dB/oct) → **crossover LPF** (40–200 Hz, Linkwitz-Riley 24 dB/oct) →
  **2-band EQ** (F/G/Q) → **polarity** (0°/180°) → **delay** 0–20 ms (time alignment with the mains)
  → level.
- **Main-speaker HPF:** cuts the mains' bass at the same crossover frequency (LR 24 dB/oct — the two
  halves sum flat and in phase). Switching it crossfades, without clicks.
- The sub device joins MuzicBox's private aggregate (drift-compensated) after the main output: for
  example mains = outputs 1–2, sub = 3–4. Changing the sub device while running restarts the engine
  (~1.5 s).
- Sub settings belong to the system/venue, **not to presets**; they are remembered between launches.

## macOS menu bar — quick mixer, minimize

- The MuzicBox icon in the menu bar (top right): 🔇 when MUTE ALL is on, sliders while running. Click
  it for the **quick mixer** panel, in the same Console style as the window: state light, CPU and
  START/STOP; **MIC · MUTE ALL · PANIC** in the same order as the top bar; the **EFFECT** row (see
  below); a row per level (**MAIN (OUT)**, the channels with a source, SUB, MON) with a coloured
  label, slider, meter, LCD level and mute key; the `Điều khiển web` and `Phím âm lượng → MAIN`
  switches; `Mở mixer`, the scene picker and `Thoát`.
- **EFFECT row:** five lit keys for the effects used most while singing. **TUNE**, **AUTO** (the
  AUTO key below, with a short readout such as `AUTO Am`, or `AUTO …` while listening) and **CHỐNG HÚ**
  act on the first channel whose source is an interface input; with several such channels a small
  menu picks the channel (remembered between launches). **ECHO** and **REVERB** switch those effects.
  Without a mic channel the first three are dimmed; when the 2-channel limit of autotune or the
  suppressor is reached, the panel says which channels use it.
- **Minimize:** the ⬆︎ button at the end of the mixer window's top bar (or the red close button) hides
  the window and the Dock icon; audio **keeps running**, controlled from the menu-bar icon (and the
  web). While the window is hidden the UI does not draw, so it uses less CPU.
- The **Điều khiển web** (web remote) switch in the panel turns phone control on/off; when on it shows
  the address, PIN and the number of connected devices.
- CPU saving: when nothing shows meters (window hidden or covered, panel closed, no phone connected),
  meters are read 2 times a second; opening the panel or window, or a phone connecting, brings them
  back to 30 a second at once. Audio, feedback suppression and the limiter are not affected.
- Reopen: menu-bar icon → open mixer. Quit: the quit button in the panel (or ⌘Q while the mixer window
  is open).

## Mac volume keys → MAIN

The **Phím âm lượng → MAIN** (volume keys → MAIN) switch in the menu-bar panel (off at every launch).
While it is on and the engine is running:

- Volume up / down (F12 / F11): MASTER ±2 dB; hold ⌥⇧ for ±0.5 dB. Never above 0 dB, never below
  −60 dB.
- Mute (F10): toggles MAIN OUT.
- A small console-style HUD (`MUZICBOX MAIN`, LCD level or `MUTED`, LED-segment bar) shows the MAIN
  level near the bottom centre of the screen. The macOS system volume does
  not change.

With the switch off or the engine stopped, the keys go back to macOS as usual. Requires the
**Accessibility** permission (System Settings → Privacy & Security → Accessibility). The app is
ad-hoc signed, so after a rebuild you may have to remove MuzicBox from that list and enable it again.

## Browser remote control (LAN)

Control the mixer from a phone or iPad in a browser, with nothing to install.

1. On the Mac: **THIẾT LẬP** (`Thiết bị & kết nối` tab), `Điều khiển từ xa` card → enable. It shows the address (for example
   `http://192.168.1.6:8080`), a QR code and a 4-digit **PIN**.
2. Put the phone on the **same Wi-Fi network** as the Mac, scan the QR code (or type the address),
   enter the PIN.
3. The phone gets: START/STOP, MUTE, PANIC, MASTER, input/output meters, MIC ON/OFF, the 8 channels
   (source, GAIN, fader, MUTE, SOLO, sends, pan/balance), the FX bus, MONITOR, every block's on/off and
   parameters (HPF, GATE, PRE COMP, feedback suppression + Ring out, TUNE, EQ, COMP, DELAY, REVERB),
   preset loading.

- Losing Wi-Fi only loses control; the audio keeps running. The page reconnects by itself.
- The PIN is remembered between launches; changing it disconnects every connected device. 10 wrong
  PINs within a minute lock that device out for a minute.
- The first time, macOS may ask to allow incoming connections → **Allow**.
- At events, use a dedicated 5 GHz router for the system rather than shared guest Wi-Fi.
- Technical: a small HTTP server on Network.framework (port 8080, or 8088/8090/8181 if taken).
  Commands: `POST /api/cmd`; state and meters: Server-Sent Events `GET /api/events` (~15 per second).
  Every remote value is clamped to the UI's range (MASTER at most 0 dB).

## Layout

```
Package.swift
Sources/
  MuzicBoxCore/           # core, no UI
    DeviceManager/        # Core Audio device list, hot-plug tracking
    Permissions/          # microphone permission (TCC)
    AudioEngineManager/   # AudioEngineManager, AggregateDevice, HardwareIO (AUHAL), ProcessTap
    DSP/                  # in-process AUv3 wrapping the C kernels + EffectsChain (Apple AUs)
    Presets/              # MixerSettings (scene, Codable, lenient JSON), ChainSettings (old preset format, conversion only), PresetStore
    FeedbackSuppressor/   # FeedbackDetector (vDSP FFT), NotchBank (notch logic), FeedbackSuppressor (thread)
    MediaKeys/            # Mac volume-key decoding and master stepping
    Remote/               # HTTP server, remote protocol
  CMuzicBoxDSP/           # audio-thread code: C/ObjC, no allocation, no locks
    mixer.c, peq.c        # 8-strip mixer + MAIN/MON/SUB/FX buses, 4-band PEQ
    stages.c              # input gain/meter, master/mute/clamp/meter, sub stage
    clean.c               # 24 dB/oct high-pass + noise gate + preamp comp
    compressor.c          # feed-forward compressor, no look-ahead
    feedback.c            # 12 biquad notches + sample ring buffer for the detector
    autotune.c            # YIN + pitch-synchronous delay-line pitch shifter
    io.m                  # AUHAL render callback → AVAudioEngine manual rendering
  MuzicBox/               # SwiftUI app
    MuzicBoxMain.swift    # entry point (+ --list-devices, --snapshot, --selftest)
    UI/, Remote/
Support/
  Info.plist              # NSMicrophoneUsageDescription, NSAudioCaptureUsageDescription
  MuzicBox.entitlements   # com.apple.security.device.audio-input
  installer/preinstall    # quits a running MuzicBox before the package installs
scripts/
  build-app.sh            # builds the .app and ad-hoc signs it
  make-installer.sh       # .pkg installer → /Applications
  test.sh
Tests/MuzicBoxCoreTests/
```

## Technical notes

### Autotune

Sits in the strip after feedback suppression and before the EQ (at most 2 channels). Off by default
and not part of the built-in presets. Enable it with the TUNE light on the channel strip (selected
channel) and adjust it on the TUNE page.

- **Pitch detection:** YIN on the 2× decimated signal (24 kHz), 70–1000 Hz. The difference window is
  aligned to the newest samples, so the measured pitch is that of the audio being shifted now (an
  older-aligned window measured audio ~23 ms old, which let vibrato and glides leak through).
  Normal mode: 21 ms window, a new estimate every ~5 ms. Signals below about −50 dBFS or without a
  clear period count as unvoiced, and the correction returns to 0.
- **Target note:** the nearest note of the **key + scale**: chromatic, major, minor, major pentatonic,
  minor pentatonic. A 0.15-semitone hysteresis keeps a note sung between two steps from flipping back
  and forth. At most ±3 semitones of correction.
- **Retune speed:** 20–80 ms corrects clearly but naturally; 150 ms or more is very light. **Amount**
  0–100 % is the share of the correction applied.
- **Mix (dry/wet):** 100 % = only the corrected voice (default). Lower values add the original voice.
  The dry voice is read from the same delay line and follows the shifter's read head, so when the
  singer is in tune the two are identical and there is no comb filtering. Middle values sound like a
  double. Mix 0 still carries the shifter's ~3–5 ms delay while TUNE is on.
- **Pitch shifting:** a delay line whose read head runs faster or slower by the pitch ratio. When the
  head drifts too far it jumps by a whole number of voice periods with a crossfade, so there is no
  phase jump and no click. Added delay is **about 3–5 ms** on average. A phase vocoder (like
  AVAudioUnitTimePitch) adds 40 ms or more and is unusable for live singing.
- With autotune on, the round trip is about **15.5 ms** at buffer 128 (about 12.8 ms at buffer 64).
- For **monophonic voice** only (one note at a time), not chords or backing tracks.
- **AUTO key (`TỰ ĐỘNG` on the TUNE page, the web remote and the menu-bar panel):** the autotune key
  follows the detected key of the music instead of a hand-picked one. It listens to **app channels
  only** (Mac apps as sources), never to the mic, so it needs a channel with an app source.
  Locking takes about **10–20 s** of music; a key change inside a song is followed after about
  **30 s**. `DÒ LẠI` drops the lock and listens again. Picking a key or a scale by hand turns AUTO
  off for that channel. A relative major and minor (C major / A minor) have the same notes, so
  either label gives the same correction. Not compensated for songs far from A = 440 Hz (detuned or
  speed-shifted tracks), which can lock to a neighbouring key.
- **Hard tune (rap/robot):** accepts rougher voicing (YIN dip 0.25, aperiodicity up to 0.45, level down
  to −60 dBFS), uses a half-length window (~10.7 ms) with a new estimate every ~2.7 ms, keeps the last
  correction for ~80 ms through consonants and breaths, and folds octave jumps (×2, ×½ of a pitch heard
  in the last ~100 ms) back. The estimate is de-jittered by an alpha-beta tracker (follows vibrato and
  glides without lag; a jump of more than 0.6 semitone is taken at once, so note steps stay instant),
  and the correction glides over 1 ms instead of stepping at every estimate — together these remove
  the harsh buzz an instant correction made on breathy voices. Pairs well with the minor pentatonic in
  the key of the beat. It can also tune breath or noise, so it is off by default.
- Autotune's delay grows for low voices because it jumps by whole voice periods (100 Hz = 10 ms
  period). A male rap voice around 100–150 Hz adds about 5–7 ms.
- Known limitation: with the speakers leaking into the mic, autotune also processes feedback and can
  turn it into a buzz after a while. Planned: skip pitches the feedback suppressor flags, and only
  correct while a real voice is present.
- Unit tests: `AutotuneTests.swift` (YIN accuracy, snapping, scales, amount/off, mix behaviour, latency,
  clicks) and `TuneStripTests.swift` (through a mixer strip at 128-frame blocks: notes at 87–330 Hz with
  vibrato are pulled to the semitone; hard tune flattens vibrato to < 40 % of the input; normal mode
  keeps the vibrato; breathy-voice wobble stays < 5 ¢ per block in hard mode; noise alone is never
  taken for a pitch).

### Feedback suppression (phase 3)

```
audio thread:  HPF/Gate/Preamp comp → [FeedbackStage: 12 biquad notches] → EQ → …
                              │ writes the (post-HPF) input into a lock-free ring buffer
detector thread (every 5 ms): ▼
               FFT 4096, hop 512, Hann (vDSP) → peak picking → tracking over time
               → NotchBank decides → writes notch depths (atomic) → audio thread ramps 3 dB/30 ms
```

A peak counts as feedback only when it meets **all** of these conditions. Every threshold is
adjustable on the feedback page.
1. It stands above the surrounding spectrum average (±4…40 bins) by ≥ **PAPR** (default 15 dB).
2. It persists for ≥ **300 ms**.
3. Its frequency moves ≤ **4 Hz** over that time. The frequency is resolved below one bin by parabolic
   interpolation. A voice with ±5 Hz vibrato moves about 10 Hz, so it is not cut.
4. **It is not part of a harmonic series.** The app looks for clear peaks at 2×, 3×, ½, ⅓ of the
   frequency, within 1.5 % and no more than 20 dB weaker. A voice always has harmonics; feedback usually
   has a single frequency.
5. Its level is **rising or holding** (not decaying).

Notches:
- Up to 12 notches, Q 30. Each detection cuts **−3 dB** deeper, down to **−18 dB**. Two cuts at the same
  frequency are at least ~85 ms apart.
- **Live notches** (orange) release +3 dB every 2 s after 15 s without feedback.
- **Fixed notches** (purple) come from Ring out. They never release and are saved in the preset
  (`notches`).
- **Ring out / Learn:** press the button and raise the master slowly. Each time it rings, the app
  places a fixed notch. Stop learning, then save the preset.
- Ring out creates at most **8 fixed notches** (adjustable 0–10). The remaining slots are always kept
  for live notches during use. If an old preset has more, the deepest ones are kept.
- **Clustered-notch warning:** 3 or more notches within one octave with an average depth ≤ −9 dB mean
  that whole band has loop gain > 1, and narrow notches only chase the feedback from one frequency to
  the next. The "cut EQ at …" button uses an EQ mid band for a broad −3 dB cut; press again to cut
  more. Then reset all notches and ring out again.

Unit tests with synthetic signals (`Tests/MuzicBoxCoreTests/FeedbackTests.swift`):
- rising sines at 315 Hz / 1.23 kHz / 4.2 kHz → a notch within ±3 Hz;
- a fake voice (8 harmonics, ±5 Hz vibrato) at 110/220/330 Hz for 2 s → no notch;
- a steady sung note without vibrato → no notch (thanks to the harmonic check);
- 3 s of white noise → no notch;
- **closed loop:** a simulated room ringing at 2 kHz (5 ms delay, loop gain > 1). The app must place a
  notch near 2 kHz and stop the ringing.

### Effects chain (one strip)

```
Each strip (C): source → trim/Ø → HPF+Gate+Preamp comp → feedback (if assigned) → Autotune (if assigned) → 4-band EQ → Compressor → pan/balance → fader/mute → sends
MAIN bus: sum of the strips + FX return → MAIN EQ → Limiter (AU PeakLimiter, always on) → OutputStage (master, mute)
FX bus:   FX sends → Delay (AVAudioUnitDelay) → Reverb (AVAudioUnitReverb) → return
```

- **Compressor:** a C compressor with no look-ahead (no added latency), soft knee and a plain ratio.
  The Apple DynamicsProcessor option was dropped (5.33 ms look-ahead); old presets that used it are
  converted to the C compressor.
- **Limiter:** PeakLimiter at 0 dBFS. Its attack time is its look-ahead, 1 ms by default. The master
  volume sits *after* the limiter, so it can only make the signal quieter.
- **DSP latency** (look-ahead of the active blocks) is added to the estimated latency. With the
  built-in presets at buffer 128: about 12.1 ms.
- **Bypass:** Apple blocks use the AU's `bypass`. C blocks use atomic flags (compressor 10 ms
  crossfade, gate 5 ms fade). Parameters reach the audio thread through the AU parameter API or
  atomics, never a lock.

### Audio path (phase 1)

```
DGM20 ────┐                                          ┌─> External Headphones (MR4)
          ├─ private aggregate (clock = speakers, ───┤
speakers ─┘   drift compensation for the mic)        │
               │                                     │
          AUHAL (in + out, one IO cycle)  ───────────┘
               │ render callback (C/ObjC)
               ▼
   C mixer (8 strips, buses) → AVAudioEngine (manual rendering, realtime)
   → FX, MAIN EQ, limiter → OutputStage (master, mute, clamp, meter)
```

- **Why not AVAudioEngine's own input/output nodes:** on macOS, creating `engine.inputNode` makes the
  engine build an aggregate from the *system default* devices (`CADefaultDeviceAggregate`). After a
  device change, the input node is stuck with a 0-channel format (verified on this machine). So the app
  drives its own AUHAL on its own aggregate and runs AVAudioEngine in manual-rendering mode inside the
  callback. Mic → processing → speakers stay in one IO cycle, with no added latency.
- **Clock drift:** the mic and the speakers have separate clocks. The aggregate uses the speakers as
  the main clock and enables drift compensation for the mic (Core Audio resamples it slightly). The
  app destroys the aggregate on STOP or quit; if the app crashes, macOS removes the private aggregate.
- **Estimated latency** = 2 × buffer + the mic's and the speakers' hardware latency (device latency,
  safety offset, stream latency). It does not include the small delay of the drift-compensation
  resampler. Bluetooth and AirPlay outputs add their own delay (about 150 ms and 2 s on the devices
  tried), which the buffer size does not change; `THIẾT LẬP`, a Simple-mode banner and the latency
  tooltip warn about it.
- **Device lost while running:** the app stops and MUTES rather than switching to another device, to
  avoid feedback through different speakers. If a device changes sample rate or channel layout, the app
  restarts by itself; more than 5 changes within 10 s stops it.
- **Debug overlay:**
  - *Dropout*: the HAL timeline jumped, i.e. audio was lost or repeated.
  - *HAL overload*: Core Audio reported a missed deadline.
  - *Render over budget*: the processing chain took longer than one buffer.
  - *CPU chain*: the share of one buffer period the callback used.

- The app is **not sandboxed**. It creates private aggregate devices and process taps, and later phases
  load third-party AU plugins; the sandbox would get in the way.
- The build machine has only the Command Line Tools. In this SDK SwiftUI's `@State` is a macro whose
  plugin ships only with Xcode, so the UI **does not use `@State`**. State lives in `@Observable`
  classes (`AppModel`, `DeviceManager`).
