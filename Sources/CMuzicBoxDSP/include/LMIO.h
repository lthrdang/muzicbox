// Hardware I/O: one AUHAL on our device (output always, input only when something is captured); its
// render callback pulls the inputs, runs AVAudioEngine in manual-rendering (realtime) mode, and writes
// the result to the speakers — all inside a single IO cycle. The callback is plain C/Objective-C: no
// Swift runtime on the audio thread.
//
// Two engine feeds:
// - mixer attached (the app): capture → lm_mixer_process (8 strips + buses) → the engine's input node
//   serves the mixer MAIN bus (stereo) and the FX source stage reads the FX bus; after the engine the
//   sub (crossover from main, or aux from the SUB bus) and the monitor (MON bus) go to their outputs.
// - no mixer (legacy single-mic path, kept for tests): the input node serves `micView`.
#pragma once

#include "CMuzicBoxDSP.h"
#include <AudioToolbox/AudioToolbox.h>

typedef struct {
    AudioUnit unit;

    // Capture: every input channel of the device, plus an engine-facing view of the mic channels.
    // deviceInputChannels == 0 (MIC OFF, no tap) ⇒ output-only AUHAL: no capture, no AudioUnitRender.
    LMInBuffer capture;
    uint32_t inputChannels;    // channels captured from the device (0 = input element disabled)
    AudioBufferList *micView;
    uint32_t micOffset;        // first mic channel within the device's inputs
    uint32_t micChannels;      // channels exposed to the engine (1 or 2)
    // MIC OFF: the engine still pulls micView (same graph shape), served from this zeroed buffer.
    bool micFromDevice;
    LMInBuffer micSilence;
    // App audio (process tap) channels inside the same capture; read by the app-channel stage.
    AudioBufferList *appView;  // always allocated (2 buffers); mNumberBuffers = 0 when there is no tap
    uint32_t appOffset;
    uint32_t appChannels;      // 0 = no app input

    // 8-input mixer (permanent, owned by the caller; NULL = legacy path). Set before the AUHAL starts.
    LMMixer *mixer;
    AudioBufferList *mainView; // 2 buffers onto the mixer MAIN bus: what the engine's input node serves
    AudioBufferList *fxView;   // 2 buffers onto the mixer FX bus: read by the FX source stage

    // Sub out: the sub stage runs on the engine output; its signal goes to `subChannels` device outputs
    // starting at `subOffset` (0 channels = no sub device). Set before the AUHAL starts.
    LMSubStage *sub;
    uint32_t subOffset;
    uint32_t subChannels;

    // Monitor out (mixer only): MON bus → monitor stage → `monChannels` device outputs at `monOffset`.
    LMMonitorStage *monitor;
    uint32_t monOffset;
    uint32_t monChannels;      // 0 = no monitor device; 1 = mono device (gets (L+R)/2)

    // Engine output (stereo) before it is copied to the device's output channels.
    LMInBuffer engineOut;
    void *renderBlock;         // retained AVAudioEngineManualRenderingBlock (NULL = output silence)

    int32_t testCapture;       // lm_io_test_inject_capture: the capture holds injected samples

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
} LMIO;

void lm_io_init(LMIO *io);
/// `deviceInputChannels` may be 0 (output only), at most LM_MAX_CAPTURE_CHANNELS. `micFromDevice`
/// false = MIC OFF: the engine gets `micChannels` of silence and `micOffset` is ignored. Not real-time.
/// Clears any attached mixer/monitor (attach them after allocating).
bool lm_io_allocate(LMIO *io, uint32_t deviceInputChannels, bool micFromDevice, uint32_t micOffset, uint32_t micChannels,
                    uint32_t appOffset, uint32_t appChannels, uint32_t maxFrames, double sampleRate);
/// The engine-facing mic buffers as of the last cycle (tests / debugging).
const AudioBufferList *lm_io_mic_view(const LMIO *io);
/// Attaches the sub stage (permanent, owned by the caller) and where its outputs go. Not real-time.
void lm_io_set_sub(LMIO *io, LMSubStage *sub, uint32_t subOffset, uint32_t subChannels);
/// Attaches the mixer (already allocated with maxFrames ≥ the AUHAL's; NULL detaches). From then on the
/// engine's input node serves the MAIN bus (bind with a 2-channel format). Not real-time; before
/// lm_io_bind_engine and before the AUHAL starts. False if the bus views cannot be allocated.
bool lm_io_set_mixer(LMIO *io, LMMixer *mixer);
/// Attaches the monitor stage and its device outputs (0 channels = none). Not real-time.
void lm_io_set_monitor(LMIO *io, LMMonitorStage *monitor, uint32_t monOffset, uint32_t monChannels);
/// Stable pointer (valid while allocated) for lm_app_set_source.
const AudioBufferList *lm_io_app_view(const LMIO *io);
/// The FX bus view (2 buffers, valid while a mixer is attached) for lm_app_set_source of the FX source.
const AudioBufferList *lm_io_fx_view(const LMIO *io);
/// The MAIN bus view the engine's input node serves (tests / debugging).
const AudioBufferList *lm_io_main_view(const LMIO *io);
void lm_io_deallocate(LMIO *io);

/// The AURenderCallback installed on the AUHAL's output element. refCon = LMIO *.
OSStatus lm_io_render(void *refCon, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                      UInt32 bus, UInt32 frames, AudioBufferList *ioData);

/// lm_io_render typed as AURenderCallback (exact nullability for Swift).
AURenderCallback lm_io_render_callback(void);

/// Test hook: fills the capture buffer with `channels` × `frames` samples (non-interleaved, channel-major)
/// so lm_io_render can run without an AUHAL; the next render uses it instead of AudioUnitRender.
/// Not real-time. False if the capture is smaller than `channels` or frames exceed its capacity.
bool lm_io_test_inject_capture(LMIO *io, const float *samples, uint32_t channels, uint32_t frames);

uint64_t lm_io_cycles(const LMIO *io);
uint64_t lm_io_discontinuities(const LMIO *io);
uint64_t lm_io_input_errors(const LMIO *io);
uint64_t lm_io_render_errors(const LMIO *io);
uint64_t lm_io_over_budget(const LMIO *io);
float lm_io_cpu_load(const LMIO *io);
float lm_io_cpu_peak(const LMIO *io);

#ifdef __OBJC__
@class AVAudioEngine;
@class AVAudioFormat;

/// Installs the engine's manual-rendering input block (serving the MAIN bus view when a mixer is
/// attached, `micView` otherwise) and retains its render block.
/// Call after enableManualRenderingMode and before connecting the input node. Not real-time.
bool lm_io_bind_engine(LMIO *io, AVAudioEngine *engine, AVAudioFormat *micFormat);
/// Releases the render block. Only call once the AUHAL is stopped.
void lm_io_unbind_engine(LMIO *io);
#endif
