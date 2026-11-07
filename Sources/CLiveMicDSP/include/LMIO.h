// Hardware I/O: one AUHAL (input + output enabled) on our device; its render callback pulls the
// mic, runs AVAudioEngine in manual-rendering (realtime) mode, and writes the result to the speakers —
// all inside a single IO cycle. The callback is plain C/Objective-C: no Swift runtime on the audio thread.
#pragma once

#include "CLiveMicDSP.h"
#include <AudioToolbox/AudioToolbox.h>

typedef struct {
    AudioUnit unit;

    // Capture: every input channel of the device, plus an engine-facing view of the mic channels.
    LMInBuffer capture;
    AudioBufferList *micView;
    uint32_t micOffset;        // first mic channel within the device's inputs
    uint32_t micChannels;      // channels exposed to the engine (1 or 2)
    // App audio (process tap) channels inside the same capture; read by the app-channel stage.
    AudioBufferList *appView;  // always allocated (2 buffers); mNumberBuffers = 0 when there is no tap
    uint32_t appOffset;
    uint32_t appChannels;      // 0 = no app input

    // Sub out: the sub stage runs on the engine output; its signal goes to `subChannels` device outputs
    // starting at `subOffset` (0 channels = no sub device). Set before the AUHAL starts.
    LMSubStage *sub;
    uint32_t subOffset;
    uint32_t subChannels;

    // Engine output (stereo) before it is copied to the device's output channels.
    LMInBuffer engineOut;
    void *renderBlock;         // retained AVAudioEngineManualRenderingBlock (NULL = output silence)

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
bool lm_io_allocate(LMIO *io, uint32_t deviceInputChannels, uint32_t micOffset, uint32_t micChannels,
                    uint32_t appOffset, uint32_t appChannels, uint32_t maxFrames, double sampleRate);
/// Attaches the sub stage (permanent, owned by the caller) and where its outputs go. Not real-time.
void lm_io_set_sub(LMIO *io, LMSubStage *sub, uint32_t subOffset, uint32_t subChannels);
/// Stable pointer (valid while allocated) for lm_app_set_source.
const AudioBufferList *lm_io_app_view(const LMIO *io);
void lm_io_deallocate(LMIO *io);

/// The AURenderCallback installed on the AUHAL's output element. refCon = LMIO *.
OSStatus lm_io_render(void *refCon, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                      UInt32 bus, UInt32 frames, AudioBufferList *ioData);

/// lm_io_render typed as AURenderCallback (exact nullability for Swift).
AURenderCallback lm_io_render_callback(void);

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

/// Installs the engine's manual-rendering input block (serving `micView`) and retains its render block.
/// Call after enableManualRenderingMode and before connecting the input node. Not real-time.
bool lm_io_bind_engine(LMIO *io, AVAudioEngine *engine, AVAudioFormat *micFormat);
/// Releases the render block. Only call once the AUHAL is stopped.
void lm_io_unbind_engine(LMIO *io);
#endif
