#include "CMuzicBoxDSP.h"

#include <math.h>
#include <string.h>

MBBiquadCoefs mb_biquad_peaking(double sampleRate, double freq, double q, double gainDb) {
    double A = pow(10.0, gainDb / 40.0);
    double w0 = 2.0 * M_PI * freq / sampleRate;
    double c = cos(w0), alpha = sin(w0) / (2.0 * q);
    double a0 = 1.0 + alpha / A;
    MBBiquadCoefs k;
    k.b0 = (float)((1.0 + alpha * A) / a0);
    k.b1 = (float)((-2.0 * c) / a0);
    k.b2 = (float)((1.0 - alpha * A) / a0);
    k.a1 = (float)((-2.0 * c) / a0);
    k.a2 = (float)((1.0 - alpha / A) / a0);
    return k;
}

void mb_fs_init(MBFSStage *s) {
    memset(s, 0, sizeof(*s));
    s->enabled = 1;
    s->sampleRate = 48000.0;
    for (int i = 0; i < MB_FS_SLOTS; i++) { s->slots[i].q = 30.0f; s->q[i] = 30.0f; }
}

bool mb_fs_allocate(MBFSStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    mb_inbuffer_free(&s->in);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    for (int i = 0; i < MB_FS_SLOTS; i++) {
        s->seenAssignment[i] = -1;  // pick up whatever the control side already assigned
        s->currentDb[i] = 0.0f;
        s->coefDb[i] = 1.0f;        // impossible value → forces coefficient computation
    }
    memset(s->z1, 0, sizeof(s->z1));
    memset(s->z2, 0, sizeof(s->z2));
    return mb_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void mb_fs_deallocate(MBFSStage *s) { mb_inbuffer_free(&s->in); }
AudioBufferList *mb_fs_prepare(MBFSStage *s, uint32_t frames) { return mb_inbuffer_prepare(&s->in, frames); }

void mb_fs_process(MBFSStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames) {
    uint32_t inCh = in->mNumberBuffers, outCh = out->mNumberBuffers;
    for (uint32_t c = 0; c < outCh; c++) {
        if (out->mBuffers[c].mData == NULL && c < s->in.storageChannels)
            out->mBuffers[c].mData = s->in.storage + (size_t)c * s->in.capacity;
        out->mBuffers[c].mDataByteSize = frames * sizeof(float);
    }
    if (inCh == 0 || outCh == 0) return;

    // 1. Analysis tap: the stage's input, channel 0 (the chain carries the same mono signal on both).
    const float *tap = (const float *)in->mBuffers[0].mData;
    uint64_t wp = s->writePos;
    for (uint32_t i = 0; i < frames; i++) s->ring[(wp + i) & (MB_FS_RING - 1)] = tap[i];
    __atomic_store_n(&s->writePos, wp + frames, __ATOMIC_RELEASE);

    // 2. Pass-through copy (in place when the host lets us).
    for (uint32_t c = 0; c < outCh; c++) {
        const float *src = (const float *)in->mBuffers[c < inCh ? c : inCh - 1].mData;
        float *dst = (float *)out->mBuffers[c].mData;
        if (dst != src) memcpy(dst, src, frames * sizeof(float));
    }

    // 3. Notches. Depth ramps at 3 dB per 30 ms so each step is click-free.
    const bool enabled = mb_load_i32(&s->enabled) != 0;
    const float maxStep = 3.0f * (float)frames / (float)(0.030 * s->sampleRate);
    const uint32_t nCh = outCh < 2 ? outCh : 2;

    for (int k = 0; k < MB_FS_SLOTS; k++) {
        int32_t assignment = __atomic_load_n(&s->slots[k].assignment, __ATOMIC_ACQUIRE);
        if (assignment != s->seenAssignment[k]) {
            s->seenAssignment[k] = assignment;
            s->freq[k] = mb_load_f(&s->slots[k].freq);
            s->q[k] = mb_load_f(&s->slots[k].q);
            s->currentDb[k] = 0.0f;
            s->coefDb[k] = 1.0f;
            for (uint32_t c = 0; c < 2; c++) { s->z1[k][c] = 0; s->z2[k][c] = 0; }
        }
        float target = enabled ? mb_load_f(&s->slots[k].targetDb) : 0.0f;
        if (target > 0.0f) target = 0.0f;
        float cur = s->currentDb[k];
        if (cur < target) { cur += maxStep; if (cur > target) cur = target; }
        else if (cur > target) { cur -= maxStep; if (cur < target) cur = target; }
        s->currentDb[k] = cur;
        mb_store_f(&s->currentDbOut[k], cur);

        if (cur > -0.01f || s->freq[k] <= 0.0f) {
            // Inactive: keep state quiet so a later ramp starts clean.
            for (uint32_t c = 0; c < 2; c++) { s->z1[k][c] = 0; s->z2[k][c] = 0; }
            continue;
        }
        if (cur != s->coefDb[k]) {
            s->coefs[k] = mb_biquad_peaking(s->sampleRate, s->freq[k], s->q[k], cur);
            s->coefDb[k] = cur;
        }
        const MBBiquadCoefs K = s->coefs[k];
        for (uint32_t c = 0; c < nCh; c++) {
            float *x = (float *)out->mBuffers[c].mData;
            float z1 = s->z1[k][c], z2 = s->z2[k][c];
            for (uint32_t i = 0; i < frames; i++) {
                float v = x[i];
                float y = K.b0 * v + z1;
                z1 = K.b1 * v - K.a1 * y + z2;
                z2 = K.b2 * v - K.a2 * y;
                x[i] = y;
            }
            s->z1[k][c] = z1;
            s->z2[k][c] = z2;
        }
    }
}

void mb_fs_set_enabled(MBFSStage *s, bool enabled) { mb_store_i32(&s->enabled, enabled ? 1 : 0); }

void mb_fs_assign(MBFSStage *s, int32_t slot, float freq, float targetDb, float q) {
    if (slot < 0 || slot >= MB_FS_SLOTS) return;
    mb_store_f(&s->slots[slot].freq, freq);
    mb_store_f(&s->slots[slot].q, q);
    mb_store_f(&s->slots[slot].targetDb, targetDb);
    __atomic_fetch_add(&s->slots[slot].assignment, 1, __ATOMIC_RELEASE);
}

void mb_fs_set_target(MBFSStage *s, int32_t slot, float targetDb) {
    if (slot < 0 || slot >= MB_FS_SLOTS) return;
    mb_store_f(&s->slots[slot].targetDb, targetDb);
}

float mb_fs_current_db(const MBFSStage *s, int32_t slot) {
    if (slot < 0 || slot >= MB_FS_SLOTS) return 0.0f;
    return mb_load_f(&s->currentDbOut[slot]);
}

uint64_t mb_fs_write_pos(const MBFSStage *s) { return __atomic_load_n(&s->writePos, __ATOMIC_ACQUIRE); }

void mb_fs_read(const MBFSStage *s, uint64_t from, float *dst, uint32_t count) {
    for (uint32_t i = 0; i < count; i++) dst[i] = s->ring[(from + i) & (MB_FS_RING - 1)];
}
