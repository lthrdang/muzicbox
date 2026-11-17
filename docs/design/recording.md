# Recording

One file per source (MIX plus chosen channels), all sample-aligned, written while the console stays
live. This document covers the session layer (PR3). The ring and taps are documented in
`Sources/CMuzicBoxDSP/include/MBRecorder.h`. The file writers are in `Sources/MuzicBoxCore/Recording/`.

## Data path

```
IO thread (mb_io_render)                      writer queue (every 50 ms)                 disk
  mb_rec_begin ─ strip taps (mixer.c) ─┐
               ─ MIX tap (stages.c)  ──┼→ MBRecorder ring (18 planar ch) → drain round → RecordingFileWriter per stem
  mb_rec_commit ───────────────────────┘     gap queue  ─────────────────→ silence      (WAV24 / WAVf32 / M4A)
```

- Strip `i` uses ring channels `2i` and `2i+1` (stereo strips only). MIX uses channels 16 and 17.
  `RecordingPlan` maps the selected sources to stems from the strip widths of the running engine.
  A selected channel with no active input is skipped and logged.
- Taps:
  - Processed = after the compressor, before pan, fader and mute.
  - Raw = after trim and polarity.
  - MIX = post-limiter, before master volume, MUTE ALL and the start fade. So a muted console still
    records.
- The MIX tap comes after the limiter, so it lags the stems by the limiter look-ahead. The MIX stem
  drops its first `round((BusEffects.mainLatency + main EQ latency) × rate)` frames. At close, every stem
  is padded with silence to the same length.
  - Raw stems of an autotuned strip run ahead of MIX by the autotune delay. This is not compensated, and
    it is logged.
  - The trim is fixed when the take starts.

## Threads

| Thread | Owns | Talks to the others through |
|---|---|---|
| IO (real-time) | the producer side of the ring | atomics only, as in PR1 |
| Writer queue (`local.muzicbox.recording`) | the take, the writers, the scratch buffers | a `DispatchSourceTimer` every 50 ms; `onEvent` → `DispatchQueue.main.async` |
| Main actor | `RecordingController`, `AudioEngineManager` | `queue.sync` into the session |

- The render thread never signals and never allocates. The writer queue polls the ring.
- Events always reach the main thread asynchronously. Main reaches the queue with `queue.sync`. So
  there is no lock-order inversion.
- The ring (~9.4 MB, `mb_rec_allocate`) is allocated on the first take and kept for the app's life.
- The ring is attached to the mixer, the IO and the output stage only after allocation. It is attached
  again after every engine build, before `mb_rec_start`.

## Consumer round

One round per wake, following the PR1 contract:

1. Take one `mb_rec_available` snapshot.
2. Pop every gap.
3. Copy the audio up to each gap position in 4096-frame chunks. Write `gap.length` frames of silence
   into every stem. Keep any gap beyond the window for the next round.
4. Call `mb_rec_advance`.

Gaps keep every file on wall-clock time. When the take ends, one more round runs, then
`mb_rec_take_final_gap` runs.

## State machine

Controller (`RecordingState`):

```
idle ─start─▶ recording ─stop─▶ finalizing ─files closed─▶ idle
                 │                   ▲
                 ├─disk/write error──┘ (then failed(error))
                 └─engine teardown─▶ waitingForEngine ─engine runs─▶ recording (new take)
failed(error) ─start─▶ recording        waitingForEngine ─stop / STOP / device lost / failure─▶ idle
```

Writer queue: `none → running → stopping → none`. On `stopping` the queue waits for the IO thread to
acknowledge Idle. If no acknowledgement arrives within 2 s, it reports `stalled`, and the engine
restarts.

## Lifecycle

- **Arm and disarm.** `mb_rec_arm` runs only while the ring is Idle. The ring is Idle either when the
  IO thread acknowledged `mb_rec_stop`, or after `mb_rec_halt`. PR1 replaced the planned rule ("after
  `mb_io_cycles` advanced by two") with this acknowledgement.
- **REC never starts the engine.** `start()` without a running engine gives `engineNotRunning`.
- **`teardown()`.** The take is finalized synchronously right after `hardware.dispose()`, which
  calls `AudioOutputUnitStop`, disposes the AUHAL and releases the IO buffers. No IO cycle can run
  after that, so `mb_rec_halt` is legal. The ring is permanent, so no recorded audio is lost. The
  `MBIO` struct, the output stage and the mixer buffers are freed after that. The header asks to stop
  the take "before the AUHAL is disposed". The order here is equivalent, because the halt needs only a
  stopped AUHAL.
- **Restart.** A source change, MIC ON/OFF, a device or rate change, or `applyRouting` goes through
  teardown and `startEngine`. `engineDidStart` then starts a new take with the same settings, a new
  timestamp and the new rate. This is logged.
- **Ends for good.** STOP, a lost device, an engine failure, too many restarts and
  `applicationWillTerminate` (which calls `engine.stop()`) clear the intent. The take is finalized by
  the teardown.
- **Sleep.** `ProcessInfo.beginActivity(.idleSystemSleepDisabled)` is held while a take runs.

## File naming

`RecordingNaming.takeURLs` names the files: `<yyyy-MM-dd_HH-mm-ss>_Mix.wav`, `…_CH1-<sanitized name>.wav`.
All files of a take share one prefix, and an existing take is never overwritten. The destination
defaults to `~/Music/MuzicBox/`. It is stored as a plain path in `UserDefaults` (`rec.destination`),
next to `rec.sources`, `rec.tap` and `rec.format`.

## Failure modes

| Case | Detection | Result |
|---|---|---|
| Free space below 500 MB | before start; every 5 s | refuse / finalize, `failed(diskLow)` |
| Folder not writable (TCC, read-only) | create + probe file at start | `failed(destinationNotWritable)` |
| Volume unplugged | `/Volumes/<name>` missing at start; folder missing every 5 s; write errors | `failed(destinationMissing)` or `failed(file(…))` |
| Write or encode error | writer throws | stop, close every file, `failed(file(e))` |
| M4A above 48 kHz | at start, also for an automatic new take | refused with `unsupportedSampleRate`, no fallback to WAV |
| Ring overrun | gap events, `mb_rec_dropped_frames` | silence inserted, dropped frames/ms exposed |
| IO thread stops acknowledging | 2 s in `stopping` | engine restart, whose teardown halts and finalizes |

M4A refuses high rates rather than silently switching to WAV. The user chose M4A for small files, and
a different format without being asked would surprise them.

All errors have an English `description` for the log and a Vietnamese `userMessage` for the UI.
