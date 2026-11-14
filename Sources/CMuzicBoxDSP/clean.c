#include "CMuzicBoxDSP.h"

#include <math.h>
#include <string.h>

// Butterworth 4th order = two biquads with these Qs.
static const double kButterQ[2] = {0.54119610, 1.30656296};

MBBiquadCoefs mb_biquad_highpass(double sampleRate, double freq, double q) {
    double w0 = 2.0 * M_PI * freq / sampleRate;
    double c = cos(w0), alpha = sin(w0) / (2.0 * q);
    double a0 = 1.0 + alpha;
    MBBiquadCoefs k;
    k.b0 = (float)(((1.0 + c) / 2.0) / a0);
    k.b1 = (float)(-(1.0 + c) / a0);
    k.b2 = k.b0;
    k.a1 = (float)((-2.0 * c) / a0);
    k.a2 = (float)((1.0 - alpha) / a0);
    return k;
}

void mb_clean_init(MBCleanStage *s) {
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
    s->preEnabled = 0;
    s->preAmount = 0.4f;
    s->preMix = 1.0f;
}

bool mb_clean_allocate(MBCleanStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    mb_clean_deallocate(s);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->channels = inChannels < MB_MAX_CHANNELS ? inChannels : MB_MAX_CHANNELS;
    s->cachedFreq = -1.0f;  // force coefficient computation
    memset(s->z1, 0, sizeof(s->z1));
    memset(s->z2, 0, sizeof(s->z2));
    s->env = 0.0f;
    s->gateGain = 1.0f;
    s->holdLeft = 0;
    s->gateOpenState = 1;
    s->preEnvDb = 0.0f;
    s->preMix = mb_load_i32(&s->preEnabled) ? 0.0f : 1.0f;
    {
        float t, r, w, m;
        mb_precomp_curve(mb_load_f(&s->preAmount), &t, &r, &w, &m);
        s->preGainDb = m + mb_load_f(&s->preOutputDb);
    }
    return mb_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void mb_clean_deallocate(MBCleanStage *s) { mb_inbuffer_free(&s->in); }

AudioBufferList *mb_clean_prepare(MBCleanStage *s, uint32_t frames) { return mb_inbuffer_prepare(&s->in, frames); }

static void route(MBCleanStage *s, AudioBufferList *out, uint32_t frames) {
    for (uint32_t c = 0; c < out->mNumberBuffers; c++) {
        if (out->mBuffers[c].mData == NULL && c < s->in.storageChannels) {
            out->mBuffers[c].mData = s->in.storage + (size_t)c * s->in.capacity;
        }
        out->mBuffers[c].mDataByteSize = frames * sizeof(float);
    }
}

static void precomp_process(MBCleanStage *s, AudioBufferList *out, uint32_t frames);
static void hpf_gate_process(MBCleanStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames);

void mb_clean_process(MBCleanStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames) {
    route(s, out, frames);
    if (in->mNumberBuffers == 0 || out->mNumberBuffers == 0) return;
    hpf_gate_process(s, in, out, frames);
    precomp_process(s, out, frames);
}

static void hpf_gate_process(MBCleanStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames) {
    uint32_t inCh = in->mNumberBuffers, outCh = out->mNumberBuffers;
    uint32_t nCh = outCh < MB_MAX_CHANNELS ? outCh : MB_MAX_CHANNELS;

    // --- High-pass: recompute coefficients only when the frequency changed (math only, RT-safe).
    int32_t hpfOn = mb_load_i32(&s->hpfEnabled);
    float freq = mb_load_f(&s->hpfFreq);
    if (freq < 20.0f) freq = 20.0f;
    if (freq > 0.45f * (float)s->sampleRate) freq = 0.45f * (float)s->sampleRate;
    if (freq != s->cachedFreq) {
        for (int k = 0; k < 2; k++) s->hpf[k] = mb_biquad_highpass(s->sampleRate, freq, kButterQ[k]);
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
        const MBBiquadCoefs A = s->hpf[0], B = s->hpf[1];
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
    int32_t gateOn = mb_load_i32(&s->gateEnabled);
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
        mb_store_i32(&s->gateOpen, 1);
        mb_store_f(&s->gateGainOut, s->gateGain);
        return;
    }

    float thr = powf(10.0f, mb_load_f(&s->gateThresholdDb) / 20.0f);
    float closeThr = thr * 0.63f;  // 4 dB hysteresis
    float floorGain = powf(10.0f, mb_load_f(&s->gateRangeDb) / 20.0f);
    float relMs = mb_load_f(&s->gateReleaseMs);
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
    mb_store_i32(&s->gateOpen, open);
    mb_store_f(&s->gateGainOut, g);
}

// --- Preamp compressor (in place, after the gate).

void mb_precomp_curve(float amount, float *thresholdDb, float *ratio, float *kneeDb, float *makeupDb) {
    if (amount < 0.0f) amount = 0.0f;
    if (amount > 1.0f) amount = 1.0f;
    *thresholdDb = -6.0f - 30.0f * amount;   // −6 … −36 dBFS
    *ratio = 1.5f + 6.5f * amount * amount;  // 1.5:1 … 8:1
    *kneeDb = 12.0f;
    // Auto make-up: give back ~60 % of the reduction a −12 dBFS voice would get.
    *makeupDb = -0.6f * mb_comp_gain_db(-12.0f, *thresholdDb, *ratio, *kneeDb);
}

static void precomp_process(MBCleanStage *s, AudioBufferList *out, uint32_t frames) {
    const float bypassTarget = mb_load_i32(&s->preEnabled) ? 0.0f : 1.0f;
    float mix = s->preMix;
    if (mix >= 1.0f && bypassTarget >= 1.0f) {
        s->preEnvDb = 0.0f;
        mb_store_f(&s->preReductionDb, 0.0f);
        return;
    }
    uint32_t ch = out->mNumberBuffers;
    float t, r, w, makeup;
    mb_precomp_curve(mb_load_f(&s->preAmount), &t, &r, &w, &makeup);
    const float gainTarget = makeup + mb_load_f(&s->preOutputDb);
    const int32_t fast = mb_load_i32(&s->preFast);
    const float sr = (float)s->sampleRate;
    const float aCoef = 1.0f - expf(-1.0f / ((fast ? 1.0f : 10.0f) * 0.001f * sr));
    const float relFast = 1.0f - expf(-1.0f / (60.0f * 0.001f * sr));
    const float bypassStep = 1.0f / (0.010f * sr);
    const float gainCoef = 1.0f - expf(-1.0f / (0.020f * sr));  // make-up/trim glide
    float env = s->preEnvDb, gdb = s->preGainDb, minGr = 0.0f;

    for (uint32_t i = 0; i < frames; i++) {
        float peak = 0.0f;
        for (uint32_t c = 0; c < ch; c++) {
            float v = fabsf(((float *)out->mBuffers[c].mData)[i]);
            if (v > peak) peak = v;
        }
        float target = mb_comp_gain_db(20.0f * log10f(peak + 1e-9f), t, r, w);
        float coef;
        if (target < env) coef = aCoef;
        else if (fast) coef = relFast;
        else {
            // Opto: 80 ms near unity, slower the deeper the reduction (up to ~1 s).
            float relMs = 80.0f - 60.0f * env;  // env ≤ 0
            if (relMs > 1000.0f) relMs = 1000.0f;
            coef = 1.0f / (relMs * 0.001f * sr);  // first-order approx, cheap
        }
        env += (target - env) * coef;
        if (env < minGr) minGr = env;
        gdb += (gainTarget - gdb) * gainCoef;
        float g = powf(10.0f, (env + gdb) / 20.0f);
        if (mix < bypassTarget) { mix += bypassStep; if (mix > bypassTarget) mix = bypassTarget; }
        else if (mix > bypassTarget) { mix -= bypassStep; if (mix < bypassTarget) mix = bypassTarget; }
        float gain = g + (1.0f - g) * mix;
        for (uint32_t c = 0; c < ch; c++) ((float *)out->mBuffers[c].mData)[i] *= gain;
    }
    s->preEnvDb = env > -1e-6f ? 0.0f : env;
    s->preGainDb = gdb;
    s->preMix = mix;
    mb_store_f(&s->preReductionDb, mix >= 1.0f ? 0.0f : minGr);
}

void mb_clean_set_precomp(MBCleanStage *s, bool enabled, float amount, bool fast, float outputDb) {
    mb_store_f(&s->preAmount, amount);
    mb_store_i32(&s->preFast, fast ? 1 : 0);
    mb_store_f(&s->preOutputDb, outputDb);
    mb_store_i32(&s->preEnabled, enabled ? 1 : 0);
}

float mb_clean_precomp_reduction_db(const MBCleanStage *s) { return mb_load_f(&s->preReductionDb); }

void mb_clean_set_hpf(MBCleanStage *s, bool enabled, float freq) {
    mb_store_f(&s->hpfFreq, freq);
    mb_store_i32(&s->hpfEnabled, enabled ? 1 : 0);
}

void mb_clean_set_gate(MBCleanStage *s, bool enabled, float thresholdDb, float rangeDb, float releaseMs) {
    mb_store_f(&s->gateThresholdDb, thresholdDb);
    mb_store_f(&s->gateRangeDb, rangeDb);
    mb_store_f(&s->gateReleaseMs, releaseMs);
    mb_store_i32(&s->gateEnabled, enabled ? 1 : 0);
}

bool mb_clean_gate_open(const MBCleanStage *s) { return mb_load_i32(&s->gateOpen) != 0; }
float mb_clean_gate_gain(const MBCleanStage *s) { return mb_load_f(&s->gateGainOut); }
