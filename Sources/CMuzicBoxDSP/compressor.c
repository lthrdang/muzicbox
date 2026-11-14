#include "CMuzicBoxDSP.h"

#include <math.h>
#include <string.h>

void mb_comp_init(MBCompStage *s) {
    memset(s, 0, sizeof(*s));
    s->enabled = 1;
    s->thresholdDb = -24.0f;
    s->ratio = 3.0f;
    s->kneeDb = 6.0f;
    s->attackMs = 8.0f;
    s->releaseMs = 150.0f;
    s->makeupDb = 3.0f;
    s->faderGain = 1.0f;
    s->faderCur = 1.0f;
    s->sampleRate = 48000.0;
}

bool mb_comp_allocate(MBCompStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    mb_inbuffer_free(&s->in);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->envDb = 0.0f;
    s->faderCur = mb_load_f(&s->faderGain);
    s->bypassMix = mb_load_i32(&s->enabled) ? 0.0f : 1.0f;
    return mb_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void mb_comp_deallocate(MBCompStage *s) { mb_inbuffer_free(&s->in); }
AudioBufferList *mb_comp_prepare(MBCompStage *s, uint32_t frames) { return mb_inbuffer_prepare(&s->in, frames); }

float mb_comp_gain_db(float x, float t, float r, float w) {
    if (r < 1.0f) r = 1.0f;
    float slope = 1.0f / r - 1.0f;  // ≤ 0
    float over = x - t;
    if (w > 0.0f && 2.0f * fabsf(over) <= w) {
        float k = over + 0.5f * w;
        return slope * k * k / (2.0f * w);
    }
    return over > 0.0f ? slope * over : 0.0f;
}

void mb_comp_process(MBCompStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames) {
    uint32_t inCh = in->mNumberBuffers, outCh = out->mNumberBuffers;
    for (uint32_t c = 0; c < outCh; c++) {
        if (out->mBuffers[c].mData == NULL && c < s->in.storageChannels)
            out->mBuffers[c].mData = s->in.storage + (size_t)c * s->in.capacity;
        out->mBuffers[c].mDataByteSize = frames * sizeof(float);
    }
    if (inCh == 0 || outCh == 0) return;

    const float t = mb_load_f(&s->thresholdDb), r = mb_load_f(&s->ratio), w = mb_load_f(&s->kneeDb);
    float attackMs = mb_load_f(&s->attackMs), releaseMs = mb_load_f(&s->releaseMs);
    if (attackMs < 0.1f) attackMs = 0.1f;
    if (releaseMs < 1.0f) releaseMs = 1.0f;
    const float sr = (float)s->sampleRate;
    const float aCoef = 1.0f - expf(-1.0f / (attackMs * 0.001f * sr));
    const float rCoef = 1.0f - expf(-1.0f / (releaseMs * 0.001f * sr));
    const float makeup = mb_load_f(&s->makeupDb);
    const float bypassTarget = mb_load_i32(&s->enabled) ? 0.0f : 1.0f;
    const float bypassStep = 1.0f / (0.010f * sr);  // 10 ms crossfade
    float env = s->envDb, mix = s->bypassMix, minGr = 0.0f;
    const float faderTarget = mb_load_f(&s->faderGain);
    const float faderCoef = 1.0f - expf(-1.0f / (0.003f * sr));  // ~10 ms to settle
    float fader = s->faderCur;

    for (uint32_t i = 0; i < frames; i++) {
        float peak = 0.0f;
        for (uint32_t c = 0; c < inCh; c++) {
            float v = fabsf(((const float *)in->mBuffers[c].mData)[i]);
            if (v > peak) peak = v;
        }
        float levelDb = 20.0f * log10f(peak + 1e-9f);
        float target = mb_comp_gain_db(levelDb, t, r, w);
        // Gain reduction falls (more compression) at the attack rate, recovers at the release rate.
        env += (target - env) * (target < env ? aCoef : rCoef);
        if (env < minGr) minGr = env;
        float g = powf(10.0f, (env + makeup) / 20.0f);

        if (mix < bypassTarget) { mix += bypassStep; if (mix > bypassTarget) mix = bypassTarget; }
        else if (mix > bypassTarget) { mix -= bypassStep; if (mix < bypassTarget) mix = bypassTarget; }
        fader += (faderTarget - fader) * faderCoef;
        float gain = (g + (1.0f - g) * mix) * fader;

        for (uint32_t c = 0; c < outCh; c++) {
            const float *src = (const float *)in->mBuffers[c < inCh ? c : inCh - 1].mData;
            ((float *)out->mBuffers[c].mData)[i] = src[i] * gain;
        }
    }
    s->envDb = env > -1e-6f ? 0.0f : env;
    s->bypassMix = mix;
    s->faderCur = fabsf(fader - faderTarget) < 1e-6f ? faderTarget : fader;
    mb_store_f(&s->reductionDb, mix >= 1.0f ? 0.0f : minGr);
}

void mb_comp_set(MBCompStage *s, bool enabled, float thresholdDb, float ratio, float kneeDb,
                 float attackMs, float releaseMs, float makeupDb) {
    mb_store_f(&s->thresholdDb, thresholdDb);
    mb_store_f(&s->ratio, ratio);
    mb_store_f(&s->kneeDb, kneeDb);
    mb_store_f(&s->attackMs, attackMs);
    mb_store_f(&s->releaseMs, releaseMs);
    mb_store_f(&s->makeupDb, makeupDb);
    mb_store_i32(&s->enabled, enabled ? 1 : 0);
}

float mb_comp_reduction_db(const MBCompStage *s) { return mb_load_f(&s->reductionDb); }

void mb_comp_set_fader(MBCompStage *s, float faderDb, bool muted) {
    float g = (muted || faderDb <= -90.0f) ? 0.0f : powf(10.0f, faderDb / 20.0f);
    mb_store_f(&s->faderGain, g);
}
