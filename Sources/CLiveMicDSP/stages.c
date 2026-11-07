#include "CLiveMicDSP.h"

#include <math.h>
#include <mach/mach_time.h>
#include <stdlib.h>
#include <string.h>

// MARK: - Time

uint64_t lm_now(void) { return mach_absolute_time(); }

double lm_ticks_to_seconds(void) {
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

bool lm_inbuffer_alloc(LMInBuffer *b, uint32_t inChannels, uint32_t outChannels, uint32_t capacity) {
    memset(b, 0, sizeof(*b));
    if (inChannels == 0 || inChannels > LM_MAX_CHANNELS || outChannels > LM_MAX_CHANNELS || capacity == 0) return false;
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

void lm_inbuffer_free(LMInBuffer *b) {
    free(b->abl);
    free(b->storage);
    memset(b, 0, sizeof(*b));
}

AudioBufferList *lm_inbuffer_prepare(LMInBuffer *b, uint32_t frames) {
    if (!b->abl || frames > b->capacity) return NULL;
    for (uint32_t c = 0; c < b->channels; c++) {
        b->abl->mBuffers[c].mNumberChannels = 1;
        b->abl->mBuffers[c].mDataByteSize = frames * sizeof(float);
        b->abl->mBuffers[c].mData = b->storage + (size_t)c * b->capacity;
    }
    return b->abl;
}

/// Host may hand us output buffers with NULL mData ("render in place"): point them at our storage.
static void route_output(LMInBuffer *b, AudioBufferList *out, uint32_t frames) {
    uint32_t n = out->mNumberBuffers;
    for (uint32_t c = 0; c < n; c++) {
        if (out->mBuffers[c].mData == NULL && c < b->storageChannels) {
            out->mBuffers[c].mData = b->storage + (size_t)c * b->capacity;
        }
        out->mBuffers[c].mDataByteSize = frames * sizeof(float);
    }
}

// MARK: - Meter

static inline void meter_commit(LMMeter *m, float blockPeak, float blockMeanSquare, uint32_t clips,
                                uint32_t frames, double sampleRate) {
    // ~300 ms decay for both peak and RMS.
    float decay = expf(-(float)frames / (float)(0.3 * sampleRate));
    float peak = lm_load_f(&m->peak) * decay;
    if (blockPeak > peak) peak = blockPeak;
    if (peak < 1e-9f) peak = 0.0f;
    m->meanSquare += (1.0f - decay) * (blockMeanSquare - m->meanSquare);
    if (m->meanSquare < 1e-18f) m->meanSquare = 0.0f;
    lm_store_f(&m->peak, peak);
    lm_store_f(&m->rms, sqrtf(m->meanSquare));
    if (clips) lm_add_u64(&m->clips, clips);
}

// MARK: - Input stage

void lm_input_init(LMInputStage *s) {
    memset(s, 0, sizeof(*s));
    s->gainDb = 0.0f;
    s->gain = 1.0f;
    s->channelMode = LMChannelLeft;
    s->sampleRate = 48000.0;
}

bool lm_input_allocate(LMInputStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    lm_inbuffer_free(&s->in);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->gainCoef = smoothing_coef(s->sampleRate, 0.010);
    s->gain = db_to_lin(lm_load_f(&s->gainDb));
    s->hasExpected = 0;
    s->meter.meanSquare = 0;
    return lm_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void lm_input_deallocate(LMInputStage *s) { lm_inbuffer_free(&s->in); }

void lm_input_process(LMInputStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames,
                      const AudioTimeStamp *ts) {
    lm_add_u64(&s->cycles, 1);

    // Timeline continuity: the HAL's sample time must advance by exactly `frames` each cycle.
    if (ts && (ts->mFlags & kAudioTimeStampSampleTimeValid)) {
        if (s->hasExpected && fabs(ts->mSampleTime - s->expectedSampleTime) > 0.5) {
            lm_add_u64(&s->discontinuities, 1);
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
    int32_t mode = lm_load_i32(&s->channelMode);
    float target = db_to_lin(lm_load_f(&s->gainDb));
    float g = s->gain;
    const float coef = s->gainCoef;

    float peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0;

    for (uint32_t i = 0; i < frames; i++) {
        float l = left[i], r = right[i];
        float x = mode == LMChannelRight ? r : (mode == LMChannelMix ? 0.5f * (l + r) : l);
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

AudioBufferList *lm_input_prepare(LMInputStage *s, uint32_t frames) { return lm_inbuffer_prepare(&s->in, frames); }
AudioBufferList *lm_output_prepare(LMOutputStage *s, uint32_t frames) { return lm_inbuffer_prepare(&s->in, frames); }
void lm_input_set_gain_db(LMInputStage *s, float db) { lm_store_f(&s->gainDb, db); }
void lm_input_set_channel_mode(LMInputStage *s, int32_t mode) { lm_store_i32(&s->channelMode, mode); }
float lm_input_peak(const LMInputStage *s) { return lm_load_f(&s->meter.peak); }
float lm_input_rms(const LMInputStage *s) { return lm_load_f(&s->meter.rms); }
uint64_t lm_input_clips(const LMInputStage *s) { return lm_load_u64(&s->meter.clips); }
uint64_t lm_input_discontinuities(const LMInputStage *s) { return lm_load_u64(&s->discontinuities); }
uint64_t lm_input_cycles(const LMInputStage *s) { return lm_load_u64(&s->cycles); }

// MARK: - Output stage

void lm_output_init(LMOutputStage *s) {
    memset(s, 0, sizeof(*s));
    s->volumeDb = -30.0f;
    s->muted = 1;          // always start muted
    s->muteGain = 0.0f;
    s->volume = db_to_lin(s->volumeDb);
    s->sampleRate = 48000.0;
    s->secondsPerTick = lm_ticks_to_seconds();
}

bool lm_output_allocate(LMOutputStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    lm_inbuffer_free(&s->in);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->volumeCoef = smoothing_coef(s->sampleRate, 0.030);
    s->muteStep = (float)(1.0 / (0.005 * s->sampleRate));  // 5 ms fade: fast but click-free
    s->volume = db_to_lin(lm_load_f(&s->volumeDb));
    s->muteGain = lm_load_i32(&s->muted) ? 0.0f : 1.0f;
    s->meter.meanSquare = 0;
    return lm_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void lm_output_deallocate(LMOutputStage *s) { lm_inbuffer_free(&s->in); }

void lm_output_process(LMOutputStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames,
                       uint64_t startTicks) {
    route_output(&s->in, out, frames);
    uint32_t inCh = in->mNumberBuffers;
    uint32_t outCh = out->mNumberBuffers;
    if (inCh == 0 || outCh == 0) return;

    float target = db_to_lin(lm_load_f(&s->volumeDb));
    float muteTarget = lm_load_i32(&s->muted) ? 0.0f : 1.0f;
    const float coef = s->volumeCoef, step = s->muteStep;
    float peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0;

    // Gains are computed once per frame and applied to every channel.
    float v = s->volume, m = s->muteGain;
    for (uint32_t i = 0; i < frames; i++) {
        v += (target - v) * coef;
        if (m < muteTarget) { m += step; if (m > muteTarget) m = muteTarget; }
        else if (m > muteTarget) { m -= step; if (m < muteTarget) m = muteTarget; }
        float g = v * m;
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
    meter_commit(&s->meter, peak, frames ? sumSq / (float)frames : 0.0f, clips, frames, s->sampleRate);

    // CPU load of the whole upstream chain for this cycle.
    double elapsed = (double)(lm_now() - startTicks) * s->secondsPerTick;
    double budget = (double)frames / s->sampleRate;
    float load = budget > 0 ? (float)(elapsed / budget) : 0.0f;
    if (load > 1.0f) lm_add_u64(&s->overBudget, 1);
    float avg = lm_load_f(&s->cpuLoad);
    lm_store_f(&s->cpuLoad, avg + 0.05f * (load - avg));
    float pk = lm_load_f(&s->cpuPeak) * 0.995f;
    lm_store_f(&s->cpuPeak, load > pk ? load : pk);
}

void lm_output_set_volume_db(LMOutputStage *s, float db) { lm_store_f(&s->volumeDb, db); }
void lm_output_set_muted(LMOutputStage *s, bool muted) { lm_store_i32(&s->muted, muted ? 1 : 0); }
float lm_output_peak(const LMOutputStage *s) { return lm_load_f(&s->meter.peak); }
float lm_output_rms(const LMOutputStage *s) { return lm_load_f(&s->meter.rms); }
uint64_t lm_output_clips(const LMOutputStage *s) { return lm_load_u64(&s->meter.clips); }
float lm_output_cpu_load(const LMOutputStage *s) { return lm_load_f(&s->cpuLoad); }
float lm_output_cpu_peak(const LMOutputStage *s) { return lm_load_f(&s->cpuPeak); }
uint64_t lm_output_over_budget(const LMOutputStage *s) { return lm_load_u64(&s->overBudget); }

// MARK: - App channel

void lm_app_init(LMAppStage *s) {
    memset(s, 0, sizeof(*s));
    s->faderDb = 0.0f;
    s->sampleRate = 48000.0;
    s->trim = s->fader = 1.0f;
}

bool lm_app_allocate(LMAppStage *s, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    lm_inbuffer_free(&s->out);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->coef = smoothing_coef(s->sampleRate, 0.010);
    s->trim = db_to_lin(lm_load_f(&s->trimDb));
    float f = lm_load_f(&s->faderDb);
    s->fader = (lm_load_i32(&s->muted) || f <= -90.0f) ? 0.0f : db_to_lin(f);
    s->meter.meanSquare = 0;
    return lm_inbuffer_alloc(&s->out, outChannels, outChannels, maxFrames);
}

void lm_app_deallocate(LMAppStage *s) { lm_inbuffer_free(&s->out); }

void lm_app_set_source(LMAppStage *s, const AudioBufferList *source) { s->source = source; }

void lm_app_process(LMAppStage *s, AudioBufferList *out, uint32_t frames) {
    route_output(&s->out, out, frames);
    uint32_t outCh = out->mNumberBuffers;
    if (outCh == 0) return;
    const AudioBufferList *src = s->source;
    uint32_t srcCh = src ? src->mNumberBuffers : 0;

    const float trimTarget = db_to_lin(lm_load_f(&s->trimDb));
    const float fdb = lm_load_f(&s->faderDb);
    const float faderTarget = (lm_load_i32(&s->muted) || fdb <= -90.0f) ? 0.0f : db_to_lin(fdb);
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

void lm_app_set(LMAppStage *s, float trimDb, float faderDb, bool muted) {
    lm_store_f(&s->trimDb, trimDb);
    lm_store_f(&s->faderDb, faderDb);
    lm_store_i32(&s->muted, muted ? 1 : 0);
}

float lm_app_peak(const LMAppStage *s) { return lm_load_f(&s->meter.peak); }
float lm_app_rms(const LMAppStage *s) { return lm_load_f(&s->meter.rms); }
uint64_t lm_app_clips(const LMAppStage *s) { return lm_load_u64(&s->meter.clips); }
