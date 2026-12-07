#include "CMuzicBoxDSP.h"

#include <math.h>
#include <mach/mach_time.h>
#include <stdlib.h>
#include <string.h>

// MARK: - Time

uint64_t mb_now(void) { return mach_absolute_time(); }

double mb_ticks_to_seconds(void) {
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    return (double)tb.numer / (double)tb.denom * 1e-9;
}

static inline float db_to_lin(float db) { return powf(10.0f, db / 20.0f); }

/// One-pole smoothing coefficient for a time constant (seconds).
static inline float smoothing_coef(double sampleRate, double seconds) {
    return (float)(1.0 - exp(-1.0 / (seconds * sampleRate)));
}

// MARK: - Buffers (allocation happens only in allocate/deallocate, never while rendering)

bool mb_inbuffer_alloc(MBInBuffer *b, uint32_t inChannels, uint32_t outChannels, uint32_t capacity) {
    memset(b, 0, sizeof(*b));
    if (inChannels == 0 || inChannels > MB_MAX_CHANNELS || outChannels > MB_MAX_CHANNELS || capacity == 0) return false;
    uint32_t storageChannels = inChannels > outChannels ? inChannels : outChannels;
    size_t ablSize = offsetof(AudioBufferList, mBuffers) + sizeof(AudioBuffer) * inChannels;
    b->abl = (AudioBufferList *)calloc(1, ablSize);
    b->storage = (float *)calloc((size_t)storageChannels * capacity, sizeof(float));
    if (!b->abl || !b->storage) {
        free(b->abl);
        free(b->storage);
        memset(b, 0, sizeof(*b));
        return false;
    }
    b->channels = inChannels;
    b->storageChannels = storageChannels;
    b->capacity = capacity;
    b->abl->mNumberBuffers = inChannels;
    return true;
}

void mb_inbuffer_free(MBInBuffer *b) {
    free(b->abl);
    free(b->storage);
    memset(b, 0, sizeof(*b));
}

AudioBufferList *mb_inbuffer_prepare(MBInBuffer *b, uint32_t frames) {
    if (!b->abl || frames > b->capacity) return NULL;
    for (uint32_t c = 0; c < b->channels; c++) {
        b->abl->mBuffers[c].mNumberChannels = 1;
        b->abl->mBuffers[c].mDataByteSize = frames * sizeof(float);
        b->abl->mBuffers[c].mData = b->storage + (size_t)c * b->capacity;
    }
    return b->abl;
}

/// Host may hand us output buffers with NULL mData ("render in place"): point them at our storage.
static void route_output(MBInBuffer *b, AudioBufferList *out, uint32_t frames) {
    uint32_t n = out->mNumberBuffers;
    for (uint32_t c = 0; c < n; c++) {
        if (out->mBuffers[c].mData == NULL && c < b->storageChannels) {
            out->mBuffers[c].mData = b->storage + (size_t)c * b->capacity;
        }
        out->mBuffers[c].mDataByteSize = frames * sizeof(float);
    }
}

// MARK: - Meter

static inline void meter_commit(MBMeter *m, float blockPeak, float blockMeanSquare, uint32_t clips,
                                uint32_t frames, double sampleRate) {
    // ~300 ms decay for both peak and RMS.
    float decay = expf(-(float)frames / (float)(0.3 * sampleRate));
    float peak = mb_load_f(&m->peak) * decay;
    if (blockPeak > peak) peak = blockPeak;
    if (peak < 1e-9f) peak = 0.0f;
    m->meanSquare += (1.0f - decay) * (blockMeanSquare - m->meanSquare);
    if (m->meanSquare < 1e-18f) m->meanSquare = 0.0f;
    mb_store_f(&m->peak, peak);
    mb_store_f(&m->rms, sqrtf(m->meanSquare));
    if (clips) mb_add_u64(&m->clips, clips);
}

void mb_meter_commit(MBMeter *m, float blockPeak, float blockMeanSquare, uint32_t clips, uint32_t frames,
                     double sampleRate) {
    meter_commit(m, blockPeak, blockMeanSquare, clips, frames, sampleRate);
}

// MARK: - Input stage

void mb_input_init(MBInputStage *s) {
    memset(s, 0, sizeof(*s));
    s->gainDb = 0.0f;
    s->gain = 1.0f;
    s->channelMode = MBChannelLeft;
    s->sampleRate = 48000.0;
}

bool mb_input_allocate(MBInputStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    mb_inbuffer_free(&s->in);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->gainCoef = smoothing_coef(s->sampleRate, 0.010);
    s->gain = db_to_lin(mb_load_f(&s->gainDb));
    s->hasExpected = 0;
    s->meter.meanSquare = 0;
    return mb_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void mb_input_deallocate(MBInputStage *s) { mb_inbuffer_free(&s->in); }

void mb_input_process(MBInputStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames,
                      const AudioTimeStamp *ts) {
    mb_add_u64(&s->cycles, 1);

    // Timeline continuity: the HAL's sample time must advance by exactly `frames` each cycle.
    if (ts && (ts->mFlags & kAudioTimeStampSampleTimeValid)) {
        if (s->hasExpected && fabs(ts->mSampleTime - s->expectedSampleTime) > 0.5) {
            mb_add_u64(&s->discontinuities, 1);
        }
        s->expectedSampleTime = ts->mSampleTime + frames;
        s->hasExpected = 1;
    }

    route_output(&s->in, out, frames);

    uint32_t inCh = in->mNumberBuffers;
    uint32_t outCh = out->mNumberBuffers;
    if (inCh == 0 || outCh == 0) return;

    const float *left = (const float *)in->mBuffers[0].mData;
    const float *right = inCh > 1 ? (const float *)in->mBuffers[1].mData : left;
    int32_t mode = mb_load_i32(&s->channelMode);
    float target = db_to_lin(mb_load_f(&s->gainDb));
    float g = s->gain;
    const float coef = s->gainCoef;

    float peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0;

    for (uint32_t i = 0; i < frames; i++) {
        float l = left[i], r = right[i];
        float x = mode == MBChannelRight ? r : (mode == MBChannelMix ? 0.5f * (l + r) : l);
        if (fabsf(x) >= 0.999f) clips++;  // the mic itself is clipping (before our gain)
        g += (target - g) * coef;
        float y = x * g;
        // All reads of frame i happen above, so in-place (out aliasing in) is safe.
        for (uint32_t c = 0; c < outCh; c++) ((float *)out->mBuffers[c].mData)[i] = y;
        float a = fabsf(y);
        if (a > peak) peak = a;
        sumSq += y * y;
    }
    s->gain = g;
    meter_commit(&s->meter, peak, frames ? sumSq / (float)frames : 0.0f, clips, frames, s->sampleRate);
}

AudioBufferList *mb_input_prepare(MBInputStage *s, uint32_t frames) { return mb_inbuffer_prepare(&s->in, frames); }
AudioBufferList *mb_output_prepare(MBOutputStage *s, uint32_t frames) { return mb_inbuffer_prepare(&s->in, frames); }
void mb_input_set_gain_db(MBInputStage *s, float db) { mb_store_f(&s->gainDb, db); }
void mb_input_set_channel_mode(MBInputStage *s, int32_t mode) { mb_store_i32(&s->channelMode, mode); }
float mb_input_peak(const MBInputStage *s) { return mb_load_f(&s->meter.peak); }
float mb_input_rms(const MBInputStage *s) { return mb_load_f(&s->meter.rms); }
uint64_t mb_input_clips(const MBInputStage *s) { return mb_load_u64(&s->meter.clips); }
uint64_t mb_input_discontinuities(const MBInputStage *s) { return mb_load_u64(&s->discontinuities); }
uint64_t mb_input_cycles(const MBInputStage *s) { return mb_load_u64(&s->cycles); }

// MARK: - Output stage

void mb_output_init(MBOutputStage *s) {
    memset(s, 0, sizeof(*s));
    s->volumeDb = -30.0f;
    s->muted = 1;          // always start muted
    s->muteGain = 0.0f;
    s->volume = db_to_lin(s->volumeDb);
    s->sampleRate = 48000.0;
    s->secondsPerTick = mb_ticks_to_seconds();
}

bool mb_output_allocate(MBOutputStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    mb_inbuffer_free(&s->in);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->volumeCoef = smoothing_coef(s->sampleRate, 0.030);
    s->muteStep = (float)(1.0 / (0.005 * s->sampleRate));  // 5 ms fade: fast but click-free
    s->volume = db_to_lin(mb_load_f(&s->volumeDb));
    s->muteGain = mb_load_i32(&s->muted) ? 0.0f : 1.0f;
    s->startGain = 0.0f;
    s->startStep = (float)(1.0 / (0.200 * s->sampleRate));  // 200 ms fade-in after a (re)start
    s->meter.meanSquare = 0;
    return mb_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void mb_output_deallocate(MBOutputStage *s) { mb_inbuffer_free(&s->in); }

void mb_output_process(MBOutputStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames,
                       uint64_t startTicks) {
    route_output(&s->in, out, frames);
    uint32_t inCh = in->mNumberBuffers;
    uint32_t outCh = out->mNumberBuffers;
    if (inCh == 0 || outCh == 0) return;

    // Recorder MIX tap: the input as it arrives (post-limiter), before volume, mute, the start fade
    // and the clamp. Taken before the gain loop because `out` may alias `in`. No-op without an open
    // recorder cycle.
    MBRecorder *rec = __atomic_load_n(&s->recorder, __ATOMIC_ACQUIRE);
    if (rec) {
        mb_rec_write(rec, mb_rec_mix_channel(0), (const float *)in->mBuffers[0].mData, frames);
        mb_rec_write(rec, mb_rec_mix_channel(1), (const float *)in->mBuffers[inCh > 1 ? 1 : 0].mData, frames);
    }

    float target = db_to_lin(mb_load_f(&s->volumeDb));
    float muteTarget = mb_load_i32(&s->muted) ? 0.0f : 1.0f;
    const float coef = s->volumeCoef, step = s->muteStep;
    float peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0;

    // Gains are computed once per frame and applied to every channel.
    float v = s->volume, m = s->muteGain, st = s->startGain;
    const float stStep = s->startStep;
    for (uint32_t i = 0; i < frames; i++) {
        v += (target - v) * coef;
        if (m < muteTarget) { m += step; if (m > muteTarget) m = muteTarget; }
        else if (m > muteTarget) { m -= step; if (m < muteTarget) m = muteTarget; }
        if (st < 1.0f) { st += stStep; if (st > 1.0f) st = 1.0f; }
        float g = v * m * st;
        for (uint32_t c = 0; c < outCh; c++) {
            const float *src = (const float *)in->mBuffers[c < inCh ? c : inCh - 1].mData;
            float y = src[i] * g;
            // Safety clamp until the real limiter arrives (Phase 2).
            if (y > 1.0f) { y = 1.0f; clips++; }
            else if (y < -1.0f) { y = -1.0f; clips++; }
            ((float *)out->mBuffers[c].mData)[i] = y;
            float a = fabsf(y);
            if (a > peak) peak = a;
            if (c == 0) sumSq += y * y;
        }
    }
    s->volume = v;
    s->muteGain = m;
    s->startGain = st;
    meter_commit(&s->meter, peak, frames ? sumSq / (float)frames : 0.0f, clips, frames, s->sampleRate);

    // CPU load of the whole upstream chain for this cycle.
    double elapsed = (double)(mb_now() - startTicks) * s->secondsPerTick;
    double budget = (double)frames / s->sampleRate;
    float load = budget > 0 ? (float)(elapsed / budget) : 0.0f;
    if (load > 1.0f) mb_add_u64(&s->overBudget, 1);
    float avg = mb_load_f(&s->cpuLoad);
    mb_store_f(&s->cpuLoad, avg + 0.05f * (load - avg));
    float pk = mb_load_f(&s->cpuPeak) * 0.995f;
    mb_store_f(&s->cpuPeak, load > pk ? load : pk);
}

void mb_output_set_volume_db(MBOutputStage *s, float db) { mb_store_f(&s->volumeDb, db); }
void mb_output_set_muted(MBOutputStage *s, bool muted) { mb_store_i32(&s->muted, muted ? 1 : 0); }
void mb_output_set_recorder(MBOutputStage *s, MBRecorder *recorder) {
    __atomic_store_n(&s->recorder, recorder, __ATOMIC_RELEASE);
}
float mb_output_peak(const MBOutputStage *s) { return mb_load_f(&s->meter.peak); }
float mb_output_rms(const MBOutputStage *s) { return mb_load_f(&s->meter.rms); }
uint64_t mb_output_clips(const MBOutputStage *s) { return mb_load_u64(&s->meter.clips); }
float mb_output_cpu_load(const MBOutputStage *s) { return mb_load_f(&s->cpuLoad); }
float mb_output_cpu_peak(const MBOutputStage *s) { return mb_load_f(&s->cpuPeak); }
uint64_t mb_output_over_budget(const MBOutputStage *s) { return mb_load_u64(&s->overBudget); }

// MARK: - App channel

void mb_app_init(MBAppStage *s) {
    memset(s, 0, sizeof(*s));
    s->faderDb = 0.0f;
    s->sampleRate = 48000.0;
    s->trim = s->fader = 1.0f;
}

bool mb_app_allocate(MBAppStage *s, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    mb_inbuffer_free(&s->out);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->coef = smoothing_coef(s->sampleRate, 0.010);
    s->trim = db_to_lin(mb_load_f(&s->trimDb));
    float f = mb_load_f(&s->faderDb);
    s->fader = (mb_load_i32(&s->muted) || f <= -90.0f) ? 0.0f : db_to_lin(f);
    s->meter.meanSquare = 0;
    return mb_inbuffer_alloc(&s->out, outChannels, outChannels, maxFrames);
}

void mb_app_deallocate(MBAppStage *s) { mb_inbuffer_free(&s->out); }

void mb_app_set_source(MBAppStage *s, const AudioBufferList *source) { s->source = source; }

void mb_app_process(MBAppStage *s, AudioBufferList *out, uint32_t frames) {
    route_output(&s->out, out, frames);
    uint32_t outCh = out->mNumberBuffers;
    if (outCh == 0) return;
    const AudioBufferList *src = s->source;
    uint32_t srcCh = src ? src->mNumberBuffers : 0;

    const float trimTarget = db_to_lin(mb_load_f(&s->trimDb));
    const float fdb = mb_load_f(&s->faderDb);
    const float faderTarget = (mb_load_i32(&s->muted) || fdb <= -90.0f) ? 0.0f : db_to_lin(fdb);
    const float coef = s->coef;
    float t = s->trim, f = s->fader, peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0;

    for (uint32_t i = 0; i < frames; i++) {
        t += (trimTarget - t) * coef;
        f += (faderTarget - f) * coef;
        for (uint32_t c = 0; c < outCh; c++) {
            float x = 0.0f;
            if (srcCh > 0) {
                const float *in = (const float *)src->mBuffers[c < srcCh ? c : srcCh - 1].mData;
                if (in) x = in[i];
            }
            float pre = x * t;
            float a = fabsf(pre);
            if (a > peak) peak = a;
            if (a >= 1.0f) clips++;
            if (c == 0) sumSq += pre * pre;
            ((float *)out->mBuffers[c].mData)[i] = pre * f;
        }
    }
    s->trim = t;
    s->fader = fabsf(f - faderTarget) < 1e-6f ? faderTarget : f;
    meter_commit(&s->meter, peak, frames ? sumSq / (float)frames : 0.0f, clips, frames, s->sampleRate);
}

void mb_app_set(MBAppStage *s, float trimDb, float faderDb, bool muted) {
    mb_store_f(&s->trimDb, trimDb);
    mb_store_f(&s->faderDb, faderDb);
    mb_store_i32(&s->muted, muted ? 1 : 0);
}

float mb_app_peak(const MBAppStage *s) { return mb_load_f(&s->meter.peak); }
float mb_app_rms(const MBAppStage *s) { return mb_load_f(&s->meter.rms); }
uint64_t mb_app_clips(const MBAppStage *s) { return mb_load_u64(&s->meter.clips); }

// MARK: - Sub out

MBBiquadCoefs mb_biquad_lowpass(double sampleRate, double freq, double q) {
    double w0 = 2.0 * M_PI * freq / sampleRate;
    double c = cos(w0), alpha = sin(w0) / (2.0 * q);
    double a0 = 1.0 + alpha;
    MBBiquadCoefs k;
    k.b0 = (float)(((1.0 - c) / 2.0) / a0);
    k.b1 = (float)((1.0 - c) / a0);
    k.b2 = k.b0;
    k.a1 = (float)((-2.0 * c) / a0);
    k.a2 = (float)((1.0 - alpha) / a0);
    return k;
}

static inline float biquad_run(const MBBiquadCoefs *k, float *z, float x) {
    float y = k->b0 * x + z[0];
    z[0] = k->b1 * x - k->a1 * y + z[1];
    z[1] = k->b2 * x - k->a2 * y;
    return y;
}

void mb_sub_init(MBSubStage *s) {
    memset(s, 0, sizeof(*s));
    s->crossoverHz = 90.0f;
    s->mainHighPass = 1;
    s->subsonicOn = 1;
    s->subsonicHz = 30.0f;
    s->eq[0] = (MBSubEQBand){50.0f, 0.0f, 1.4f};
    s->eq[1] = (MBSubEQBand){80.0f, 0.0f, 1.4f};
    s->sampleRate = 48000.0;
}

void mb_sub_reset(MBSubStage *s, double sampleRate) {
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    memset(s->zLp, 0, sizeof(s->zLp));
    memset(s->zSs, 0, sizeof(s->zSs));
    memset(s->zEq, 0, sizeof(s->zEq));
    memset(s->zHp, 0, sizeof(s->zHp));
    memset(s->ring, 0, sizeof(s->ring));
    s->ringPos = 0;
    s->cRate = -1.0f;   // force coefficients
    int on = mb_load_i32(&s->enabled);
    float l = mb_load_f(&s->levelDb);
    s->gain = (!on || mb_load_i32(&s->muted) || l <= -90.0f) ? 0.0f : db_to_lin(l);
    s->mainMix = (on && mb_load_i32(&s->mainHighPass)) ? 1.0f : 0.0f;
    s->mainGain = mb_load_i32(&s->mainMuted) ? 0.0f : 1.0f;
    s->auxMix = mb_load_i32(&s->auxMode) ? 1.0f : 0.0f;
    s->meter.meanSquare = 0;
}

static inline float clampf(float v, float lo, float hi) { return v < lo ? lo : (v > hi ? hi : v); }

static void sub_coefs(MBSubStage *s) {
    const double sr = s->sampleRate;
    const float nyq = 0.45f * (float)sr;
    float x = clampf(mb_load_f(&s->crossoverHz), 30.0f, 300.0f);
    float ss = clampf(mb_load_f(&s->subsonicHz), 10.0f, 80.0f);
    bool rate = s->cRate != (float)sr;
    if (rate || x != s->cXover) {
        // Linkwitz-Riley 4th order = two identical Butterworth (Q = 1/√2) sections.
        s->lp[0] = s->lp[1] = mb_biquad_lowpass(sr, x, M_SQRT1_2);
        s->hp[0] = s->hp[1] = mb_biquad_highpass(sr, x, M_SQRT1_2);
        s->cXover = x;
    }
    if (rate || ss != s->cSubsonic) {
        s->ss[0] = mb_biquad_highpass(sr, ss, 0.54119610);
        s->ss[1] = mb_biquad_highpass(sr, ss, 1.30656296);
        s->cSubsonic = ss;
    }
    for (int b = 0; b < 2; b++) {
        float f = clampf(mb_load_f(&s->eq[b].freq), 20.0f, nyq);
        float g = clampf(mb_load_f(&s->eq[b].gainDb), -15.0f, 15.0f);
        float q = clampf(mb_load_f(&s->eq[b].q), 0.3f, 10.0f);
        if (rate || f != s->cEq[b][0] || g != s->cEq[b][1] || q != s->cEq[b][2]) {
            s->peq[b] = mb_biquad_peaking(sr, f, q, g);
            s->cEq[b][0] = f; s->cEq[b][1] = g; s->cEq[b][2] = q;
        }
    }
    s->cRate = (float)sr;
}

void mb_sub_process(MBSubStage *s, float *mainL, float *mainR, float *subA, float *subB, uint32_t frames) {
    mb_sub_process_aux(s, mainL, mainR, NULL, subA, subB, frames);
}

void mb_sub_process_aux(MBSubStage *s, float *mainL, float *mainR, const float *auxIn, float *subA, float *subB,
                        uint32_t frames) {
    sub_coefs(s);
    // Source: crossover from the mains (0) or the aux input (1), crossfaded over 20 ms.
    const float auxTarget = mb_load_i32(&s->auxMode) ? 1.0f : 0.0f;
    float am = s->auxMix;
    const int on = mb_load_i32(&s->enabled);
    const float lvl = mb_load_f(&s->levelDb);
    const float gainTarget = (!on || mb_load_i32(&s->muted) || lvl <= -90.0f) ? 0.0f : db_to_lin(lvl);
    // The mains are only high-passed when a sub actually plays the low end.
    // In aux mode the sub has its own feed, so the mains stay full range.
    const float mixTarget = (on && mb_load_i32(&s->mainHighPass) && (subA || subB) && auxTarget == 0.0f) ? 1.0f : 0.0f;
    const float mainTarget = mb_load_i32(&s->mainMuted) ? 0.0f : 1.0f;
    const float muteStep = 1.0f / (float)(0.005 * s->sampleRate);   // 5 ms, like the master mute
    float mg = s->mainGain;
    const float pol = mb_load_i32(&s->invert) ? -1.0f : 1.0f;
    const int ssOn = mb_load_i32(&s->subsonicOn);
    float dms = clampf(mb_load_f(&s->delayMs), 0.0f, 20.0f);
    uint32_t delay = (uint32_t)(dms * 0.001f * (float)s->sampleRate + 0.5f);
    if (delay >= MB_SUB_DELAY_MAX) delay = MB_SUB_DELAY_MAX - 1;
    const float coef = smoothing_coef(s->sampleRate, 0.010);
    const float mixStep = 1.0f / (float)(0.020 * s->sampleRate);
    float g = s->gain, mix = s->mainMix, peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0, pos = s->ringPos;

    for (uint32_t i = 0; i < frames; i++) {
        float l = mainL ? mainL[i] : 0.0f, r = mainR ? mainR[i] : 0.0f;
        // Sub: mono sum → subsonic → LR4 low-pass → EQ.
        float x = 0.5f * (l + r);
        if (am != auxTarget) {
            if (am < auxTarget) { am += mixStep; if (am > auxTarget) am = auxTarget; }
            else { am -= mixStep; if (am < auxTarget) am = auxTarget; }
        }
        if (am > 0.0f) {
            float a = auxIn ? auxIn[i] : 0.0f;
            x += (a - x) * am;
        }
        if (ssOn) { x = biquad_run(&s->ss[0], s->zSs[0], x); x = biquad_run(&s->ss[1], s->zSs[1], x); }
        x = biquad_run(&s->lp[0], s->zLp[0], x);
        x = biquad_run(&s->lp[1], s->zLp[1], x);
        x = biquad_run(&s->peq[0], s->zEq[0], x);
        x = biquad_run(&s->peq[1], s->zEq[1], x);
        // Delay (alignment) and polarity.
        s->ring[pos] = x;
        uint32_t rd = (pos + MB_SUB_DELAY_MAX - delay) & (MB_SUB_DELAY_MAX - 1);
        float y = s->ring[rd] * pol;
        pos = (pos + 1) & (MB_SUB_DELAY_MAX - 1);
        g += (gainTarget - g) * coef;
        y *= g;
        if (y > 1.0f) { y = 1.0f; clips++; } else if (y < -1.0f) { y = -1.0f; clips++; }
        if (subA) subA[i] = y;
        if (subB) subB[i] = y;
        float a = fabsf(y);
        if (a > peak) peak = a;
        sumSq += y * y;

        // Main: LR4 high-pass at the crossover (crossfaded in/out so toggling never clicks).
        if (mix < mixTarget) { mix += mixStep; if (mix > mixTarget) mix = mixTarget; }
        else if (mix > mixTarget) { mix -= mixStep; if (mix < mixTarget) mix = mixTarget; }
        if (mg < mainTarget) { mg += muteStep; if (mg > mainTarget) mg = mainTarget; }
        else if (mg > mainTarget) { mg -= muteStep; if (mg < mainTarget) mg = mainTarget; }
        if (mainL && mainR) {
            float hl = biquad_run(&s->hp[0], s->zHp[0][0], l); hl = biquad_run(&s->hp[1], s->zHp[0][1], hl);
            float hr = biquad_run(&s->hp[0], s->zHp[1][0], r); hr = biquad_run(&s->hp[1], s->zHp[1][1], hr);
            float ol = l + (hl - l) * mix, or_ = r + (hr - r) * mix;
            mainL[i] = ol * mg;
            mainR[i] = or_ * mg;
        }
    }
    s->ringPos = pos;
    s->gain = fabsf(g - gainTarget) < 1e-6f ? gainTarget : g;
    s->mainMix = mix;
    s->mainGain = mg;
    s->auxMix = am;
    meter_commit(&s->meter, peak, frames ? sumSq / (float)frames : 0.0f, clips, frames, s->sampleRate);
}

void mb_sub_set(MBSubStage *s, bool enabled, float crossoverHz, bool mainHighPass, bool subsonicOn, float subsonicHz,
                bool invert, float delayMs, float levelDb, bool muted) {
    mb_store_f(&s->crossoverHz, crossoverHz);
    mb_store_i32(&s->mainHighPass, mainHighPass ? 1 : 0);
    mb_store_i32(&s->subsonicOn, subsonicOn ? 1 : 0);
    mb_store_f(&s->subsonicHz, subsonicHz);
    mb_store_i32(&s->invert, invert ? 1 : 0);
    mb_store_f(&s->delayMs, delayMs);
    mb_store_f(&s->levelDb, levelDb);
    mb_store_i32(&s->muted, muted ? 1 : 0);
    mb_store_i32(&s->enabled, enabled ? 1 : 0);
}

void mb_sub_set_eq(MBSubStage *s, int32_t band, float freq, float gainDb, float q) {
    if (band < 0 || band > 1) return;
    mb_store_f(&s->eq[band].freq, freq);
    mb_store_f(&s->eq[band].gainDb, gainDb);
    mb_store_f(&s->eq[band].q, q);
}

void mb_sub_set_main_muted(MBSubStage *s, bool muted) { mb_store_i32(&s->mainMuted, muted ? 1 : 0); }
void mb_sub_set_aux(MBSubStage *s, bool aux) { mb_store_i32(&s->auxMode, aux ? 1 : 0); }

float mb_sub_peak(const MBSubStage *s) { return mb_load_f(&s->meter.peak); }
float mb_sub_rms(const MBSubStage *s) { return mb_load_f(&s->meter.rms); }
uint64_t mb_sub_clips(const MBSubStage *s) { return mb_load_u64(&s->meter.clips); }

// MARK: - Gain stage (FX return)

void mb_gain_init(MBGainStage *s) {
    memset(s, 0, sizeof(*s));
    s->levelDb = 0.0f;
    s->gain = 1.0f;
    s->sampleRate = 48000.0;
}

static inline float gain_target(const MBGainStage *s) {
    const float db = mb_load_f(&s->levelDb);
    return (mb_load_i32(&s->muted) || db <= -90.0f) ? 0.0f : db_to_lin(db);
}

bool mb_gain_allocate(MBGainStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    mb_inbuffer_free(&s->in);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->coef = smoothing_coef(s->sampleRate, 0.010);
    s->gain = gain_target(s);
    s->meter.meanSquare = 0;
    return mb_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void mb_gain_deallocate(MBGainStage *s) { mb_inbuffer_free(&s->in); }

AudioBufferList *mb_gain_prepare(MBGainStage *s, uint32_t frames) { return mb_inbuffer_prepare(&s->in, frames); }

void mb_gain_process(MBGainStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames) {
    route_output(&s->in, out, frames);
    const uint32_t inCh = in->mNumberBuffers, outCh = out->mNumberBuffers;
    if (inCh == 0 || outCh == 0) return;
    const float target = gain_target(s), coef = s->coef;
    float g = s->gain, peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0;
    for (uint32_t i = 0; i < frames; i++) {
        g += (target - g) * coef;
        for (uint32_t c = 0; c < outCh; c++) {
            const float *src = (const float *)in->mBuffers[c < inCh ? c : inCh - 1].mData;
            // All reads of frame i happen before its write, so in-place (out aliasing in) is safe.
            const float y = (src ? src[i] : 0.0f) * g;
            ((float *)out->mBuffers[c].mData)[i] = y;
            const float a = fabsf(y);
            if (a > peak) peak = a;
            if (a >= 1.0f) clips++;
            if (c == 0) sumSq += y * y;
        }
    }
    s->gain = fabsf(g - target) < 1e-6f ? target : g;
    meter_commit(&s->meter, peak, frames ? sumSq / (float)frames : 0.0f, clips, frames, s->sampleRate);
}

void mb_gain_set(MBGainStage *s, float levelDb, bool muted) {
    mb_store_f(&s->levelDb, levelDb);
    mb_store_i32(&s->muted, muted ? 1 : 0);
}

// MARK: - Reverb stage

void mb_reverb_stage_init(MBReverbStage *s) {
    memset(s, 0, sizeof(*s));
    s->sampleRate = 48000.0;
    s->reverb = mb_reverb_create();
}

void mb_reverb_stage_destroy(MBReverbStage *s) {
    mb_reverb_stage_deallocate(s);
    mb_reverb_destroy(s->reverb);
    s->reverb = NULL;
}

bool mb_reverb_stage_allocate(MBReverbStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    mb_reverb_stage_deallocate(s);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->wetStep = (float)(1.0 / (0.010 * s->sampleRate));
    s->wet = 0.0f;
    s->ran = 0;
    if (s->reverb) mb_reverb_reset(s->reverb, s->sampleRate);
    s->scratch = (float *)calloc(maxFrames ? maxFrames : 1, sizeof(float));
    if (!s->scratch) return false;
    return mb_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void mb_reverb_stage_deallocate(MBReverbStage *s) {
    mb_inbuffer_free(&s->in);
    free(s->scratch);
    s->scratch = NULL;
}

AudioBufferList *mb_reverb_stage_prepare(MBReverbStage *s, uint32_t frames) { return mb_inbuffer_prepare(&s->in, frames); }

void mb_reverb_stage_process(MBReverbStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames) {
    route_output(&s->in, out, frames);
    const uint32_t inCh = in->mNumberBuffers, outCh = out->mNumberBuffers;
    if (outCh == 0) return;
    for (uint32_t c = 2; c < outCh; c++)
        if (out->mBuffers[c].mData) memset(out->mBuffers[c].mData, 0, frames * sizeof(float));
    float *oL = (float *)out->mBuffers[0].mData;
    float *oR = outCh > 1 ? (float *)out->mBuffers[1].mData : s->scratch;
    if (!oL || !oR || (outCh == 1 && frames > s->in.capacity)) return;
    const float target = (mb_load_i32(&s->enabled) && s->reverb) ? 1.0f : 0.0f;
    if (s->wet == 0.0f && target == 0.0f) {
        memset(oL, 0, frames * sizeof(float));
        if (outCh > 1) memset(oR, 0, frames * sizeof(float));
        s->ran = 0;
        return;
    }
    if (s->wet == 0.0f) mb_reverb_clear(s->reverb);
    const float *iL = inCh > 0 ? (const float *)in->mBuffers[0].mData : NULL;
    const float *iR = inCh > 1 ? (const float *)in->mBuffers[1].mData : NULL;
    if (!iL) {
        memset(oL, 0, frames * sizeof(float));
        iL = oL;
        iR = NULL;
    }
    mb_reverb_process(s->reverb, iL, iR, oL, oR, frames);
    float w = s->wet;
    const float step = s->wetStep;
    for (uint32_t i = 0; i < frames; i++) {
        if (w < target) { w += step; if (w > target) w = target; }
        else if (w > target) { w -= step; if (w < target) w = target; }
        oL[i] *= w;
        oR[i] *= w;
    }
    s->wet = w;
    s->ran = 1;
}

void mb_reverb_stage_set_enabled(MBReverbStage *s, bool enabled) { mb_store_i32(&s->enabled, enabled ? 1 : 0); }
void mb_reverb_stage_set_params(MBReverbStage *s, const MBReverbParams *p) { if (s->reverb) mb_reverb_set_params(s->reverb, p); }
bool mb_reverb_stage_ran(const MBReverbStage *s) { return s->ran != 0; }

float mb_gain_peak(const MBGainStage *s) { return mb_load_f(&s->meter.peak); }
float mb_gain_rms(const MBGainStage *s) { return mb_load_f(&s->meter.rms); }
uint64_t mb_gain_clips(const MBGainStage *s) { return mb_load_u64(&s->meter.clips); }
