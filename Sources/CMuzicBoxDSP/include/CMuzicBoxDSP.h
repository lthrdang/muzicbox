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

#define MB_MAX_CHANNELS 64
/// Hardware capture (MBIO / mixer sources): every input of the aggregate — an interface with many
/// inputs, the other members' inputs and up to 8 stereo taps. Only buffer pointers scale with it.
#define MB_MAX_CAPTURE_CHANNELS 256

/// Recorder ring (MBRecorder.h). Declared here because the output stage and the mixer hold a pointer.
typedef struct MBRecorder MBRecorder;

// MARK: - Atomics

static inline float mb_load_f(const float *p) { float v; __atomic_load(p, &v, __ATOMIC_RELAXED); return v; }
static inline void mb_store_f(float *p, float v) { __atomic_store(p, &v, __ATOMIC_RELAXED); }
static inline int32_t mb_load_i32(const int32_t *p) { return __atomic_load_n(p, __ATOMIC_RELAXED); }
static inline void mb_store_i32(int32_t *p, int32_t v) { __atomic_store_n(p, v, __ATOMIC_RELAXED); }
static inline uint64_t mb_load_u64(const uint64_t *p) { return __atomic_load_n(p, __ATOMIC_RELAXED); }
static inline void mb_add_u64(uint64_t *p, uint64_t v) { __atomic_fetch_add(p, v, __ATOMIC_RELAXED); }

/// Host time in mach ticks (real-time safe).
uint64_t mb_now(void);
/// Seconds per mach tick.
double mb_ticks_to_seconds(void);

/// Normalized biquad coefficients (a0 = 1).
typedef struct {
    float b0, b1, b2, a1, a2;
} MBBiquadCoefs;

// MARK: - Buffers

/// Pre-allocated buffer the AU pulls its input into.
typedef struct {
    AudioBufferList *abl;      // `channels` non-interleaved float buffers
    float *storage;            // (max(in, out) channels) × capacity floats
    uint32_t channels;         // input channels
    uint32_t storageChannels;
    uint32_t capacity;         // frames
} MBInBuffer;

/// Allocates storage for max(in, out) channels × capacity frames. Not real-time.
bool mb_inbuffer_alloc(MBInBuffer *b, uint32_t inChannels, uint32_t outChannels, uint32_t capacity);
void mb_inbuffer_free(MBInBuffer *b);
/// Resets `abl` to point at our storage with `frames` valid frames. NULL if frames > capacity.
AudioBufferList *mb_inbuffer_prepare(MBInBuffer *b, uint32_t frames);

/// Binds a stage's output: the host may hand over buffers with NULL mData ("render in place"), which
/// are pointed at `b`'s storage, and every buffer's size is set to `frames`. False if a NULL buffer is
/// left that the storage cannot cover (more output channels than allocated); the stage must then not
/// process, so the buffers that do exist are zeroed instead of left stale. Real-time safe.
static inline bool mb_inbuffer_route_output(const MBInBuffer *b, AudioBufferList *out, uint32_t frames) {
    bool complete = true;
    for (uint32_t c = 0; c < out->mNumberBuffers; c++) {
        if (out->mBuffers[c].mData == NULL) {
            if (c < b->storageChannels) out->mBuffers[c].mData = b->storage + (size_t)c * b->capacity;
            else complete = false;
        }
        out->mBuffers[c].mDataByteSize = frames * sizeof(float);
    }
    if (complete) return true;
    for (uint32_t c = 0; c < out->mNumberBuffers; c++) {
        if (out->mBuffers[c].mData) __builtin_memset(out->mBuffers[c].mData, 0, frames * sizeof(float));
    }
    return false;
}

// MARK: - Meter (audio → UI)

typedef struct {
    float peak;        // linear, decaying peak hold
    float rms;         // linear, smoothed
    float meanSquare;  // internal
    uint64_t clips;    // samples at/over full scale
} MBMeter;

// MARK: - Input stage: channel select → input gain → meter

typedef enum { MBChannelLeft = 0, MBChannelRight = 1, MBChannelMix = 2 } MBChannelMode;

typedef struct {
    // Parameters (UI → audio)
    float gainDb;
    int32_t channelMode;
    // Audio-thread state
    double sampleRate;
    float gain, gainCoef;
    double expectedSampleTime;
    int32_t hasExpected;
    MBInBuffer in;
    // Stats (audio → UI)
    MBMeter meter;
    uint64_t discontinuities;  // gaps/overlaps in the input timeline = dropped or repeated audio
    uint64_t cycles;
} MBInputStage;

void mb_input_init(MBInputStage *s);
bool mb_input_allocate(MBInputStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void mb_input_deallocate(MBInputStage *s);
/// Points the stage's pull buffer at its storage for `frames`. NULL if frames exceeds capacity.
AudioBufferList *mb_input_prepare(MBInputStage *s, uint32_t frames);
void mb_input_process(MBInputStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames, const AudioTimeStamp *ts);

void mb_input_set_gain_db(MBInputStage *s, float db);
void mb_input_set_channel_mode(MBInputStage *s, int32_t mode);
float mb_input_peak(const MBInputStage *s);
float mb_input_rms(const MBInputStage *s);
uint64_t mb_input_clips(const MBInputStage *s);
uint64_t mb_input_discontinuities(const MBInputStage *s);
uint64_t mb_input_cycles(const MBInputStage *s);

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
    MBInBuffer in;
    // Stats (audio → UI)
    MBMeter meter;
    float cpuLoad;      // smoothed fraction of the buffer period spent rendering the chain
    float cpuPeak;      // decaying peak of the same
    uint64_t overBudget; // render cycles that took longer than the buffer period
    // Recorder MIX tap (NULL = none): records the stage's input, before volume and mute.
    MBRecorder *recorder;
} MBOutputStage;

void mb_output_init(MBOutputStage *s);
bool mb_output_allocate(MBOutputStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void mb_output_deallocate(MBOutputStage *s);
AudioBufferList *mb_output_prepare(MBOutputStage *s, uint32_t frames);
/// `startTicks` is mb_now() taken before pulling the upstream chain, so the CPU figure covers the whole chain.
void mb_output_process(MBOutputStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames, uint64_t startTicks);

void mb_output_set_volume_db(MBOutputStage *s, float db);
void mb_output_set_muted(MBOutputStage *s, bool muted);
/// Attaches the recorder whose MIX channels this stage feeds (NULL detaches): mb_output_process copies
/// its input (post-limiter; before master volume, mute, the restart fade-in and the safety clamp) into
/// the recorder's open cycle. The stage must then be processed only on the IO thread, between
/// mb_rec_begin and mb_rec_commit. The recorder must outlive the attachment. mb_output_init clears it.
void mb_output_set_recorder(MBOutputStage *s, MBRecorder *recorder);
float mb_output_peak(const MBOutputStage *s);
float mb_output_rms(const MBOutputStage *s);
uint64_t mb_output_clips(const MBOutputStage *s);
float mb_output_cpu_load(const MBOutputStage *s);
float mb_output_cpu_peak(const MBOutputStage *s);
uint64_t mb_output_over_budget(const MBOutputStage *s);

// MARK: - App channel: audio of other apps (Core Audio process tap) → trim → fader/mute → meter
//
// A generator: it has no engine input. Each cycle it reads the tap's channels straight from the
// hardware capture of the same IO cycle (`source`, owned by MBIO), so no extra buffering or latency.

typedef struct {
    // Parameters (UI → audio)
    float trimDb;
    float faderDb;          // ≤ −90 = −∞
    int32_t muted;
    // Audio-thread state
    const AudioBufferList *source;  // set before the engine starts; NULL = silence
    double sampleRate;
    float trim, fader, coef;
    MBInBuffer out;
    // Meter (audio → UI): post-trim, pre-fader
    MBMeter meter;
} MBAppStage;

void mb_app_init(MBAppStage *s);
bool mb_app_allocate(MBAppStage *s, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void mb_app_deallocate(MBAppStage *s);
void mb_app_set_source(MBAppStage *s, const AudioBufferList *source);
void mb_app_process(MBAppStage *s, AudioBufferList *out, uint32_t frames);
void mb_app_set(MBAppStage *s, float trimDb, float faderDb, bool muted);
float mb_app_peak(const MBAppStage *s);
float mb_app_rms(const MBAppStage *s);
uint64_t mb_app_clips(const MBAppStage *s);

// MARK: - Sub out: main mix → mono → subsonic HPF → crossover LPF → 2-band EQ → polarity → delay → level
//
// Runs inside the IO callback after the engine (so MASTER, MUTE and PANIC also control the sub).
// Optionally high-passes the main L/R at the same crossover (Linkwitz-Riley 24 dB/oct: the two
// halves sum flat and in phase). The struct is permanent (no allocation), parameters are atomics.

#define MB_SUB_DELAY_MAX 4096   // samples (> 20 ms at 96 kHz)

typedef struct { float freq, gainDb, q; } MBSubEQBand;

typedef struct {
    // Parameters (UI → audio)
    int32_t enabled;
    float crossoverHz;      // sub LPF and (optionally) main HPF
    int32_t mainHighPass;
    int32_t subsonicOn;
    float subsonicHz;
    int32_t invert;         // polarity
    float delayMs;          // 0…20
    MBSubEQBand eq[2];
    float levelDb;          // ≤ −90 = −∞
    int32_t muted;
    int32_t mainMuted;      // MAIN OUT mute (main L/R only; the sub keeps playing)
    int32_t auxMode;        // 0 = crossover from main (default), 1 = aux input (mb_sub_process_aux)
    // Audio-thread state
    double sampleRate;
    float cXover, cSubsonic, cEq[2][3], cRate;   // parameter cache for coefficient updates
    MBBiquadCoefs lp[2], hp[2], ss[2], peq[2];
    float zLp[2][2], zSs[2][2], zEq[2][2];       // [section][z1,z2]
    float zHp[2][2][2];                          // [channel][section][z1,z2]
    float ring[MB_SUB_DELAY_MAX];
    uint32_t ringPos;
    float gain, mainMix;    // smoothed sub gain; 0 = main dry … 1 = main high-passed
    float mainGain;         // smoothed MAIN OUT gain (mute ramp)
    float auxMix;           // smoothed source: 0 = crossover from main … 1 = aux input
    // Meter (audio → UI)
    MBMeter meter;
} MBSubStage;

void mb_sub_init(MBSubStage *s);
/// Resets filter/delay state for a new run at `sampleRate`. Not real-time.
void mb_sub_reset(MBSubStage *s, double sampleRate);
/// `main` = 2 channels (modified in place: main high-pass when there is a sub output, MAIN OUT mute);
/// `subOut` = up to 2 channels (NULL entries skipped), each gets the same mono sub signal.
void mb_sub_process(MBSubStage *s, float *mainL, float *mainR, float *subA, float *subB, uint32_t frames);
void mb_sub_set(MBSubStage *s, bool enabled, float crossoverHz, bool mainHighPass, bool subsonicOn, float subsonicHz,
                bool invert, float delayMs, float levelDb, bool muted);
void mb_sub_set_eq(MBSubStage *s, int32_t band, float freq, float gainDb, float q);
void mb_sub_set_main_muted(MBSubStage *s, bool muted);
float mb_sub_peak(const MBSubStage *s);
float mb_sub_rms(const MBSubStage *s);
uint64_t mb_sub_clips(const MBSubStage *s);
/// RBJ low-pass biquad. Exposed for tests.
MBBiquadCoefs mb_biquad_lowpass(double sampleRate, double freq, double q);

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
    MBInBuffer in;
    // Meter (audio → UI): post-gain
    MBMeter meter;
} MBGainStage;

void mb_gain_init(MBGainStage *s);
bool mb_gain_allocate(MBGainStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void mb_gain_deallocate(MBGainStage *s);
AudioBufferList *mb_gain_prepare(MBGainStage *s, uint32_t frames);
void mb_gain_process(MBGainStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);
void mb_gain_set(MBGainStage *s, float levelDb, bool muted);
float mb_gain_peak(const MBGainStage *s);
float mb_gain_rms(const MBGainStage *s);
uint64_t mb_gain_clips(const MBGainStage *s);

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
    MBBiquadCoefs hpf[2];
    float z1[2][MB_MAX_CHANNELS], z2[2][MB_MAX_CHANNELS];
    float env;              // detector envelope (linear)
    float gateGain;         // current gain (linear)
    uint32_t holdLeft;      // frames to keep the gate open after the signal falls
    int32_t gateOpenState;
    float preEnvDb;         // smoothed gain reduction (≤ 0)
    float preMix;           // 0 = processed, 1 = bypassed (crossfade)
    float preGainDb;        // smoothed make-up + trim
    MBInBuffer in;
    // Readouts (audio → UI)
    int32_t gateOpen;
    float gateGainOut;
    float preReductionDb;   // most negative GR in the last block
} MBCleanStage;

void mb_clean_init(MBCleanStage *s);
bool mb_clean_allocate(MBCleanStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void mb_clean_deallocate(MBCleanStage *s);
AudioBufferList *mb_clean_prepare(MBCleanStage *s, uint32_t frames);
void mb_clean_process(MBCleanStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);

void mb_clean_set_hpf(MBCleanStage *s, bool enabled, float freq);
void mb_clean_set_gate(MBCleanStage *s, bool enabled, float thresholdDb, float rangeDb, float releaseMs);
void mb_clean_set_precomp(MBCleanStage *s, bool enabled, float amount, bool fast, float outputDb);
float mb_clean_precomp_reduction_db(const MBCleanStage *s);
/// Static curve of the preamp compressor for `amount`: threshold, ratio, knee, auto make-up (dB).
/// Shared by the kernel and the UI so both always agree.
void mb_precomp_curve(float amount, float *thresholdDb, float *ratio, float *kneeDb, float *makeupDb);
bool mb_clean_gate_open(const MBCleanStage *s);
float mb_clean_gate_gain(const MBCleanStage *s);

/// RBJ high-pass biquad (normalized). Exposed for tests.
MBBiquadCoefs mb_biquad_highpass(double sampleRate, double freq, double q);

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
    MBInBuffer in;
    // Readout (audio → UI)
    float reductionDb;    // most negative GR in the last block
} MBCompStage;

void mb_comp_init(MBCompStage *s);
bool mb_comp_allocate(MBCompStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void mb_comp_deallocate(MBCompStage *s);
AudioBufferList *mb_comp_prepare(MBCompStage *s, uint32_t frames);
void mb_comp_process(MBCompStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);
void mb_comp_set(MBCompStage *s, bool enabled, float thresholdDb, float ratio, float kneeDb,
                 float attackMs, float releaseMs, float makeupDb);
float mb_comp_reduction_db(const MBCompStage *s);
/// Channel fader in dB (≤ −90 = −∞) and channel mute; ramped on the audio thread (~10 ms).
void mb_comp_set_fader(MBCompStage *s, float faderDb, bool muted);
/// Static gain computer (dB of gain reduction for an input level). Exposed for tests.
float mb_comp_gain_db(float levelDb, float thresholdDb, float ratio, float kneeDb);

// MARK: - Feedback suppressor stage: 12 notch filters + analysis tap
//
// Audio thread: applies up to 12 peaking-cut biquads (gain ramps smoothly toward each slot's target)
// and copies its INPUT (post high-pass) into a lock-free single-producer ring for the detector.
// Detector thread (non-real-time): reads the ring, runs the FFT, and writes slot targets.

#define MB_FS_SLOTS 12
#define MB_FS_RING 32768   // power of two, ~0.68 s at 48 kHz

typedef struct {
    float freq;
    float targetDb;        // ≤ 0; 0 = inactive once the ramp reaches it
    float q;
    int32_t assignment;    // bumped (release) whenever the slot gets a new frequency
} MBNotchSlot;

typedef struct {
    // Control (detector/UI → audio)
    int32_t enabled;
    MBNotchSlot slots[MB_FS_SLOTS];
    // Audio-thread state
    double sampleRate;
    int32_t seenAssignment[MB_FS_SLOTS];
    float freq[MB_FS_SLOTS], q[MB_FS_SLOTS], currentDb[MB_FS_SLOTS], coefDb[MB_FS_SLOTS];
    MBBiquadCoefs coefs[MB_FS_SLOTS];
    float z1[MB_FS_SLOTS][2], z2[MB_FS_SLOTS][2];
    MBInBuffer in;
    // Readout (audio → UI)
    float currentDbOut[MB_FS_SLOTS];
    // Analysis ring (audio writes, detector reads)
    uint64_t writePos;     // total frames written (release/acquire)
    float ring[MB_FS_RING];
} MBFSStage;

void mb_fs_init(MBFSStage *s);
bool mb_fs_allocate(MBFSStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void mb_fs_deallocate(MBFSStage *s);
AudioBufferList *mb_fs_prepare(MBFSStage *s, uint32_t frames);
void mb_fs_process(MBFSStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);

// Control side (any non-RT thread).
void mb_fs_set_enabled(MBFSStage *s, bool enabled);
/// Gives `slot` a new notch (filter state restarts from 0 dB and ramps to targetDb).
void mb_fs_assign(MBFSStage *s, int32_t slot, float freq, float targetDb, float q);
/// Changes only the depth of an existing notch (smooth ramp, filter state kept).
void mb_fs_set_target(MBFSStage *s, int32_t slot, float targetDb);
float mb_fs_current_db(const MBFSStage *s, int32_t slot);

// Analysis ring (detector thread).
uint64_t mb_fs_write_pos(const MBFSStage *s);
/// Copies `count` frames starting at absolute position `from` (caller keeps from ≥ writePos − MB_FS_RING).
void mb_fs_read(const MBFSStage *s, uint64_t from, float *dst, uint32_t count);

/// RBJ peaking EQ biquad. Exposed for tests.
MBBiquadCoefs mb_biquad_peaking(double sampleRate, double freq, double q, double gainDb);

// MARK: - Autotune: YIN pitch detection → snap to scale → pitch-synchronous delay-line shifter
//
// Mono (channel 0 in, same signal to every output). Detection runs on a 2× decimated copy every
// 128 decimated samples (~5 ms at 48 kHz). The shifter reads a delay line with a slowly moving tap
// and jumps by whole pitch periods (crossfaded), so it adds only ~3–6 ms of latency.

#define MB_TUNE_DEC_SIZE 2048   // decimated history (power of two)
#define MB_TUNE_LINE 4096       // shifter delay line (power of two)
#define MB_TUNE_WIN 512         // YIN window (decimated samples)
#define MB_TUNE_TAU_MAX 360     // longest period searched (decimated) → ~67 Hz at 48 kHz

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
    MBInBuffer in;
    float dec[MB_TUNE_DEC_SIZE];
    uint32_t decPos;
    uint32_t sinceHop;
    int32_t decPhase;
    float s1, s2;
    float yinScratch[MB_TUNE_WIN + MB_TUNE_TAU_MAX + 4];
    float yinD[MB_TUNE_TAU_MAX + 2];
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
    float line[MB_TUNE_LINE];
    uint32_t w;
    float d, dOther, L, xfade, xLen, dMin;
    float wet;              // 0…1 enable crossfade
    float mixSmoothed;      // one-pole smoothed `mix` (~10 ms)
    float dryDelay;         // dry tap delay, slew-limited toward the wet tap's actual (crossfaded) delay
} MBTuneStage;

void mb_tune_init(MBTuneStage *s);
bool mb_tune_allocate(MBTuneStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate);
void mb_tune_deallocate(MBTuneStage *s);
AudioBufferList *mb_tune_prepare(MBTuneStage *s, uint32_t frames);
void mb_tune_process(MBTuneStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);

void mb_tune_set(MBTuneStage *s, bool enabled, int32_t key, int32_t scaleMask, float retuneMs, float amount, float mix,
                 bool hard);
float mb_tune_detected_hz(const MBTuneStage *s);
float mb_tune_target_midi(const MBTuneStage *s);
float mb_tune_correction_cents(const MBTuneStage *s);
float mb_tune_latency(const MBTuneStage *s);

/// YIN on `count` ≥ MB_TUNE_WIN + tauMax samples at `rate`. Returns frequency (Hz) or 0 if unvoiced.
/// Exposed for tests.
float mb_yin(const float *x, double rate, float minHz, float maxHz, float *scratchD);
/// YIN with explicit voicing rules: dip `threshold`, accept a global minimum up to `maxAperiodicity`,
/// mean-square level gate `minEnergy`.
float mb_yin_ex(const float *x, double rate, float minHz, float maxHz, float threshold, float maxAperiodicity,
                float minEnergy, float *scratchD);
/// Nearest allowed MIDI note for `midi` (with hysteresis around `current`, −1 = none).
float mb_tune_snap(float midi, int32_t key, int32_t scaleMask, float current);

// Recorder ring (real-time side of audio recording).
#include "MBRecorder.h"

// FDN reverb kernel.
#include "MBReverb.h"

// 8-input mixer core (strips, buses, monitor stage).
#include "MBMixer.h"

// Hardware I/O (exported through this umbrella header). Last: MBIO refers to the mixer and monitor types.
#include "MBIO.h"
