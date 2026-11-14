// 8-input mixer core: channel strips, bus sums, monitor stage. Real-time C.
//
// Signal flow of one strip (all in lm_mixer_process, inside the IO callback):
//
//   capture[offset … offset+channels−1]
//     → trim (dB, smoothed) → polarity → input meter (post-trim)
//     → LMCleanStage (HPF 24 dB/oct, gate, preamp comp)
//     → [LMFSStage when assigned] → [LMTuneStage when assigned]
//     → LMPEQ (4 RBJ bands) → LMCompStage (its internal fader stays at 0 dB)
//     → balance / pan                                    ← "pre" tap (pre-fader, post-comp, post-balance)
//     → fader × mute (smoothed)                          ← "post" tap
//     → output meter → sends: MAIN (assign), MON, SUB, FX
//
// Choices:
// - Mono strip → stereo with constant-power pan (sin/cos, −3 dB at centre). Stereo strip → balance
//   (0 dB both sides at centre; turning right fades the left side linearly to −∞ at full right).
// - SUB send is mono and taken BEFORE pan/balance: mono strip = the strip signal itself, stereo strip
//   = (L+R)/2. So pan/balance never changes what the sub gets, and a centred mono source with SUB at
//   0 dB reaches the sub at 0 dB (not −3 dB).
// - MON / FX / PFL are stereo and taken after pan/balance (same image as MAIN).
// - Solo = PFL: when any active strip is soloed, MON carries the sum of the soloed strips' "pre"
//   signal (pre-fader, post-comp, post-balance) and the MON sends are ignored. The switch between the
//   two MON sources is a ~10 ms crossfade. PFL ignores mute (you can listen to a muted channel).
// - Mute = part of the fader gain: a muted strip sends nothing to MAIN, SUB, FX or post-fader MON;
//   pre-fader MON sends (and PFL) keep playing, as on a console.
// - Every gain (trim, fader, mute, pan/balance, main assign, each send level and its pre/post choice,
//   solo, solo-mode) is one-pole smoothed per sample (τ = 10 ms). dB ≤ −90 = −∞.
// - Autotune is a mono kernel: on a stereo strip it tunes the LEFT channel and outputs it on both.
// - Capture buffers must be non-interleaved (one mono buffer per channel, as from the AUHAL);
//   channels outside the capture list or with NULL data read as silence.
#pragma once

#include "CMuzicBoxDSP.h"

// MARK: - Shared helpers

/// Updates a meter from one block (peak hold + RMS, ~300 ms decay). Real-time safe.
void lm_meter_commit(LMMeter *m, float blockPeak, float blockMeanSquare, uint32_t clips, uint32_t frames,
                     double sampleRate);

// MARK: - Parametric EQ: 4 RBJ biquads, coefficients identical to Response.swift

#define LM_PEQ_BANDS 4

typedef enum {
    LMPEQLowShelf = 0,   // RBJ shelf, S = 1
    LMPEQPeak = 1,       // RBJ peaking, band Q
    LMPEQHighShelf = 2,  // RBJ shelf, S = 1
    LMPEQHighPass = 3,   // 12 dB/oct Butterworth (Q = 1/√2; the band's Q is ignored, as in Response.bandDb)
    LMPEQLowPass = 4,    // 12 dB/oct Butterworth (Q = 1/√2)
} LMPEQType;

typedef struct {
    int32_t enabled;
    int32_t type;        // LMPEQType
    float freq, gainDb, q;
} LMPEQBand;

typedef struct {
    // Parameters (UI → audio)
    int32_t enabled;
    LMPEQBand band[LM_PEQ_BANDS];
    // Audio-thread state
    double sampleRate;
    float cache[LM_PEQ_BANDS][4];    // type, freq, gain, q of the current coefficients
    int32_t active[LM_PEQ_BANDS];    // band runs (enabled and not flat)
    LMBiquadCoefs k[LM_PEQ_BANDS];
    float z[LM_PEQ_BANDS][2][2];     // [band][channel][z1,z2]
} LMPEQ;

void lm_peq_init(LMPEQ *e);
/// Clears filter state for a run at `sampleRate`. Not real-time.
void lm_peq_reset(LMPEQ *e, double sampleRate);
/// In place on up to 2 channels (`ch1` may be NULL). Coefficients are recomputed only when a band's
/// parameters changed (per block; filter state is kept). Disabled or flat bands are skipped.
void lm_peq_process(LMPEQ *e, float *ch0, float *ch1, uint32_t frames);
void lm_peq_set_enabled(LMPEQ *e, bool enabled);
void lm_peq_set_band(LMPEQ *e, int32_t band, bool enabled, int32_t type, float freq, float gainDb, float q);
/// Normalized coefficients of one band (the exact Response.swift formulas, computed in double).
LMBiquadCoefs lm_peq_coefs(int32_t type, double sampleRate, double freq, double gainDb, double q);

// MARK: - Channel strip

typedef struct {
    // Source (non-RT, before start): channels 0 = inactive, 1 = mono, 2 = stereo pair.
    uint32_t captureOffset;
    uint32_t channels;
    // Parameters (UI → audio)
    float trimDb;
    int32_t invert;
    int32_t fsAssigned;      // run the feedback suppressor
    int32_t tuneAssigned;    // run the autotune
    float faderDb;           // ≤ −90 = −∞
    int32_t muted;
    int32_t solo;
    float balance;           // −1 (left) … 0 … +1 (right)
    int32_t mainOn;
    float monDb, subDb, fxDb;
    int32_t monPre, subPre, fxPre;
    // Kernels (permanent)
    LMCleanStage clean;
    LMFSStage fs;
    LMTuneStage tune;
    LMPEQ peq;
    LMCompStage comp;
    // Audio-thread state
    float *buf[2];           // working buffers (maxFrames each)
    AudioBufferList *abl;    // views of buf for the kernels
    float gTrim, gFader, gPanL, gPanR, gMain, gMon, gMonPre, gSub, gSubPre, gFx, gFxPre, gSolo;
    int32_t tuneRan, compRan;   // the kernel ran last block (one more pass to settle its readouts)
    // Meters (audio → UI)
    LMMeter inMeter;         // post-trim (clips = source samples at/over full scale)
    LMMeter outMeter;        // post-fader, post-balance
} LMStrip;

// MARK: - Mixer

#define LM_MIXER_STRIPS 8

typedef enum { LMBusMain = 0, LMBusMon = 1, LMBusSub = 2, LMBusFX = 3 } LMBus;
#define LM_MIXER_BUSES 4

typedef struct {
    LMStrip strip[LM_MIXER_STRIPS];
    // Audio-thread state
    double sampleRate;
    uint32_t maxFrames;
    float coef;              // one-pole smoothing coefficient (10 ms)
    float *bus[LM_MIXER_BUSES][2];   // MAIN L/R, MON L/R, SUB (ch 0 only), FX L/R
    float *soloRamp;         // per-sample PFL mix (0 = MON sends, 1 = PFL)
    float soloMix;
    // Meters (audio → UI)
    LMMeter busMeter[LM_MIXER_BUSES];
} LMMixer;

void lm_mixer_init(LMMixer *m);
/// Allocates the buses and every strip's buffers/kernels (2 channels each). Not real-time.
bool lm_mixer_allocate(LMMixer *m, uint32_t maxFrames, double sampleRate);
void lm_mixer_deallocate(LMMixer *m);
/// Non-RT, before start. channels 0 = strip off, 1 = mono, 2 = stereo. False if out of range.
bool lm_mixer_set_source(LMMixer *m, int32_t strip, uint32_t captureOffset, uint32_t channels);
/// Runs every active strip and fills the buses with `frames` frames (≤ maxFrames; more → silence).
void lm_mixer_process(LMMixer *m, const AudioBufferList *capture, uint32_t frames);
/// Bus buffer (valid for the frames of the last process). SUB has channel 0 only. NULL if out of range.
const float *lm_mixer_bus(const LMMixer *m, int32_t bus, int32_t channel);
LMStrip *lm_mixer_strip(LMMixer *m, int32_t strip);
float lm_mixer_bus_peak(const LMMixer *m, int32_t bus);
float lm_mixer_bus_rms(const LMMixer *m, int32_t bus);
uint64_t lm_mixer_bus_clips(const LMMixer *m, int32_t bus);
/// True when any active strip is soloed (MON = PFL).
bool lm_mixer_solo_active(const LMMixer *m);

// Strip parameters (any thread; atomics).
void lm_strip_set_trim(LMStrip *s, float db);
void lm_strip_set_invert(LMStrip *s, bool invert);
void lm_strip_set_hpf(LMStrip *s, bool enabled, float freq);
void lm_strip_set_gate(LMStrip *s, bool enabled, float thresholdDb, float rangeDb, float releaseMs);
void lm_strip_set_precomp(LMStrip *s, bool enabled, float amount, bool fast, float outputDb);
/// Assigns the feedback suppressor (also enables/disables its notches; they ramp out when unassigned).
void lm_strip_set_fs(LMStrip *s, bool assigned);
/// Assigns the autotune and sets its parameters (crossfades in/out).
void lm_strip_set_tune(LMStrip *s, bool assigned, int32_t key, int32_t scaleMask, float retuneMs, float amount,
                       float mix, bool hard);
void lm_strip_set_peq_enabled(LMStrip *s, bool enabled);
void lm_strip_set_peq_band(LMStrip *s, int32_t band, bool enabled, int32_t type, float freq, float gainDb, float q);
void lm_strip_set_comp(LMStrip *s, bool enabled, float thresholdDb, float ratio, float kneeDb, float attackMs,
                       float releaseMs, float makeupDb);
void lm_strip_set_fader(LMStrip *s, float db, bool muted);
void lm_strip_set_solo(LMStrip *s, bool solo);
void lm_strip_set_balance(LMStrip *s, float balance);
void lm_strip_set_main(LMStrip *s, bool on);
void lm_strip_set_mon(LMStrip *s, float db, bool pre);
void lm_strip_set_sub(LMStrip *s, float db, bool pre);
void lm_strip_set_fx(LMStrip *s, float db, bool pre);

// Kernels of a strip (the FS detector thread attaches to lm_strip_fs; readouts of the others).
LMFSStage *lm_strip_fs(LMStrip *s);
LMTuneStage *lm_strip_tune(LMStrip *s);
LMCleanStage *lm_strip_clean(LMStrip *s);
LMCompStage *lm_strip_comp(LMStrip *s);
LMPEQ *lm_strip_peq(LMStrip *s);

// Strip readouts (audio → UI).
uint32_t lm_strip_channels(const LMStrip *s);
float lm_strip_in_peak(const LMStrip *s);
float lm_strip_in_rms(const LMStrip *s);
uint64_t lm_strip_in_clips(const LMStrip *s);
float lm_strip_out_peak(const LMStrip *s);
float lm_strip_out_rms(const LMStrip *s);
uint64_t lm_strip_out_clips(const LMStrip *s);
float lm_strip_comp_reduction_db(const LMStrip *s);
float lm_strip_precomp_reduction_db(const LMStrip *s);
bool lm_strip_gate_open(const LMStrip *s);

// MARK: - Monitor stage: level → mute/panic → safety peak limiter (−1 dBFS) → meter

typedef struct {
    // Parameters (UI → audio)
    float levelDb;           // ≤ −90 = −∞
    int32_t muted;
    int32_t panic;           // global panic MUTE
    // Audio-thread state
    double sampleRate;
    float gain, coef;        // smoothed level
    float muteGain, muteStep;  // 5 ms linear mute/panic ramp
    float limGain, relCoef, ceiling;
    // Readouts (audio → UI)
    LMMeter meter;           // post-limiter
    float reductionDb;       // most negative limiter GR in the last block
} LMMonitorStage;

void lm_monitor_init(LMMonitorStage *s);
void lm_monitor_reset(LMMonitorStage *s, double sampleRate);
/// In place on two channels (either may be NULL).
void lm_monitor_process(LMMonitorStage *s, float *l, float *r, uint32_t frames);
void lm_monitor_set_level(LMMonitorStage *s, float db);
void lm_monitor_set_muted(LMMonitorStage *s, bool muted);
void lm_monitor_set_panic(LMMonitorStage *s, bool panic);
float lm_monitor_peak(const LMMonitorStage *s);
float lm_monitor_rms(const LMMonitorStage *s);
uint64_t lm_monitor_clips(const LMMonitorStage *s);
float lm_monitor_reduction_db(const LMMonitorStage *s);

// MARK: - Sub aux mode (additive to LMSubStage)

/// false (default) = sub derived from the main pair by the crossover (lm_sub_process);
/// true = sub fed from a mono aux buffer (the mixer SUB bus), mains are not high-passed.
void lm_sub_set_aux(LMSubStage *s, bool aux);
/// Like lm_sub_process, plus the aux input used in aux mode (NULL = silence).
void lm_sub_process_aux(LMSubStage *s, float *mainL, float *mainR, const float *auxIn, float *subA, float *subB,
                        uint32_t frames);
