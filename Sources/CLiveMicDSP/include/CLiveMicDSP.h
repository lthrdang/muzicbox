// Real-time DSP kernels for LiveMic.
//
// Everything in the *_process functions runs on the Core Audio render thread:
// no allocation, no locks, no Objective-C/Swift runtime. Parameters (UI → audio) and
// meters (audio → UI) are plain fields accessed with relaxed atomics through the
// accessor functions below; Swift never touches the struct fields directly.
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <CoreAudio/CoreAudioTypes.h>

#define LM_MAX_CHANNELS 16

// MARK: - Atomics

static inline float lm_load_f(const float *p) { float v; __atomic_load(p, &v, __ATOMIC_RELAXED); return v; }
static inline void lm_store_f(float *p, float v) { __atomic_store(p, &v, __ATOMIC_RELAXED); }
static inline int32_t lm_load_i32(const int32_t *p) { return __atomic_load_n(p, __ATOMIC_RELAXED); }
static inline void lm_store_i32(int32_t *p, int32_t v) { __atomic_store_n(p, v, __ATOMIC_RELAXED); }
static inline uint64_t lm_load_u64(const uint64_t *p) { return __atomic_load_n(p, __ATOMIC_RELAXED); }
static inline void lm_add_u64(uint64_t *p, uint64_t v) { __atomic_fetch_add(p, v, __ATOMIC_RELAXED); }

/// Host time in mach ticks (real-time safe).
uint64_t lm_now(void);
/// Seconds per mach tick.
double lm_ticks_to_seconds(void);

// MARK: - Buffers

/// Pre-allocated buffer the AU pulls its input into.
typedef struct {
    AudioBufferList *abl;      // `channels` non-interleaved float buffers
    float *storage;            // (max(in, out) channels) × capacity floats
    uint32_t channels;         // input channels
    uint32_t storageChannels;
    uint32_t capacity;         // frames
} LMInBuffer;

/// Resets `abl` to point at our storage with `frames` valid frames. NULL if frames > capacity.
AudioBufferList *lm_inbuffer_prepare(LMInBuffer *b, uint32_t frames);

// MARK: - Meter (audio → UI)

typedef struct {
    float peak;        // linear, decaying peak hold
    float rms;         // linear, smoothed
    float meanSquare;  // internal
    uint64_t clips;    // samples at/over full scale
} LMMeter;

// MARK: - Input stage: channel select → input gain → meter

typedef enum { LMChannelLeft = 0, LMChannelRight = 1, LMChannelMix = 2 } LMChannelMode;

typedef struct {
    // Parameters (UI → audio)
    float gainDb;
    int32_t channelMode;
    // Audio-thread state
    double sampleRate;
    float gain, gainCoef;
    double expectedSampleTime;
    int32_t hasExpected;
    LMInBuffer in;
    // Stats (audio → UI)
    LMMeter meter;
    uint64_t discontinuities;  // gaps/overlaps in the input timeline = dropped or repeated audio
    uint64_t cycles;
} LMInputStage;

void lm_input_init(LMInputStage *s);
bool lm_input_allocate(LMInputStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void lm_input_deallocate(LMInputStage *s);
/// Points the stage's pull buffer at its storage for `frames`. NULL if frames exceeds capacity.
AudioBufferList *lm_input_prepare(LMInputStage *s, uint32_t frames);
void lm_input_process(LMInputStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames, const AudioTimeStamp *ts);

void lm_input_set_gain_db(LMInputStage *s, float db);
void lm_input_set_channel_mode(LMInputStage *s, int32_t mode);
float lm_input_peak(const LMInputStage *s);
float lm_input_rms(const LMInputStage *s);
uint64_t lm_input_clips(const LMInputStage *s);
uint64_t lm_input_discontinuities(const LMInputStage *s);
uint64_t lm_input_cycles(const LMInputStage *s);

// MARK: - Output stage: master volume → mute ramp → safety clamp → meter + CPU load

typedef struct {
    // Parameters (UI → audio)
    float volumeDb;
    int32_t muted;
    // Audio-thread state
    double sampleRate;
    float volume, volumeCoef;
    float muteGain, muteStep;
    double secondsPerTick;
    LMInBuffer in;
    // Stats (audio → UI)
    LMMeter meter;
    float cpuLoad;      // smoothed fraction of the buffer period spent rendering the chain
    float cpuPeak;      // decaying peak of the same
    uint64_t overBudget; // render cycles that took longer than the buffer period
} LMOutputStage;

void lm_output_init(LMOutputStage *s);
bool lm_output_allocate(LMOutputStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void lm_output_deallocate(LMOutputStage *s);
AudioBufferList *lm_output_prepare(LMOutputStage *s, uint32_t frames);
/// `startTicks` is lm_now() taken before pulling the upstream chain, so the CPU figure covers the whole chain.
void lm_output_process(LMOutputStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames, uint64_t startTicks);

void lm_output_set_volume_db(LMOutputStage *s, float db);
void lm_output_set_muted(LMOutputStage *s, bool muted);
float lm_output_peak(const LMOutputStage *s);
float lm_output_rms(const LMOutputStage *s);
uint64_t lm_output_clips(const LMOutputStage *s);
float lm_output_cpu_load(const LMOutputStage *s);
float lm_output_cpu_peak(const LMOutputStage *s);
uint64_t lm_output_over_budget(const LMOutputStage *s);

// Hardware I/O (exported through this umbrella header).
#include "LMIO.h"
