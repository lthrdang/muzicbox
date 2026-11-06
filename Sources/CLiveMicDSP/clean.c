#include "CLiveMicDSP.h"

#include <math.h>
#include <string.h>

// Butterworth 4th order = two biquads with these Qs.
static const double kButterQ[2] = {0.54119610, 1.30656296};

LMBiquadCoefs lm_biquad_highpass(double sampleRate, double freq, double q) {
    double w0 = 2.0 * M_PI * freq / sampleRate;
    double c = cos(w0), alpha = sin(w0) / (2.0 * q);
    double a0 = 1.0 + alpha;
    LMBiquadCoefs k;
    k.b0 = (float)(((1.0 + c) / 2.0) / a0);
    k.b1 = (float)(-(1.0 + c) / a0);
    k.b2 = k.b0;
    k.a1 = (float)((-2.0 * c) / a0);
    k.a2 = (float)((1.0 - alpha) / a0);
    return k;
}

void lm_clean_init(LMCleanStage *s) {
    memset(s, 0, sizeof(*s));
    s->hpfEnabled = 1;
    s->hpfFreq = 100.0f;
    s->gateEnabled = 0;
    s->gateThresholdDb = -55.0f;
    s->gateRangeDb = -30.0f;
    s->gateReleaseMs = 200.0f;
    s->sampleRate = 48000.0;
    s->gateGain = 1.0f;
    s->gateGainOut = 1.0f;
}

bool lm_clean_allocate(LMCleanStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    lm_clean_deallocate(s);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->channels = inChannels < LM_MAX_CHANNELS ? inChannels : LM_MAX_CHANNELS;
    s->cachedFreq = -1.0f;  // force coefficient computation
    memset(s->z1, 0, sizeof(s->z1));
    memset(s->z2, 0, sizeof(s->z2));
    s->env = 0.0f;
    s->gateGain = 1.0f;
    s->holdLeft = 0;
    s->gateOpenState = 1;
    return lm_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void lm_clean_deallocate(LMCleanStage *s) { lm_inbuffer_free(&s->in); }

AudioBufferList *lm_clean_prepare(LMCleanStage *s, uint32_t frames) { return lm_inbuffer_prepare(&s->in, frames); }

static void route(LMCleanStage *s, AudioBufferList *out, uint32_t frames) {
    for (uint32_t c = 0; c < out->mNumberBuffers; c++) {
        if (out->mBuffers[c].mData == NULL && c < s->in.storageChannels) {
            out->mBuffers[c].mData = s->in.storage + (size_t)c * s->in.capacity;
        }
        out->mBuffers[c].mDataByteSize = frames * sizeof(float);
    }
}

void lm_clean_process(LMCleanStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames) {
    route(s, out, frames);
    uint32_t inCh = in->mNumberBuffers, outCh = out->mNumberBuffers;
    if (inCh == 0 || outCh == 0) return;
    uint32_t nCh = outCh < LM_MAX_CHANNELS ? outCh : LM_MAX_CHANNELS;

    // --- High-pass: recompute coefficients only when the frequency changed (math only, RT-safe).
    int32_t hpfOn = lm_load_i32(&s->hpfEnabled);
    float freq = lm_load_f(&s->hpfFreq);
    if (freq < 20.0f) freq = 20.0f;
    if (freq > 0.45f * (float)s->sampleRate) freq = 0.45f * (float)s->sampleRate;
    if (freq != s->cachedFreq) {
        for (int k = 0; k < 2; k++) s->hpf[k] = lm_biquad_highpass(s->sampleRate, freq, kButterQ[k]);
        s->cachedFreq = freq;
    }
    if (hpfOn && !s->hpfWasEnabled) {
        memset(s->z1, 0, sizeof(s->z1));
        memset(s->z2, 0, sizeof(s->z2));
    }
    s->hpfWasEnabled = hpfOn;

    for (uint32_t c = 0; c < nCh; c++) {
        const float *src = (const float *)in->mBuffers[c < inCh ? c : inCh - 1].mData;
        float *dst = (float *)out->mBuffers[c].mData;
        if (!hpfOn) {
            if (dst != src) memcpy(dst, src, frames * sizeof(float));
            continue;
        }
        // Transposed direct form II, two sections in series.
        float z1a = s->z1[0][c], z2a = s->z2[0][c], z1b = s->z1[1][c], z2b = s->z2[1][c];
        const LMBiquadCoefs A = s->hpf[0], B = s->hpf[1];
        for (uint32_t i = 0; i < frames; i++) {
            float x = src[i];
            float y = A.b0 * x + z1a;
            z1a = A.b1 * x - A.a1 * y + z2a;
            z2a = A.b2 * x - A.a2 * y;
            float y2 = B.b0 * y + z1b;
            z1b = B.b1 * y - B.a1 * y2 + z2b;
            z2b = B.b2 * y - B.a2 * y2;
            dst[i] = y2;
        }
        s->z1[0][c] = z1a; s->z2[0][c] = z2a; s->z1[1][c] = z1b; s->z2[1][c] = z2b;
    }
    // Channels beyond our state limit (not expected) pass through.
    for (uint32_t c = nCh; c < outCh; c++) {
        const float *src = (const float *)in->mBuffers[c < inCh ? c : inCh - 1].mData;
        float *dst = (float *)out->mBuffers[c].mData;
        if (dst != src) memcpy(dst, src, frames * sizeof(float));
    }

    // --- Noise gate (applied in place on the output buffers).
    int32_t gateOn = lm_load_i32(&s->gateEnabled);
    const double sr = s->sampleRate;
    float g = s->gateGain;
    if (!gateOn) {
        // Fade back to unity quickly if the gate was just switched off.
        const float up = 1.0f - expf(-1.0f / (float)(0.005 * sr));
        for (uint32_t i = 0; i < frames && g < 0.9999f; i++) {
            g += (1.0f - g) * up;
            for (uint32_t c = 0; c < outCh; c++) ((float *)out->mBuffers[c].mData)[i] *= g;
        }
        s->gateGain = g < 0.9999f ? g : 1.0f;
        s->gateOpenState = 1;
        lm_store_i32(&s->gateOpen, 1);
        lm_store_f(&s->gateGainOut, s->gateGain);
        return;
    }

    float thr = powf(10.0f, lm_load_f(&s->gateThresholdDb) / 20.0f);
    float closeThr = thr * 0.63f;  // 4 dB hysteresis
    float floorGain = powf(10.0f, lm_load_f(&s->gateRangeDb) / 20.0f);
    float relMs = lm_load_f(&s->gateReleaseMs);
    if (relMs < 5.0f) relMs = 5.0f;
    const float envRelease = expf(-1.0f / (float)(0.050 * sr));        // detector decay 50 ms
    const float attackCoef = 1.0f - expf(-1.0f / (float)(0.001 * sr));  // open in ~1 ms
    const float releaseCoef = 1.0f - expf(-1.0f / (float)(relMs * 0.001 * sr));
    const uint32_t holdFrames = (uint32_t)(0.080 * sr);
    float env = s->env;
    int32_t open = s->gateOpenState;
    uint32_t hold = s->holdLeft;

    for (uint32_t i = 0; i < frames; i++) {
        float a = 0.0f;
        for (uint32_t c = 0; c < outCh; c++) {
            float v = fabsf(((float *)out->mBuffers[c].mData)[i]);
            if (v > a) a = v;
        }
        env = a > env ? a : env * envRelease;
        if (env >= thr) { open = 1; hold = holdFrames; }
        else if (open && env < closeThr) {
            if (hold > 0) hold--; else open = 0;
        }
        float target = open ? 1.0f : floorGain;
        g += (target - g) * (target > g ? attackCoef : releaseCoef);
        for (uint32_t c = 0; c < outCh; c++) ((float *)out->mBuffers[c].mData)[i] *= g;
    }
    s->env = env < 1e-9f ? 0.0f : env;
    s->gateGain = g;
    s->gateOpenState = open;
    s->holdLeft = hold;
    lm_store_i32(&s->gateOpen, open);
    lm_store_f(&s->gateGainOut, g);
}

void lm_clean_set_hpf(LMCleanStage *s, bool enabled, float freq) {
    lm_store_f(&s->hpfFreq, freq);
    lm_store_i32(&s->hpfEnabled, enabled ? 1 : 0);
}

void lm_clean_set_gate(LMCleanStage *s, bool enabled, float thresholdDb, float rangeDb, float releaseMs) {
    lm_store_f(&s->gateThresholdDb, thresholdDb);
    lm_store_f(&s->gateRangeDb, rangeDb);
    lm_store_f(&s->gateReleaseMs, releaseMs);
    lm_store_i32(&s->gateEnabled, enabled ? 1 : 0);
}

bool lm_clean_gate_open(const LMCleanStage *s) { return lm_load_i32(&s->gateOpen) != 0; }
float lm_clean_gate_gain(const LMCleanStage *s) { return lm_load_f(&s->gateGainOut); }
