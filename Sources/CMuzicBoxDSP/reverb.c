#include "CMuzicBoxDSP.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#define LINES MB_REVERB_LINES
#define SUB 32
#define ER_TAPS 8
#define LINE_CAP 16384
#define LINE_MASK (LINE_CAP - 1)
#define PD_CAP 65536
#define PD_MASK (PD_CAP - 1)
#define LN1000 6.9077553f
#define TWO_PI 6.2831853f

static const float kBaseMs[LINES] = {31.3f, 37.7f, 41.9f, 47.3f, 53.9f, 61.1f, 67.7f, 79.3f};
static const float kModHz[LINES] = {0.27f, 0.36f, 0.43f, 0.51f, 0.59f, 0.68f, 0.79f, 0.93f};
static const float kInSign[LINES] = {1, 1, -1, -1, 1, -1, -1, 1};
static const float kOutL[LINES] = {1, 1, 1, 1, -1, -1, -1, -1};
static const float kOutR[LINES] = {1, -1, 1, -1, 1, -1, 1, -1};
static const float kErMs[ER_TAPS] = {4.3f, 7.9f, 11.7f, 15.1f, 19.3f, 23.9f, 29.1f, 35.7f};
static const float kErGain[ER_TAPS] = {0.42f, -0.36f, 0.31f, -0.27f, 0.23f, -0.2f, 0.16f, -0.13f};

static const float kInGain = 0.5f;
static const float kOutGain = 0.3f;
static const float kNorm = 0.35355339f;      // 1/√8: orthonormal Hadamard
static const float kAntiDenormal = 1e-18f;   // constant offset in every loop keeps the network out of subnormals
static const float kModMaxSeconds = 0.0004f;

struct MBReverb {
    MBReverbParams p;
    double rate;
    float *mem;
    size_t memBytes;
    float *line[LINES];
    float *pd[2];
    uint32_t w;
    float kFast, kSize;
    float erSamples[ER_TAPS];
    float sizeForTargets;
    float target[LINES];
    float len[LINES];
    float pre, erScale, logDecay, damping, logLow, logHigh, width, early, modDepth;
    float lowHz, highHz;
    MBBiquadCoefs hp, lp;
    float zh[2][2], zl[2][2];
    float damp[LINES];
    float g[LINES], a[LINES];
    float phase[LINES], mod[LINES];
    int32_t clearRequested;
    uint64_t faults;
};

// The empty asm hides the bits from -ffast-math, which would otherwise fold these tests to "finite".
static inline uint32_t float_bits(float v) {
    uint32_t b;
    memcpy(&b, &v, sizeof b);
    __asm__ volatile("" : "+r"(b));
    return b;
}

static inline bool is_finite_f(float v) { return (float_bits(v) & 0x7f800000u) != 0x7f800000u; }

static inline bool is_subnormal_f(float v) {
    uint32_t b = float_bits(v);
    return (b & 0x7f800000u) == 0 && (b & 0x007fffffu) != 0;
}

static inline float sanitize(float x) {
    if (!is_finite_f(x)) return 0.0f;
    if (fabsf(x) < 1e-20f) return 0.0f;
    return x > 64.0f ? 64.0f : (x < -64.0f ? -64.0f : x);
}

static inline float clamp_param(float v, float lo, float hi, float fallback) {
    if (!is_finite_f(v)) return fallback;
    return v < lo ? lo : (v > hi ? hi : v);
}

static inline float glide(float cur, float target, float k, float eps, float maxStep) {
    float step = k * (target - cur);
    if (step > maxStep) step = maxStep;
    if (step < -maxStep) step = -maxStep;
    float next = cur + step;
    return fabsf(target - next) <= eps ? target : next;
}

static inline float read_frac(const float *buf, uint32_t mask, uint32_t w, float delay) {
    uint32_t di = (uint32_t)delay;
    float f = delay - (float)di;
    float a = buf[(w - di) & mask];
    float b = buf[(w - di - 1) & mask];
    return a + f * (b - a);
}

static inline float biquad(const MBBiquadCoefs *k, float *z, float x) {
    float y = k->b0 * x + z[0];
    float z0 = k->b1 * x - k->a1 * y + z[1];
    float z1 = k->b2 * x - k->a2 * y;
    z[0] = fabsf(z0) < 1e-20f ? 0.0f : z0;
    z[1] = fabsf(z1) < 1e-20f ? 0.0f : z1;
    return y;
}

static inline void hadamard8(float *x) {
    for (int h = 1; h < LINES; h <<= 1) {
        for (int i = 0; i < LINES; i += h << 1) {
            for (int j = i; j < i + h; j++) {
                float a = x[j], b = x[j + h];
                x[j] = a + b;
                x[j + h] = a - b;
            }
        }
    }
}

static bool is_prime(uint32_t n) {
    if (n < 2) return false;
    if (n % 2 == 0) return n == 2;
    for (uint32_t d = 3; d * d <= n; d += 2) {
        if (n % d == 0) return false;
    }
    return true;
}

static void compute_targets(MBReverb *r, float size) {
    float scale = 0.15f + 0.85f * size;
    uint32_t prev = 1;
    for (int j = 0; j < LINES; j++) {
        uint32_t n = (uint32_t)lrintf(kBaseMs[j] * scale * (float)r->rate / 1000.0f);
        if (n <= prev) n = prev + 1;
        while (!is_prime(n)) n++;
        r->target[j] = (float)n;
        prev = n;
    }
    r->sizeForTargets = size;
}

static float max_highcut(const MBReverb *r) {
    float hi = 0.45f * (float)r->rate;
    return hi < MB_REVERB_HIGHCUT_MAX ? hi : MB_REVERB_HIGHCUT_MAX;
}

static void update_filters(MBReverb *r) {
    float lo = expf(r->logLow);
    float hi = expf(r->logHigh);
    float top = max_highcut(r);
    if (hi > top) hi = top;
    if (lo != r->lowHz) {
        r->hp = mb_biquad_highpass(r->rate, lo, 0.70710678);
        r->lowHz = lo;
    }
    if (hi != r->highHz) {
        r->lp = mb_biquad_lowpass(r->rate, hi, 0.70710678);
        r->highHz = hi;
    }
}

// Damping is set at 8 kHz (0.4 × rate below 20 kHz) rather than at Nyquist, so it barely depends on the rate.
static void loop_coefs(const MBReverb *r, const float *len, float t60, float damping, float *g, float *a) {
    float rate = (float)r->rate;
    float fRef = 0.4f * rate < 8000.0f ? 0.4f * rate : 8000.0f;
    float c = cosf(TWO_PI * fRef / rate);
    float lossHf = 1.0f / (t60 * (1.0f - 0.9f * damping)) - 1.0f / t60;
    for (int j = 0; j < LINES; j++) {
        float seconds = len[j] / rate;
        g[j] = expf(-LN1000 * seconds / t60) * kNorm;
        float ratio = expf(-LN1000 * seconds * lossHf);
        float r2 = ratio * ratio;
        float qa = 1.0f - r2, qb = 1.0f - r2 * c;
        float disc = qb * qb - qa * qa;
        float aj = qa / (qb + sqrtf(disc > 0.0f ? disc : 0.0f));
        a[j] = aj < 0.9f ? aj : 0.9f;
    }
}

static void clear_audio_state(MBReverb *r) {
    memset(r->mem, 0, r->memBytes);
    memset(r->zh, 0, sizeof(r->zh));
    memset(r->zl, 0, sizeof(r->zl));
    memset(r->damp, 0, sizeof(r->damp));
}

MBReverbParams mb_reverb_default_params(void) {
    MBReverbParams p = {10.0f, 0.5f, 1.8f, 0.4f, 80.0f, 12000.0f, 1.0f, 0.4f, 0.3f};
    return p;
}

MBReverb *mb_reverb_create(void) {
    MBReverb *r = (MBReverb *)calloc(1, sizeof(MBReverb));
    if (!r) return NULL;
    size_t floats = (size_t)LINES * LINE_CAP + 2 * (size_t)PD_CAP;
    r->memBytes = floats * sizeof(float);
    r->mem = (float *)calloc(floats, sizeof(float));
    if (!r->mem) {
        free(r);
        return NULL;
    }
    volatile char *touch = (volatile char *)r->mem;
    for (size_t i = 0; i < r->memBytes; i += 4096) touch[i] = 0;
    (void)mlock(r->mem, r->memBytes);
    for (int j = 0; j < LINES; j++) r->line[j] = r->mem + (size_t)j * LINE_CAP;
    r->pd[0] = r->mem + (size_t)LINES * LINE_CAP;
    r->pd[1] = r->pd[0] + PD_CAP;
    MBReverbParams p = mb_reverb_default_params();
    mb_reverb_set_params(r, &p);
    mb_reverb_reset(r, 48000.0);
    return r;
}

void mb_reverb_destroy(MBReverb *r) {
    if (!r) return;
    (void)munlock(r->mem, r->memBytes);
    free(r->mem);
    free(r);
}

void mb_reverb_set_params(MBReverb *r, const MBReverbParams *p) {
    MBReverbParams d = mb_reverb_default_params();
    mb_store_f(&r->p.preDelayMs, clamp_param(p->preDelayMs, 0.0f, MB_REVERB_PREDELAY_MAX_MS, d.preDelayMs));
    mb_store_f(&r->p.size, clamp_param(p->size, 0.0f, 1.0f, d.size));
    mb_store_f(&r->p.decaySeconds, clamp_param(p->decaySeconds, MB_REVERB_DECAY_MIN, MB_REVERB_DECAY_MAX, d.decaySeconds));
    mb_store_f(&r->p.damping, clamp_param(p->damping, 0.0f, 1.0f, d.damping));
    mb_store_f(&r->p.lowCutHz, clamp_param(p->lowCutHz, MB_REVERB_LOWCUT_MIN, MB_REVERB_LOWCUT_MAX, d.lowCutHz));
    mb_store_f(&r->p.highCutHz, clamp_param(p->highCutHz, MB_REVERB_HIGHCUT_MIN, MB_REVERB_HIGHCUT_MAX, d.highCutHz));
    mb_store_f(&r->p.width, clamp_param(p->width, 0.0f, 1.0f, d.width));
    mb_store_f(&r->p.earlyLevel, clamp_param(p->earlyLevel, 0.0f, 1.0f, d.earlyLevel));
    mb_store_f(&r->p.modDepth, clamp_param(p->modDepth, 0.0f, 1.0f, d.modDepth));
}

void mb_reverb_get_params(const MBReverb *r, MBReverbParams *p) {
    p->preDelayMs = mb_load_f(&r->p.preDelayMs);
    p->size = mb_load_f(&r->p.size);
    p->decaySeconds = mb_load_f(&r->p.decaySeconds);
    p->damping = mb_load_f(&r->p.damping);
    p->lowCutHz = mb_load_f(&r->p.lowCutHz);
    p->highCutHz = mb_load_f(&r->p.highCutHz);
    p->width = mb_load_f(&r->p.width);
    p->earlyLevel = mb_load_f(&r->p.earlyLevel);
    p->modDepth = mb_load_f(&r->p.modDepth);
}

void mb_reverb_reset(MBReverb *r, double sampleRate) {
    double rate = sampleRate >= 8000.0 ? sampleRate : 8000.0;
    if (rate > MB_REVERB_MAX_RATE) rate = MB_REVERB_MAX_RATE;
    r->rate = rate;
    r->w = 0;
    r->kFast = (float)(1.0 - exp(-(double)SUB / (0.05 * rate)));
    r->kSize = (float)(1.0 - exp(-(double)SUB / (0.15 * rate)));
    for (int k = 0; k < ER_TAPS; k++) r->erSamples[k] = kErMs[k] * (float)rate / 1000.0f;
    clear_audio_state(r);

    MBReverbParams p;
    mb_reverb_get_params(r, &p);
    compute_targets(r, p.size);
    for (int j = 0; j < LINES; j++) {
        r->len[j] = r->target[j];
        r->phase[j] = TWO_PI * (float)j / (float)LINES;
    }
    r->pre = p.preDelayMs * (float)rate / 1000.0f;
    r->erScale = 0.3f + 0.7f * p.size;
    r->logDecay = logf(p.decaySeconds);
    r->damping = p.damping;
    r->logLow = logf(p.lowCutHz);
    r->logHigh = logf(p.highCutHz);
    r->width = p.width;
    r->early = p.earlyLevel;
    r->modDepth = p.modDepth * kModMaxSeconds * (float)rate;
    for (int j = 0; j < LINES; j++) r->mod[j] = r->modDepth * sinf(r->phase[j]);
    loop_coefs(r, r->len, p.decaySeconds, p.damping, r->g, r->a);
    r->lowHz = -1.0f;
    r->highHz = -1.0f;
    update_filters(r);
    mb_store_i32(&r->clearRequested, 0);
}

void mb_reverb_clear(MBReverb *r) { mb_store_i32(&r->clearRequested, 1); }

uint64_t mb_reverb_faults(const MBReverb *r) { return mb_load_u64(&r->faults); }

static bool network_is_finite(const MBReverb *r, float outSum) {
    uint32_t last = (r->w - 1) & LINE_MASK;
    float acc = outSum;
    for (int j = 0; j < LINES; j++) acc += r->line[j][last] + r->damp[j];
    for (int c = 0; c < 2; c++) acc += r->zh[c][0] + r->zh[c][1] + r->zl[c][0] + r->zl[c][1];
    return is_finite_f(acc);
}

static void process_block(MBReverb *r, const MBReverbParams *p, const float *inL, const float *inR, float *outL,
                          float *outR, uint32_t n) {
    const float rate = (float)r->rate;
    const float fn = (float)n;
    const float kf = r->kFast * fn / SUB, ks = r->kSize * fn / SUB;

    if (p->size != r->sizeForTargets) compute_targets(r, p->size);

    float preNext = glide(r->pre, p->preDelayMs * rate / 1000.0f, kf, 1e-3f, 0.5f * fn);
    float erNext = glide(r->erScale, 0.3f + 0.7f * p->size, ks, 1e-5f, 1.0f);
    float lenNext[LINES];
    for (int j = 0; j < LINES; j++) lenNext[j] = glide(r->len[j], r->target[j], ks, 1e-3f, 0.1f * fn);
    float logDecay = glide(r->logDecay, logf(p->decaySeconds), kf, 1e-5f, 1.0f);
    float damping = glide(r->damping, p->damping, kf, 1e-5f, 1.0f);
    r->logLow = glide(r->logLow, logf(p->lowCutHz), kf, 1e-5f, 1.0f);
    r->logHigh = glide(r->logHigh, logf(p->highCutHz), kf, 1e-5f, 1.0f);
    float widthNext = glide(r->width, p->width, kf, 1e-5f, 1.0f);
    float earlyNext = glide(r->early, p->earlyLevel, kf, 1e-5f, 1.0f);
    float modNext = glide(r->modDepth, p->modDepth * kModMaxSeconds * rate, kf, 1e-4f, 1.0f);
    update_filters(r);

    float gNext[LINES], aNext[LINES], dG[LINES], dA[LINES];
    loop_coefs(r, lenNext, expf(logDecay), damping, gNext, aNext);
    float dLen[LINES], modTo[LINES], dMod[LINES];
    for (int j = 0; j < LINES; j++) {
        dG[j] = (gNext[j] - r->g[j]) / fn;
        dA[j] = (aNext[j] - r->a[j]) / fn;
        dLen[j] = (lenNext[j] - r->len[j]) / fn;
        r->phase[j] += TWO_PI * kModHz[j] * fn / rate;
        if (r->phase[j] >= TWO_PI) r->phase[j] -= TWO_PI;
        modTo[j] = modNext * sinf(r->phase[j]);
        dMod[j] = (modTo[j] - r->mod[j]) / fn;
    }
    float dPre = (preNext - r->pre) / fn;
    float dEr = (erNext - r->erScale) / fn;
    float dWidth = (widthNext - r->width) / fn;
    float dEarly = (earlyNext - r->early) / fn;

    float pre = r->pre, er = r->erScale, width = r->width, early = r->early;
    float len[LINES], mod[LINES], damp[LINES], g[LINES], a[LINES];
    for (int j = 0; j < LINES; j++) {
        len[j] = r->len[j];
        mod[j] = r->mod[j];
        damp[j] = r->damp[j];
        g[j] = r->g[j];
        a[j] = r->a[j];
    }
    const MBBiquadCoefs hp = r->hp, lp = r->lp;
    float *pdL = r->pd[0], *pdR = r->pd[1];
    uint32_t w = r->w;
    float outSum = 0.0f;

    for (uint32_t i = 0; i < n; i++) {
        float xl = sanitize(inL[i]);
        float xr = inR ? sanitize(inR[i]) : xl;
        xl = biquad(&lp, r->zl[0], biquad(&hp, r->zh[0], xl));
        xr = biquad(&lp, r->zl[1], biquad(&hp, r->zh[1], xr));
        pdL[w & PD_MASK] = xl;
        pdR[w & PD_MASK] = xr;

        pre += dPre;
        er += dEr;
        width += dWidth;
        early += dEarly;

        float inPdL = read_frac(pdL, PD_MASK, w, pre);
        float inPdR = read_frac(pdR, PD_MASK, w, pre);
        float eL = 0.0f, eR = 0.0f;
        for (int k = 0; k < ER_TAPS; k++) {
            float d = pre + r->erSamples[k] * er;
            float a0 = read_frac(pdL, PD_MASK, w, d);
            float a1 = read_frac(pdR, PD_MASK, w, d);
            eL += kErGain[k] * ((k & 1) ? a1 : a0);
            eR += kErGain[k] * ((k & 1) ? a0 : a1);
        }

        float y[LINES], z[LINES];
        for (int j = 0; j < LINES; j++) {
            len[j] += dLen[j];
            mod[j] += dMod[j];
            g[j] += dG[j];
            a[j] += dA[j];
            y[j] = read_frac(r->line[j], LINE_MASK, w, len[j] + mod[j]);
            damp[j] = y[j] + a[j] * (damp[j] - y[j]);
            z[j] = g[j] * damp[j];
        }
        hadamard8(z);
        float lateL = 0.0f, lateR = 0.0f;
        uint32_t wl = w & LINE_MASK;
        for (int j = 0; j < LINES; j++) {
            r->line[j][wl] = z[j] + kInGain * kInSign[j] * ((j & 1) ? inPdR : inPdL) + kAntiDenormal;
            lateL += kOutL[j] * y[j];
            lateR += kOutR[j] * y[j];
        }

        float left = kOutGain * lateL + early * eL;
        float right = kOutGain * lateR + early * eR;
        float mid = 0.5f * (left + right);
        float side = 0.5f * (left - right) * width;
        outL[i] = mid + side;
        outR[i] = mid - side;
        outSum += mid;
        w++;
    }

    r->w = w;
    r->pre = preNext;
    r->erScale = erNext;
    r->logDecay = logDecay;
    r->damping = damping;
    r->width = widthNext;
    r->early = earlyNext;
    r->modDepth = modNext;
    for (int j = 0; j < LINES; j++) {
        r->len[j] = lenNext[j];
        r->mod[j] = modTo[j];
        r->damp[j] = damp[j];
        r->g[j] = gNext[j];
        r->a[j] = aNext[j];
    }
    if (!network_is_finite(r, outSum)) {
        clear_audio_state(r);
        memset(outL, 0, n * sizeof(float));
        memset(outR, 0, n * sizeof(float));
        mb_add_u64(&r->faults, 1);
    }
}

void mb_reverb_process(MBReverb *r, const float *inL, const float *inR, float *outL, float *outR, uint32_t frames) {
    if (__atomic_exchange_n(&r->clearRequested, 0, __ATOMIC_ACQUIRE)) clear_audio_state(r);
    MBReverbParams p;
    mb_reverb_get_params(r, &p);
    uint32_t done = 0;
    while (done < frames) {
        uint32_t n = frames - done < SUB ? frames - done : SUB;
        process_block(r, &p, inL + done, inR ? inR + done : NULL, outL + done, outR + done, n);
        done += n;
    }
}

void mb_reverb_scan_state(const MBReverb *r, uint64_t *denormals, uint64_t *nonFinite) {
    uint64_t den = 0, bad = 0;
    size_t floats = r->memBytes / sizeof(float);
    for (size_t i = 0; i < floats; i++) {
        if (is_subnormal_f(r->mem[i])) den++;
        if (!is_finite_f(r->mem[i])) bad++;
    }
    const float *extra[] = {&r->zh[0][0], &r->zh[0][1], &r->zh[1][0], &r->zh[1][1],
                            &r->zl[0][0], &r->zl[0][1], &r->zl[1][0], &r->zl[1][1]};
    for (size_t i = 0; i < sizeof(extra) / sizeof(extra[0]); i++) {
        if (is_subnormal_f(*extra[i])) den++;
        if (!is_finite_f(*extra[i])) bad++;
    }
    for (int j = 0; j < LINES; j++) {
        if (is_subnormal_f(r->damp[j])) den++;
        if (!is_finite_f(r->damp[j])) bad++;
    }
    *denormals = den;
    *nonFinite = bad;
}

// MARK: - Presets

typedef struct {
    const char *key;
    MBReverbParams params;
} PresetEntry;

static const PresetEntry kPresets[MBReverbPresetCount] = {
    {"smallRoom", {2.0f, 0.15f, 0.45f, 0.5f, 80.0f, 9000.0f, 0.8f, 0.6f, 0.15f}},
    {"mediumRoom", {5.0f, 0.3f, 0.8f, 0.45f, 80.0f, 10000.0f, 0.85f, 0.5f, 0.2f}},
    {"largeRoom", {10.0f, 0.45f, 1.2f, 0.4f, 70.0f, 10000.0f, 0.9f, 0.45f, 0.2f}},
    {"largeRoom2", {12.0f, 0.5f, 1.5f, 0.5f, 70.0f, 9000.0f, 0.9f, 0.4f, 0.25f}},
    {"mediumHall", {15.0f, 0.6f, 1.8f, 0.35f, 60.0f, 11000.0f, 1.0f, 0.3f, 0.3f}},
    {"mediumHall2", {18.0f, 0.62f, 2.1f, 0.4f, 60.0f, 10000.0f, 1.0f, 0.3f, 0.3f}},
    {"mediumHall3", {20.0f, 0.65f, 2.4f, 0.3f, 60.0f, 12000.0f, 1.0f, 0.28f, 0.3f}},
    {"largeHall", {25.0f, 0.8f, 2.8f, 0.3f, 50.0f, 12000.0f, 1.0f, 0.25f, 0.35f}},
    {"largeHall2", {30.0f, 0.85f, 3.4f, 0.35f, 50.0f, 11000.0f, 1.0f, 0.22f, 0.35f}},
    {"plate", {0.0f, 0.35f, 1.6f, 0.15f, 120.0f, 14000.0f, 1.0f, 0.0f, 0.35f}},
    {"mediumChamber", {8.0f, 0.4f, 1.1f, 0.35f, 80.0f, 11000.0f, 0.9f, 0.5f, 0.2f}},
    {"largeChamber", {12.0f, 0.55f, 1.6f, 0.3f, 70.0f, 11000.0f, 0.95f, 0.45f, 0.25f}},
    {"cathedral", {40.0f, 1.0f, 6.0f, 0.45f, 40.0f, 10000.0f, 1.0f, 0.2f, 0.3f}},
};

bool mb_reverb_preset(int32_t preset, MBReverbParams *out) {
    if (preset < 0 || preset >= MBReverbPresetCount) return false;
    *out = kPresets[preset].params;
    return true;
}

const char *mb_reverb_preset_key(int32_t preset) {
    if (preset < 0 || preset >= MBReverbPresetCount) return NULL;
    return kPresets[preset].key;
}
