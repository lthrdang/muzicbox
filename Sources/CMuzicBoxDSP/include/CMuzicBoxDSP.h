// Real-time DSP kernels for MuzicBox.
//
// Everything in the *_process functions runs on the Core Audio render thread:
// no allocation, no locks, no Objective-C/Swift runtime. Parameters (UI → audio) and
// meters (audio → UI) are plain fields accessed with relaxed atomics through the
// accessor functions below; Swift never touches the struct fields directly.
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <CoreAudio/CoreAudioTypes.h>

#define LM_MAX_CHANNELS 64
/// Hardware capture (LMIO / mixer sources): every input of the aggregate — an interface with many
/// inputs, the other members' inputs and up to 8 stereo taps. Only buffer pointers scale with it.
#define LM_MAX_CAPTURE_CHANNELS 256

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

/// Normalized biquad coefficients (a0 = 1).
typedef struct {
    float b0, b1, b2, a1, a2;
} LMBiquadCoefs;

// MARK: - Buffers

/// Pre-allocated buffer the AU pulls its input into.
typedef struct {
    AudioBufferList *abl;      // `channels` non-interleaved float buffers
    float *storage;            // (max(in, out) channels) × capacity floats
    uint32_t channels;         // input channels
    uint32_t storageChannels;
    uint32_t capacity;         // frames
} LMInBuffer;

/// Allocates storage for max(in, out) channels × capacity frames. Not real-time.
bool lm_inbuffer_alloc(LMInBuffer *b, uint32_t inChannels, uint32_t outChannels, uint32_t capacity);
void lm_inbuffer_free(LMInBuffer *b);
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
    float startGain, startStep;  // fade-in after every (re)start, so a restart never jumps in at full level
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

// MARK: - App channel: audio of other apps (Core Audio process tap) → trim → fader/mute → meter
//
// A generator: it has no engine input. Each cycle it reads the tap's channels straight from the
// hardware capture of the same IO cycle (`source`, owned by LMIO), so no extra buffering or latency.

typedef struct {
    // Parameters (UI → audio)
    float trimDb;
    float faderDb;          // ≤ −90 = −∞
    int32_t muted;
    // Audio-thread state
    const AudioBufferList *source;  // set before the engine starts; NULL = silence
    double sampleRate;
    float trim, fader, coef;
    LMInBuffer out;
    // Meter (audio → UI): post-trim, pre-fader
    LMMeter meter;
} LMAppStage;

void lm_app_init(LMAppStage *s);
bool lm_app_allocate(LMAppStage *s, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void lm_app_deallocate(LMAppStage *s);
void lm_app_set_source(LMAppStage *s, const AudioBufferList *source);
void lm_app_process(LMAppStage *s, AudioBufferList *out, uint32_t frames);
void lm_app_set(LMAppStage *s, float trimDb, float faderDb, bool muted);
float lm_app_peak(const LMAppStage *s);
float lm_app_rms(const LMAppStage *s);
uint64_t lm_app_clips(const LMAppStage *s);

// MARK: - Sub out: main mix → mono → subsonic HPF → crossover LPF → 2-band EQ → polarity → delay → level
//
// Runs inside the IO callback after the engine (so MASTER, MUTE and PANIC also control the sub).
// Optionally high-passes the main L/R at the same crossover (Linkwitz-Riley 24 dB/oct: the two
// halves sum flat and in phase). The struct is permanent (no allocation), parameters are atomics.

#define LM_SUB_DELAY_MAX 4096   // samples (> 20 ms at 96 kHz)

typedef struct { float freq, gainDb, q; } LMSubEQBand;

typedef struct {
    // Parameters (UI → audio)
    int32_t enabled;
    float crossoverHz;      // sub LPF and (optionally) main HPF
    int32_t mainHighPass;
    int32_t subsonicOn;
    float subsonicHz;
    int32_t invert;         // polarity
    float delayMs;          // 0…20
    LMSubEQBand eq[2];
    float levelDb;          // ≤ −90 = −∞
    int32_t muted;
    int32_t mainMuted;      // MAIN OUT mute (main L/R only; the sub keeps playing)
    int32_t auxMode;        // 0 = crossover from main (default), 1 = aux input (lm_sub_process_aux)
    // Audio-thread state
    double sampleRate;
    float cXover, cSubsonic, cEq[2][3], cRate;   // parameter cache for coefficient updates
    LMBiquadCoefs lp[2], hp[2], ss[2], peq[2];
    float zLp[2][2], zSs[2][2], zEq[2][2];       // [section][z1,z2]
    float zHp[2][2][2];                          // [channel][section][z1,z2]
    float ring[LM_SUB_DELAY_MAX];
    uint32_t ringPos;
    float gain, mainMix;    // smoothed sub gain; 0 = main dry … 1 = main high-passed
    float mainGain;         // smoothed MAIN OUT gain (mute ramp)
    float auxMix;           // smoothed source: 0 = crossover from main … 1 = aux input
    // Meter (audio → UI)
    LMMeter meter;
} LMSubStage;

void lm_sub_init(LMSubStage *s);
/// Resets filter/delay state for a new run at `sampleRate`. Not real-time.
void lm_sub_reset(LMSubStage *s, double sampleRate);
/// `main` = 2 channels (modified in place: main high-pass when there is a sub output, MAIN OUT mute);
/// `subOut` = up to 2 channels (NULL entries skipped), each gets the same mono sub signal.
void lm_sub_process(LMSubStage *s, float *mainL, float *mainR, float *subA, float *subB, uint32_t frames);
void lm_sub_set(LMSubStage *s, bool enabled, float crossoverHz, bool mainHighPass, bool subsonicOn, float subsonicHz,
                bool invert, float delayMs, float levelDb, bool muted);
void lm_sub_set_eq(LMSubStage *s, int32_t band, float freq, float gainDb, float q);
void lm_sub_set_main_muted(LMSubStage *s, bool muted);
float lm_sub_peak(const LMSubStage *s);
float lm_sub_rms(const LMSubStage *s);
uint64_t lm_sub_clips(const LMSubStage *s);
/// RBJ low-pass biquad. Exposed for tests.
LMBiquadCoefs lm_biquad_lowpass(double sampleRate, double freq, double q);

// MARK: - Gain stage: level (dB, smoothed) → mute → meter. The FX bus return of the mixer.
//
// An effect (in → out, any channel count) with no clamp: FX returns may legitimately exceed 0 dBFS
// before the main limiter. Gain is one-pole smoothed (10 ms) so level moves and mutes never click.

typedef struct {
    // Parameters (UI → audio)
    float levelDb;          // ≤ −90 = −∞
    int32_t muted;
    // Audio-thread state
    double sampleRate;
    float gain, coef;
    LMInBuffer in;
    // Meter (audio → UI): post-gain
    LMMeter meter;
} LMGainStage;

void lm_gain_init(LMGainStage *s);
bool lm_gain_allocate(LMGainStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void lm_gain_deallocate(LMGainStage *s);
AudioBufferList *lm_gain_prepare(LMGainStage *s, uint32_t frames);
void lm_gain_process(LMGainStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);
void lm_gain_set(LMGainStage *s, float levelDb, bool muted);
float lm_gain_peak(const LMGainStage *s);
float lm_gain_rms(const LMGainStage *s);
uint64_t lm_gain_clips(const LMGainStage *s);

// MARK: - Clean stage: high-pass (24 dB/oct Butterworth) → noise gate → preamp compressor
//
// The preamp compressor is a one-knob leveller like the ones built into mic preamps: `amount` (0…1)
// sets threshold, ratio and automatic make-up together. Opto mode releases slower the harder it
// works (program dependent, smooth); Fast mode catches plosives and shouts quickly.

typedef struct {
    // Parameters (UI → audio)
    int32_t hpfEnabled;
    float hpfFreq;          // Hz, 20…500
    int32_t gateEnabled;
    float gateThresholdDb;  // dBFS where the gate opens
    float gateRangeDb;      // attenuation when closed (negative, e.g. −30)
    float gateReleaseMs;    // closing fade time
    int32_t preEnabled;     // preamp compressor
    float preAmount;        // 0…1
    int32_t preFast;        // 0 = opto, 1 = fast
    float preOutputDb;      // output trim after auto make-up
    // Audio-thread state
    double sampleRate;
    uint32_t channels;
    float cachedFreq;
    int32_t hpfWasEnabled;
    LMBiquadCoefs hpf[2];
    float z1[2][LM_MAX_CHANNELS], z2[2][LM_MAX_CHANNELS];
    float env;              // detector envelope (linear)
    float gateGain;         // current gain (linear)
    uint32_t holdLeft;      // frames to keep the gate open after the signal falls
    int32_t gateOpenState;
    float preEnvDb;         // smoothed gain reduction (≤ 0)
    float preMix;           // 0 = processed, 1 = bypassed (crossfade)
    float preGainDb;        // smoothed make-up + trim
    LMInBuffer in;
    // Readouts (audio → UI)
    int32_t gateOpen;
    float gateGainOut;
    float preReductionDb;   // most negative GR in the last block
} LMCleanStage;

void lm_clean_init(LMCleanStage *s);
bool lm_clean_allocate(LMCleanStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void lm_clean_deallocate(LMCleanStage *s);
AudioBufferList *lm_clean_prepare(LMCleanStage *s, uint32_t frames);
void lm_clean_process(LMCleanStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);

void lm_clean_set_hpf(LMCleanStage *s, bool enabled, float freq);
void lm_clean_set_gate(LMCleanStage *s, bool enabled, float thresholdDb, float rangeDb, float releaseMs);
void lm_clean_set_precomp(LMCleanStage *s, bool enabled, float amount, bool fast, float outputDb);
float lm_clean_precomp_reduction_db(const LMCleanStage *s);
/// Static curve of the preamp compressor for `amount`: threshold, ratio, knee, auto make-up (dB).
/// Shared by the kernel and the UI so both always agree.
void lm_precomp_curve(float amount, float *thresholdDb, float *ratio, float *kneeDb, float *makeupDb);
bool lm_clean_gate_open(const LMCleanStage *s);
float lm_clean_gate_gain(const LMCleanStage *s);

/// RBJ high-pass biquad (normalized). Exposed for tests.
LMBiquadCoefs lm_biquad_highpass(double sampleRate, double freq, double q);

// MARK: - Compressor: zero-latency feed-forward, stereo-linked, soft knee

typedef struct {
    // Parameters (UI → audio)
    int32_t enabled;
    float thresholdDb;
    float ratio;          // 1…20
    float kneeDb;         // soft-knee width
    float attackMs;
    float releaseMs;
    float makeupDb;
    /// Channel fader (linear gain, 0 = channel muted). Applied after the compressor whether or not it
    /// is enabled, so this stage doubles as the channel fader of the mixer.
    float faderGain;
    // Audio-thread state
    double sampleRate;
    float faderCur;       // smoothed fader gain
    float envDb;          // smoothed gain reduction (dB, ≤ 0)
    float bypassMix;      // 0 = processed, 1 = dry (click-free enable/disable)
    LMInBuffer in;
    // Readout (audio → UI)
    float reductionDb;    // most negative GR in the last block
} LMCompStage;

void lm_comp_init(LMCompStage *s);
bool lm_comp_allocate(LMCompStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void lm_comp_deallocate(LMCompStage *s);
AudioBufferList *lm_comp_prepare(LMCompStage *s, uint32_t frames);
void lm_comp_process(LMCompStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);
void lm_comp_set(LMCompStage *s, bool enabled, float thresholdDb, float ratio, float kneeDb,
                 float attackMs, float releaseMs, float makeupDb);
float lm_comp_reduction_db(const LMCompStage *s);
/// Channel fader in dB (≤ −90 = −∞) and channel mute; ramped on the audio thread (~10 ms).
void lm_comp_set_fader(LMCompStage *s, float faderDb, bool muted);
/// Static gain computer (dB of gain reduction for an input level). Exposed for tests.
float lm_comp_gain_db(float levelDb, float thresholdDb, float ratio, float kneeDb);

// MARK: - Feedback suppressor stage: 12 notch filters + analysis tap
//
// Audio thread: applies up to 12 peaking-cut biquads (gain ramps smoothly toward each slot's target)
// and copies its INPUT (post high-pass) into a lock-free single-producer ring for the detector.
// Detector thread (non-real-time): reads the ring, runs the FFT, and writes slot targets.

#define LM_FS_SLOTS 12
#define LM_FS_RING 32768   // power of two, ~0.68 s at 48 kHz

typedef struct {
    float freq;
    float targetDb;        // ≤ 0; 0 = inactive once the ramp reaches it
    float q;
    int32_t assignment;    // bumped (release) whenever the slot gets a new frequency
} LMNotchSlot;

typedef struct {
    // Control (detector/UI → audio)
    int32_t enabled;
    LMNotchSlot slots[LM_FS_SLOTS];
    // Audio-thread state
    double sampleRate;
    int32_t seenAssignment[LM_FS_SLOTS];
    float freq[LM_FS_SLOTS], q[LM_FS_SLOTS], currentDb[LM_FS_SLOTS], coefDb[LM_FS_SLOTS];
    LMBiquadCoefs coefs[LM_FS_SLOTS];
    float z1[LM_FS_SLOTS][2], z2[LM_FS_SLOTS][2];
    LMInBuffer in;
    // Readout (audio → UI)
    float currentDbOut[LM_FS_SLOTS];
    // Analysis ring (audio writes, detector reads)
    uint64_t writePos;     // total frames written (release/acquire)
    float ring[LM_FS_RING];
} LMFSStage;

void lm_fs_init(LMFSStage *s);
bool lm_fs_allocate(LMFSStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void lm_fs_deallocate(LMFSStage *s);
AudioBufferList *lm_fs_prepare(LMFSStage *s, uint32_t frames);
void lm_fs_process(LMFSStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);

// Control side (any non-RT thread).
void lm_fs_set_enabled(LMFSStage *s, bool enabled);
/// Gives `slot` a new notch (filter state restarts from 0 dB and ramps to targetDb).
void lm_fs_assign(LMFSStage *s, int32_t slot, float freq, float targetDb, float q);
/// Changes only the depth of an existing notch (smooth ramp, filter state kept).
void lm_fs_set_target(LMFSStage *s, int32_t slot, float targetDb);
float lm_fs_current_db(const LMFSStage *s, int32_t slot);

// Analysis ring (detector thread).
uint64_t lm_fs_write_pos(const LMFSStage *s);
/// Copies `count` frames starting at absolute position `from` (caller keeps from ≥ writePos − LM_FS_RING).
void lm_fs_read(const LMFSStage *s, uint64_t from, float *dst, uint32_t count);

/// RBJ peaking EQ biquad. Exposed for tests.
LMBiquadCoefs lm_biquad_peaking(double sampleRate, double freq, double q, double gainDb);

// MARK: - Autotune: YIN pitch detection → snap to scale → pitch-synchronous delay-line shifter
//
// Mono (channel 0 in, same signal to every output). Detection runs on a 2× decimated copy every
// 128 decimated samples (~5 ms at 48 kHz). The shifter reads a delay line with a slowly moving tap
// and jumps by whole pitch periods (crossfaded), so it adds only ~3–6 ms of latency.

#define LM_TUNE_DEC_SIZE 2048   // decimated history (power of two)
#define LM_TUNE_LINE 4096       // shifter delay line (power of two)
#define LM_TUNE_WIN 512         // YIN window (decimated samples)
#define LM_TUNE_TAU_MAX 360     // longest period searched (decimated) → ~67 Hz at 48 kHz

typedef struct {
    // Parameters (UI → audio)
    int32_t enabled;
    int32_t key;            // 0 = C … 11 = B
    int32_t scaleMask;      // bit i = semitone i above the key is allowed
    float retuneMs;         // 0 = instant ("robot"), larger = more natural
    float amount;           // 0…1 of the correction applied
    float mix;              // 0…1 dry/wet: 1 = fully tuned (default), 0 = time-aligned dry only
    int32_t hard;           // Hard tune (rap): looser voicing, hold across consonants, instant retune
    // Readouts (audio → UI)
    float detectedHz;       // 0 when unvoiced
    float targetMidi;       // −1 when none
    float correctionCents;  // currently applied
    float latencySeconds;   // average shifter delay
    // Audio-thread state
    double sampleRate;
    LMInBuffer in;
    float dec[LM_TUNE_DEC_SIZE];
    uint32_t decPos;
    uint32_t sinceHop;
    int32_t decPhase;
    float s1, s2;
    float yinScratch[LM_TUNE_WIN + LM_TUNE_TAU_MAX + 4];
    float yinD[LM_TUNE_TAU_MAX + 2];
    float period;           // detected period in full-rate samples (0 = unvoiced)
    float target;           // target MIDI note (−1 none)
    float corrTarget;       // semitones
    float corr;             // smoothed semitones
    uint32_t holdHops;      // hard mode: hops left to keep the last correction through unvoiced gaps
    float lastHz;           // last voiced pitch (octave-jump guard)
    int32_t midiCount;      // hard mode: 0 = tracker empty (reset when unvoiced), 1 = first estimate, 2 = tracking
    float midiSmooth;       // hard mode: de-jittered pitch (MIDI) the correction is computed from
    float midiSlope;        // hard mode: its trend (semitones per hop), alpha-beta tracker
    uint32_t sinceVoiced;   // hops since lastHz
    float line[LM_TUNE_LINE];
    uint32_t w;
    float d, dOther, L, xfade, xLen, dMin;
    float wet;              // 0…1 enable crossfade
    float mixSmoothed;      // one-pole smoothed `mix` (~10 ms)
    float dryDelay;         // dry tap delay, slew-limited toward the wet tap's actual (crossfaded) delay
} LMTuneStage;

void lm_tune_init(LMTuneStage *s);
bool lm_tune_allocate(LMTuneStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void lm_tune_deallocate(LMTuneStage *s);
AudioBufferList *lm_tune_prepare(LMTuneStage *s, uint32_t frames);
void lm_tune_process(LMTuneStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);

void lm_tune_set(LMTuneStage *s, bool enabled, int32_t key, int32_t scaleMask, float retuneMs, float amount, float mix,
                 bool hard);
float lm_tune_detected_hz(const LMTuneStage *s);
float lm_tune_target_midi(const LMTuneStage *s);
float lm_tune_correction_cents(const LMTuneStage *s);
float lm_tune_latency(const LMTuneStage *s);

/// YIN on `count` ≥ LM_TUNE_WIN + tauMax samples at `rate`. Returns frequency (Hz) or 0 if unvoiced.
/// Exposed for tests.
float lm_yin(const float *x, double rate, float minHz, float maxHz, float *scratchD);
/// YIN with explicit voicing rules: dip `threshold`, accept a global minimum up to `maxAperiodicity`,
/// mean-square level gate `minEnergy`.
float lm_yin_ex(const float *x, double rate, float minHz, float maxHz, float threshold, float maxAperiodicity,
                float minEnergy, float *scratchD);
/// Nearest allowed MIDI note for `midi` (with hysteresis around `current`, −1 = none).
float lm_tune_snap(float midi, int32_t key, int32_t scaleMask, float current);

// 8-input mixer core (strips, buses, monitor stage).
#include "LMMixer.h"

// Hardware I/O (exported through this umbrella header). Last: LMIO refers to the mixer and monitor types.
#include "LMIO.h"
