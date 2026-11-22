// Stereo FDN reverb kernel, 100 % wet. Real-time C.
//
// Input low cut / high cut → pre-delay → early reflections + 8-line feedback delay network
// (Hadamard mixing, prime delay lengths scaled by size, per-line RT60 gain and one-pole damping,
// slow modulation) → M/S width.
//
// Threads: mb_reverb_create / destroy / reset are control-side (not real-time). mb_reverb_set_params
// may run on any thread at any time (relaxed atomic stores per field). mb_reverb_process runs on one
// render thread: no allocation, locks or syscalls; every parameter change is smoothed.
#pragma once

#include "CMuzicBoxDSP.h"

#define MB_REVERB_LINES 8
#define MB_REVERB_MAX_RATE 192000.0
#define MB_REVERB_PREDELAY_MAX_MS 200.0f
#define MB_REVERB_DECAY_MIN 0.2f
#define MB_REVERB_DECAY_MAX 10.0f
#define MB_REVERB_LOWCUT_MIN 20.0f
#define MB_REVERB_LOWCUT_MAX 1000.0f
#define MB_REVERB_HIGHCUT_MIN 1000.0f
#define MB_REVERB_HIGHCUT_MAX 20000.0f

typedef struct {
    float preDelayMs;     // 0 … 200
    float size;           // 0 … 1
    float decaySeconds;   // RT60, 0.2 … 10
    float damping;        // 0 … 1: high-frequency RT60 = decay × (1 − 0.9 × damping)
    float lowCutHz;       // 20 … 1000, input high-pass
    float highCutHz;      // 1000 … 20000, input low-pass (≤ 0.45 × rate)
    float width;          // 0 = mono … 1 = full stereo
    float earlyLevel;     // 0 … 1
    float modDepth;       // 0 … 1
} MBReverbParams;

typedef struct MBReverb MBReverb;

/// One allocation (~1 MB) sized for MB_REVERB_MAX_RATE and size 1, pages touched and pinned. Ready to
/// process at 48 kHz with mb_reverb_default_params. NULL on failure (the caller keeps its return muted).
MBReverb *mb_reverb_create(void);
void mb_reverb_destroy(MBReverb *r);
/// Clears all audio state for `sampleRate` (clamped to 8 … 192 kHz) and jumps every smoothed value to
/// the current parameters. Only while mb_reverb_process cannot run (engine stopped).
void mb_reverb_reset(MBReverb *r, double sampleRate);
/// Any thread: the next mb_reverb_process starts from silence (drops the tail, e.g. on enable).
void mb_reverb_clear(MBReverb *r);
/// Blocks muted because the network went non-finite (state cleared each time).
uint64_t mb_reverb_faults(const MBReverb *r);
/// Clamps each field to its range (a non-finite field takes the default).
void mb_reverb_set_params(MBReverb *r, const MBReverbParams *p);
void mb_reverb_get_params(const MBReverb *r, MBReverbParams *p);
/// `inR` NULL = mono input. `in*` may alias `out*`. Input is clamped to ±64. Output level grows with
/// decay and size (about −2 dB of the input power at 2 s, +4 dB at 10 s); the return level sets the mix.
void mb_reverb_process(MBReverb *r, const float *inL, const float *inR, float *outL, float *outR, uint32_t frames);
/// Counts subnormal and non-finite values in the whole audio state. Not real-time (for tests).
void mb_reverb_scan_state(const MBReverb *r, uint64_t *denormals, uint64_t *nonFinite);

MBReverbParams mb_reverb_default_params(void);

/// Parameter sets for the AVAudioUnitReverb factory presets used before this kernel, in the order of
/// the Swift `ReverbPreset` enum.
typedef enum {
    MBReverbPresetSmallRoom = 0,
    MBReverbPresetMediumRoom,
    MBReverbPresetLargeRoom,
    MBReverbPresetLargeRoom2,
    MBReverbPresetMediumHall,
    MBReverbPresetMediumHall2,
    MBReverbPresetMediumHall3,
    MBReverbPresetLargeHall,
    MBReverbPresetLargeHall2,
    MBReverbPresetPlate,
    MBReverbPresetMediumChamber,
    MBReverbPresetLargeChamber,
    MBReverbPresetCathedral,
    MBReverbPresetCount
} MBReverbPreset;

/// False (and `out` untouched) when `preset` is out of range.
bool mb_reverb_preset(int32_t preset, MBReverbParams *out);
/// The Swift `ReverbPreset` raw value of `preset` ("smallRoom", …), NULL when out of range.
const char *mb_reverb_preset_key(int32_t preset);
