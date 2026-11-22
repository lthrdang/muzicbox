// 8-input mixer core: channel strips, bus sums, monitor stage. Real-time C.
//
// Signal flow of one strip (all in mb_mixer_process, inside the IO callback):
//
//   capture[offset … offset+channels−1]
//     → trim (dB, smoothed) → polarity → input meter (post-trim)
//     → MBCleanStage (HPF 24 dB/oct, gate, preamp comp)
//     → [MBFSStage when assigned] → [MBTuneStage when assigned]
//     → MBPEQ (4 RBJ bands) → MBCompStage (its internal fader stays at 0 dB)
//     → balance / pan                                    ← "pre" tap (pre-fader, post-comp, post-balance)
//     → fader × mute (smoothed)                          ← "post" tap
//     → output meter → sends: MAIN (assign), MON, SUB, REVERB, ECHO
//
// Key tap (music analysis, off the buses): every active strip with `keySource` set adds its signal right
// after trim/polarity (mono as is, stereo as (L+R)/2) and BEFORE the clean stage, FS, tune, PEQ, comp,
// fader and mute. So mute, fader and EQ never change what the tap hears. After all strips the mix is
// low-passed (4th-order Butterworth ≈ 4.5 kHz), decimated by MB_KEY_DECIMATION and pushed into a
// lock-free single-producer ring read by a non-real-time analysis thread (mb_mixer_key_*). With no key
// source the ring still advances with zeros, so the reader sees silence and time keeps moving.
//
// Recorder taps (MBRecorder.h, mb_mixer_set_recorder): each active strip copies its own channels into
// the recorder either at the key tap's point ("raw": post trim/polarity, before every kernel) or after
// the compressor and before balance/pan ("processed": EQ and dynamics are in, fader, mute and pan are not).
//
// Choices:
// - Mono strip → stereo with constant-power pan (sin/cos, −3 dB at centre). Stereo strip → balance
//   (0 dB both sides at centre; turning right fades the left side linearly to −∞ at full right).
// - SUB send is mono and taken BEFORE pan/balance: mono strip = the strip signal itself, stereo strip
//   = (L+R)/2. So pan/balance never changes what the sub gets, and a centred mono source with SUB at
//   0 dB reaches the sub at 0 dB (not −3 dB).
// - MON / REVERB / ECHO / PFL are stereo and taken after pan/balance (same image as MAIN).
// - Solo = PFL: when any active strip is soloed, MON carries the sum of the soloed strips' "pre"
//   signal (pre-fader, post-comp, post-balance) and the MON sends are ignored. The switch between the
//   two MON sources is a ~10 ms crossfade. PFL ignores mute (you can listen to a muted channel).
// - Mute = part of the fader gain: a muted strip sends nothing to MAIN, SUB, REVERB, ECHO or post-fader MON;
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
void mb_meter_commit(MBMeter *m, float blockPeak, float blockMeanSquare, uint32_t clips, uint32_t frames,
                     double sampleRate);

// MARK: - Parametric EQ: 4 RBJ biquads, coefficients identical to Response.swift

#define MB_PEQ_BANDS 4

typedef enum {
    MBPEQLowShelf = 0,   // RBJ shelf, S = 1
    MBPEQPeak = 1,       // RBJ peaking, band Q
    MBPEQHighShelf = 2,  // RBJ shelf, S = 1
    MBPEQHighPass = 3,   // 12 dB/oct Butterworth (Q = 1/√2; the band's Q is ignored, as in Response.bandDb)
    MBPEQLowPass = 4,    // 12 dB/oct Butterworth (Q = 1/√2)
} MBPEQType;

typedef struct {
    int32_t enabled;
    int32_t type;        // MBPEQType
    float freq, gainDb, q;
} MBPEQBand;

typedef struct {
    // Parameters (UI → audio)
    int32_t enabled;
    MBPEQBand band[MB_PEQ_BANDS];
    // Audio-thread state
    double sampleRate;
    float cache[MB_PEQ_BANDS][4];    // type, freq, gain, q of the current coefficients
    int32_t active[MB_PEQ_BANDS];    // band runs (enabled and not flat)
    MBBiquadCoefs k[MB_PEQ_BANDS];
    float z[MB_PEQ_BANDS][2][2];     // [band][channel][z1,z2]
} MBPEQ;

void mb_peq_init(MBPEQ *e);
/// Clears filter state for a run at `sampleRate`. Not real-time.
void mb_peq_reset(MBPEQ *e, double sampleRate);
/// In place on up to 2 channels (`ch1` may be NULL). Coefficients are recomputed only when a band's
/// parameters changed (per block; filter state is kept). Disabled or flat bands are skipped.
void mb_peq_process(MBPEQ *e, float *ch0, float *ch1, uint32_t frames);
void mb_peq_set_enabled(MBPEQ *e, bool enabled);
void mb_peq_set_band(MBPEQ *e, int32_t band, bool enabled, int32_t type, float freq, float gainDb, float q);
/// Normalized coefficients of one band (the exact Response.swift formulas, computed in double).
MBBiquadCoefs mb_peq_coefs(int32_t type, double sampleRate, double freq, double gainDb, double q);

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
    int32_t keySource;       // feeds the key tap (pre-processing, pre-fader, pre-mute)
    float faderDb;          // ≤ −90 = −∞
    int32_t muted;
    int32_t solo;
    float balance;           // −1 (left) … 0 … +1 (right)
    int32_t mainOn;
    float monDb, subDb, revDb, echoDb;
    int32_t monPre, subPre, revPre, echoPre;
    // Kernels (permanent)
    MBCleanStage clean;
    MBFSStage fs;
    MBTuneStage tune;
    MBPEQ peq;
    MBCompStage comp;
    // Audio-thread state
    float *buf[2];           // working buffers (maxFrames each)
    AudioBufferList *abl;    // views of buf for the kernels
    float gTrim, gFader, gPanL, gPanR, gMain, gMon, gMonPre, gSub, gSubPre, gRev, gRevPre, gEcho, gEchoPre, gSolo;
    int32_t tuneRan, compRan;   // the kernel ran last block (one more pass to settle its readouts)
    // Meters (audio → UI)
    MBMeter inMeter;         // post-trim (clips = source samples at/over full scale)
    MBMeter outMeter;        // post-fader, post-balance
} MBStrip;

// MARK: - Mixer

#define MB_MIXER_STRIPS 8

typedef enum { MBBusMain = 0, MBBusMon = 1, MBBusSub = 2, MBBusReverb = 3, MBBusEcho = 4 } MBBus;
#define MB_MIXER_BUSES 5

/// Music analysis ring: a decimated mono copy of the key-source strips (single producer: the audio
/// thread; single consumer: the analysis thread).
#define MB_KEY_RING 65536       // power of two, ~21.8 s at 12 kHz
#define MB_KEY_DECIMATION 4

typedef struct {
    // Analysis ring (audio writes, analysis thread reads)
    float ring[MB_KEY_RING];
    uint64_t writePos;          // decimated samples written since allocate (release/acquire)
    // Audio-thread state
    MBBiquadCoefs lp[2];        // anti-alias low-pass: 2 Butterworth sections (Q 0.5412, 1.3066) ≈ 4.5 kHz
    float z[2][2];              // [section][z1,z2]
    uint32_t phase;             // input samples since the last kept sample (0 … MB_KEY_DECIMATION−1)
    float *mix;                 // scratch: sum of the key-source strips (maxFrames)
} MBKeyTap;

typedef struct {
    MBStrip strip[MB_MIXER_STRIPS];
    MBKeyTap keyTap;
    // Audio-thread state
    double sampleRate;
    uint32_t maxFrames;
    float coef;              // one-pole smoothing coefficient (10 ms)
    float *bus[MB_MIXER_BUSES][2];   // MAIN L/R, MON L/R, SUB (ch 0 only), REVERB L/R, ECHO L/R
    float *soloRamp;         // per-sample PFL mix (0 = MON sends, 1 = PFL)
    float soloMix;
    // Meters (audio → UI)
    MBMeter busMeter[MB_MIXER_BUSES];
    // Recorder strip taps (NULL = none)
    MBRecorder *recorder;
} MBMixer;

void mb_mixer_init(MBMixer *m);
/// Allocates the buses and every strip's buffers/kernels (2 channels each). Not real-time.
bool mb_mixer_allocate(MBMixer *m, uint32_t maxFrames, double sampleRate);
void mb_mixer_deallocate(MBMixer *m);
/// Non-RT, before start. channels 0 = strip off, 1 = mono, 2 = stereo. False if out of range.
bool mb_mixer_set_source(MBMixer *m, int32_t strip, uint32_t captureOffset, uint32_t channels);
/// Runs every active strip and fills the buses with `frames` frames (≤ maxFrames; more → silence).
void mb_mixer_process(MBMixer *m, const AudioBufferList *capture, uint32_t frames);
/// Bus buffer (valid for the frames of the last process). SUB has channel 0 only. NULL if out of range.
const float *mb_mixer_bus(const MBMixer *m, int32_t bus, int32_t channel);
MBStrip *mb_mixer_strip(MBMixer *m, int32_t strip);
float mb_mixer_bus_peak(const MBMixer *m, int32_t bus);
float mb_mixer_bus_rms(const MBMixer *m, int32_t bus);
uint64_t mb_mixer_bus_clips(const MBMixer *m, int32_t bus);
/// True when any active strip is soloed (MON = PFL).
bool mb_mixer_solo_active(const MBMixer *m);
/// Attaches the recorder the strips feed (NULL detaches). Each active strip i then copies its signal
/// into ring channels 2i (left or mono) and 2i+1 (right, stereo strips) of the recorder's open cycle:
/// MBRecTapRaw = right after trim/polarity (where the key tap reads), MBRecTapProcessed = after the
/// compressor and before balance/pan, fader and mute. mb_mixer_process must then run only on the IO
/// thread, between mb_rec_begin and mb_rec_commit. The recorder must outlive the attachment.
/// mb_mixer_init clears it; mb_mixer_allocate keeps it.
void mb_mixer_set_recorder(MBMixer *m, MBRecorder *recorder);

// Key tap (analysis thread). The ring holds the key-source mix at mb_mixer_key_rate().
/// Absolute count of decimated samples written (acquire).
uint64_t mb_mixer_key_write_pos(const MBMixer *m);
/// Copies `count` samples starting at absolute position `from` (caller keeps from ≥ writePos − MB_KEY_RING).
void mb_mixer_key_read(const MBMixer *m, uint64_t from, float *dst, uint32_t count);
/// Sample rate of the ring: sampleRate / MB_KEY_DECIMATION.
double mb_mixer_key_rate(const MBMixer *m);

// Strip parameters (any thread; atomics).
void mb_strip_set_trim(MBStrip *s, float db);
void mb_strip_set_invert(MBStrip *s, bool invert);
void mb_strip_set_hpf(MBStrip *s, bool enabled, float freq);
void mb_strip_set_gate(MBStrip *s, bool enabled, float thresholdDb, float rangeDb, float releaseMs);
void mb_strip_set_precomp(MBStrip *s, bool enabled, float amount, bool fast, float outputDb);
/// Assigns the feedback suppressor (also enables/disables its notches; they ramp out when unassigned).
void mb_strip_set_fs(MBStrip *s, bool assigned);
/// Assigns the autotune and sets its parameters (crossfades in/out).
void mb_strip_set_tune(MBStrip *s, bool assigned, int32_t key, int32_t scaleMask, float retuneMs, float amount,
                       float mix, bool hard);
void mb_strip_set_peq_enabled(MBStrip *s, bool enabled);
void mb_strip_set_peq_band(MBStrip *s, int32_t band, bool enabled, int32_t type, float freq, float gainDb, float q);
void mb_strip_set_comp(MBStrip *s, bool enabled, float thresholdDb, float ratio, float kneeDb, float attackMs,
                       float releaseMs, float makeupDb);
void mb_strip_set_fader(MBStrip *s, float db, bool muted);
void mb_strip_set_solo(MBStrip *s, bool solo);
/// Makes the strip a key-tap source (taken after trim/polarity, before any processing, fader or mute).
void mb_strip_set_key_source(MBStrip *s, bool on);
void mb_strip_set_balance(MBStrip *s, float balance);
void mb_strip_set_main(MBStrip *s, bool on);
void mb_strip_set_mon(MBStrip *s, float db, bool pre);
void mb_strip_set_sub(MBStrip *s, float db, bool pre);
void mb_strip_set_reverb(MBStrip *s, float db, bool pre);
void mb_strip_set_echo(MBStrip *s, float db, bool pre);

// Kernels of a strip (the FS detector thread attaches to mb_strip_fs; readouts of the others).
MBFSStage *mb_strip_fs(MBStrip *s);
MBTuneStage *mb_strip_tune(MBStrip *s);
MBCleanStage *mb_strip_clean(MBStrip *s);
MBCompStage *mb_strip_comp(MBStrip *s);
MBPEQ *mb_strip_peq(MBStrip *s);

// Strip readouts (audio → UI).
uint32_t mb_strip_channels(const MBStrip *s);
float mb_strip_in_peak(const MBStrip *s);
float mb_strip_in_rms(const MBStrip *s);
uint64_t mb_strip_in_clips(const MBStrip *s);
float mb_strip_out_peak(const MBStrip *s);
float mb_strip_out_rms(const MBStrip *s);
uint64_t mb_strip_out_clips(const MBStrip *s);
float mb_strip_comp_reduction_db(const MBStrip *s);
float mb_strip_precomp_reduction_db(const MBStrip *s);
bool mb_strip_gate_open(const MBStrip *s);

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
    MBMeter meter;           // post-limiter
    float reductionDb;       // most negative limiter GR in the last block
} MBMonitorStage;

void mb_monitor_init(MBMonitorStage *s);
void mb_monitor_reset(MBMonitorStage *s, double sampleRate);
/// In place on two channels (either may be NULL).
void mb_monitor_process(MBMonitorStage *s, float *l, float *r, uint32_t frames);
void mb_monitor_set_level(MBMonitorStage *s, float db);
void mb_monitor_set_muted(MBMonitorStage *s, bool muted);
void mb_monitor_set_panic(MBMonitorStage *s, bool panic);
float mb_monitor_peak(const MBMonitorStage *s);
float mb_monitor_rms(const MBMonitorStage *s);
uint64_t mb_monitor_clips(const MBMonitorStage *s);
float mb_monitor_reduction_db(const MBMonitorStage *s);

// MARK: - Sub aux mode (additive to MBSubStage)

/// false (default) = sub derived from the main pair by the crossover (mb_sub_process);
/// true = sub fed from a mono aux buffer (the mixer SUB bus), mains are not high-passed.
void mb_sub_set_aux(MBSubStage *s, bool aux);
/// Like mb_sub_process, plus the aux input used in aux mode (NULL = silence).
void mb_sub_process_aux(MBSubStage *s, float *mainL, float *mainR, const float *auxIn, float *subA, float *subB,
                        uint32_t frames);
