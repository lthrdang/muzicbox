// Hardware I/O: one AUHAL on our device (output always, input only when something is captured); its
// render callback pulls the inputs, runs AVAudioEngine in manual-rendering (realtime) mode, and writes
// the result to the speakers — all inside a single IO cycle. The callback is plain C/Objective-C: no
// Swift runtime on the audio thread.
//
// Two engine feeds:
// - mixer attached (the app): capture → mb_mixer_process (8 strips + buses) → the engine's input node
//   serves the mixer MAIN bus (stereo) and the reverb / echo source stages read their buses; after the engine the
//   sub (crossover from main, or aux from the SUB bus) and the monitor (MON bus) go to their outputs.
// - no mixer (legacy single-mic path, kept for tests): the input node serves `micView`.
#pragma once

#include "CMuzicBoxDSP.h"
#include <AudioToolbox/AudioToolbox.h>

typedef struct {
    AudioUnit unit;

    // Capture: every input channel of the device, plus an engine-facing view of the mic channels.
    // deviceInputChannels == 0 (MIC OFF, no tap) ⇒ output-only AUHAL: no capture, no AudioUnitRender.
    MBInBuffer capture;
    uint32_t inputChannels;    // channels captured from the device (0 = input element disabled)
    AudioBufferList *micView;
    uint32_t micOffset;        // first mic channel within the device's inputs
    uint32_t micChannels;      // channels exposed to the engine (1 or 2)
    // MIC OFF: the engine still pulls micView (same graph shape), served from this zeroed buffer.
    bool micFromDevice;
    MBInBuffer micSilence;
    // App audio (process tap) channels inside the same capture; read by the app-channel stage.
    AudioBufferList *appView;  // always allocated (2 buffers); mNumberBuffers = 0 when there is no tap
    uint32_t appOffset;
    uint32_t appChannels;      // 0 = no app input

    // 8-input mixer (permanent, owned by the caller; NULL = legacy path). Set before the AUHAL starts.
    MBMixer *mixer;
    AudioBufferList *mainView; // 2 buffers onto the mixer MAIN bus: what the engine's input node serves
    AudioBufferList *reverbView;   // 2 buffers onto the mixer REVERB bus: read by the reverb source stage
    AudioBufferList *echoView;     // 2 buffers onto the mixer ECHO bus: read by the echo source stage

    // Sub out: the sub stage runs on the engine output; its signal goes to `subChannels` device outputs
    // starting at `subOffset` (0 channels = no sub device). Set before the AUHAL starts.
    MBSubStage *sub;
    uint32_t subOffset;
    uint32_t subChannels;

    // Monitor out (mixer only): MON bus → monitor stage → `monChannels` device outputs at `monOffset`.
    MBMonitorStage *monitor;
    uint32_t monOffset;
    uint32_t monChannels;      // 0 = no monitor device; 1 = mono device (gets (L+R)/2)

    // Engine output (stereo) before it is copied to the device's output channels.
    MBInBuffer engineOut;
    void *renderBlock;         // retained AVAudioEngineManualRenderingBlock (NULL = output silence)

    int32_t testCapture;       // mb_io_test_inject_capture: the capture holds injected samples

    // Recorder (NULL = none): every IO cycle is bracketed by mb_rec_begin / mb_rec_commit.
    MBRecorder *recorder;

    double sampleRate;
    double secondsPerTick;
    double expectedSampleTime;
    int32_t hasExpected;

    // Stats (audio → UI)
    uint64_t cycles;
    uint64_t discontinuities;  // HAL timeline jumps = dropped/repeated audio
    uint64_t inputErrors;      // AudioUnitRender(mic) failures
    uint64_t renderErrors;     // engine render failures
    uint64_t overBudget;       // cycles slower than the buffer period
    float cpuLoad;
    float cpuPeak;
} MBIO;

void mb_io_init(MBIO *io);
/// `deviceInputChannels` may be 0 (output only), at most MB_MAX_CAPTURE_CHANNELS. `micFromDevice`
/// false = MIC OFF: the engine gets `micChannels` of silence and `micOffset` is ignored. Not real-time.
/// Clears any attached mixer/monitor (attach them after allocating).
bool mb_io_allocate(MBIO *io, uint32_t deviceInputChannels, bool micFromDevice, uint32_t micOffset, uint32_t micChannels,
                    uint32_t appOffset, uint32_t appChannels, uint32_t maxFrames, double sampleRate);
/// The engine-facing mic buffers as of the last cycle (tests / debugging).
const AudioBufferList *mb_io_mic_view(const MBIO *io);
/// Attaches the sub stage (permanent, owned by the caller) and where its outputs go. Not real-time.
void mb_io_set_sub(MBIO *io, MBSubStage *sub, uint32_t subOffset, uint32_t subChannels);
/// Attaches the mixer (already allocated with maxFrames ≥ the AUHAL's; NULL detaches). From then on the
/// engine's input node serves the MAIN bus (bind with a 2-channel format). Not real-time; before
/// mb_io_bind_engine and before the AUHAL starts. False if the bus views cannot be allocated.
bool mb_io_set_mixer(MBIO *io, MBMixer *mixer);
/// Attaches the monitor stage and its device outputs (0 channels = none). Not real-time.
void mb_io_set_monitor(MBIO *io, MBMonitorStage *monitor, uint32_t monOffset, uint32_t monChannels);
/// Attaches the recorder (NULL detaches): mb_io_render then calls mb_rec_begin at the start of every
/// cycle and mb_rec_commit at its end, so the taps of the mixer (mb_mixer_set_recorder) and of the
/// output stage (mb_output_set_recorder) write into the same cycle. A cycle that only outputs silence
/// (engine not bound, buffers not ready) still records `frames` of silence, so a take keeps its
/// wall-clock length. The recorder must outlive the attachment; mb_io_init clears it, mb_io_allocate
/// keeps it. Detach only while the recorder is Idle or the AUHAL is stopped.
void mb_io_set_recorder(MBIO *io, MBRecorder *recorder);
/// Stable pointer (valid while allocated) for mb_app_set_source.
const AudioBufferList *mb_io_app_view(const MBIO *io);
/// The REVERB / ECHO bus views (2 buffers, valid while a mixer is attached) for mb_app_set_source of
/// the reverb and echo source stages.
const AudioBufferList *mb_io_reverb_view(const MBIO *io);
const AudioBufferList *mb_io_echo_view(const MBIO *io);
/// The MAIN bus view the engine's input node serves (tests / debugging).
const AudioBufferList *mb_io_main_view(const MBIO *io);
void mb_io_deallocate(MBIO *io);

/// The AURenderCallback installed on the AUHAL's output element. refCon = MBIO *.
OSStatus mb_io_render(void *refCon, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                      UInt32 bus, UInt32 frames, AudioBufferList *ioData);

/// mb_io_render typed as AURenderCallback (exact nullability for Swift).
AURenderCallback mb_io_render_callback(void);

/// Test hook: fills the capture buffer with `channels` × `frames` samples (non-interleaved, channel-major)
/// so mb_io_render can run without an AUHAL; the next render uses it instead of AudioUnitRender.
/// Not real-time. False if the capture is smaller than `channels` or frames exceed its capacity.
bool mb_io_test_inject_capture(MBIO *io, const float *samples, uint32_t channels, uint32_t frames);

uint64_t mb_io_cycles(const MBIO *io);
uint64_t mb_io_discontinuities(const MBIO *io);
uint64_t mb_io_input_errors(const MBIO *io);
uint64_t mb_io_render_errors(const MBIO *io);
uint64_t mb_io_over_budget(const MBIO *io);
float mb_io_cpu_load(const MBIO *io);
float mb_io_cpu_peak(const MBIO *io);

#ifdef __OBJC__
@class AVAudioEngine;
@class AVAudioFormat;

/// Installs the engine's manual-rendering input block (serving the MAIN bus view when a mixer is
/// attached, `micView` otherwise) and retains its render block.
/// Call after enableManualRenderingMode and before connecting the input node. Not real-time.
bool mb_io_bind_engine(MBIO *io, AVAudioEngine *engine, AVAudioFormat *micFormat);
/// Releases the render block. Only call once the AUHAL is stopped.
void mb_io_unbind_engine(MBIO *io);
#endif
