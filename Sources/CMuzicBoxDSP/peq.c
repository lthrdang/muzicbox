#include "CMuzicBoxDSP.h"

#include <math.h>
#include <string.h>

// Coefficients: exactly the formulas of Response.swift (shelf / peaking / highPass / lowPass), in
// double, normalized by a0. HPF/LPF use Q = 1/√2 like Response.bandDb.
MBBiquadCoefs mb_peq_coefs(int32_t type, double sr, double f0, double gainDb, double q) {
    double b0 = 1, b1 = 0, b2 = 0, a0 = 1, a1 = 0, a2 = 0;
    const double w0 = 2.0 * M_PI * f0 / sr, c = cos(w0), sn = sin(w0);
    switch (type) {
    case MBPEQLowShelf:
    case MBPEQHighShelf: {
        double a = pow(10.0, gainDb / 40.0), alpha = sn / 2.0 * sqrt(2.0), sa = 2.0 * sqrt(a) * alpha;
        if (type == MBPEQHighShelf) {
            b0 = a * ((a + 1) + (a - 1) * c + sa); b1 = -2 * a * ((a - 1) + (a + 1) * c);
            b2 = a * ((a + 1) + (a - 1) * c - sa); a0 = (a + 1) - (a - 1) * c + sa;
            a1 = 2 * ((a - 1) - (a + 1) * c); a2 = (a + 1) - (a - 1) * c - sa;
        } else {
            b0 = a * ((a + 1) - (a - 1) * c + sa); b1 = 2 * a * ((a - 1) - (a + 1) * c);
            b2 = a * ((a + 1) - (a - 1) * c - sa); a0 = (a + 1) + (a - 1) * c + sa;
            a1 = -2 * ((a - 1) + (a + 1) * c); a2 = (a + 1) + (a - 1) * c - sa;
        }
        break;
    }
    case MBPEQPeak: {
        double a = pow(10.0, gainDb / 40.0), alpha = sn / (2.0 * q);
        b0 = 1 + alpha * a; b1 = -2 * c; b2 = 1 - alpha * a; a0 = 1 + alpha / a; a1 = -2 * c; a2 = 1 - alpha / a;
        break;
    }
    case MBPEQHighPass: {
        double alpha = sn / (2.0 * M_SQRT1_2);
        b0 = (1 + c) / 2; b1 = -(1 + c); b2 = (1 + c) / 2; a0 = 1 + alpha; a1 = -2 * c; a2 = 1 - alpha;
        break;
    }
    case MBPEQLowPass: {
        double alpha = sn / (2.0 * M_SQRT1_2);
        b0 = (1 - c) / 2; b1 = 1 - c; b2 = (1 - c) / 2; a0 = 1 + alpha; a1 = -2 * c; a2 = 1 - alpha;
        break;
    }
    default: break;
    }
    MBBiquadCoefs k = {(float)(b0 / a0), (float)(b1 / a0), (float)(b2 / a0), (float)(a1 / a0), (float)(a2 / a0)};
    return k;
}

void mb_peq_init(MBPEQ *e) {
    memset(e, 0, sizeof(*e));
    e->enabled = 0;
    static const int32_t types[MB_PEQ_BANDS] = {MBPEQLowShelf, MBPEQPeak, MBPEQPeak, MBPEQHighShelf};
    static const float freqs[MB_PEQ_BANDS] = {125.0f, 1000.0f, 4000.0f, 10000.0f};
    for (int b = 0; b < MB_PEQ_BANDS; b++) e->band[b] = (MBPEQBand){1, types[b], freqs[b], 0.0f, 0.7f};
    e->sampleRate = 48000.0;
}

void mb_peq_reset(MBPEQ *e, double sampleRate) {
    e->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    memset(e->z, 0, sizeof(e->z));
    memset(e->active, 0, sizeof(e->active));
    for (int b = 0; b < MB_PEQ_BANDS; b++) e->cache[b][0] = -1.0f;  // force coefficients
}

static inline float clampf(float v, float lo, float hi) { return v < lo ? lo : (v > hi ? hi : v); }

void mb_peq_process(MBPEQ *e, float *ch0, float *ch1, uint32_t frames) {
    const bool on = mb_load_i32(&e->enabled) != 0;
    const float nyq = 0.49f * (float)e->sampleRate;
    for (int b = 0; b < MB_PEQ_BANDS; b++) {
        const MBPEQBand *p = &e->band[b];
        int32_t type = mb_load_i32(&p->type);
        float f = clampf(mb_load_f(&p->freq), 10.0f, nyq);
        float g = clampf(mb_load_f(&p->gainDb), -30.0f, 30.0f);
        float q = clampf(mb_load_f(&p->q), 0.05f, 40.0f);
        bool pass = type == MBPEQHighPass || type == MBPEQLowPass;
        bool run = on && mb_load_i32(&p->enabled) && type >= MBPEQLowShelf && type <= MBPEQLowPass &&
                   (pass || fabsf(g) >= 0.01f);
        if (!run) {
            // Skipped band: keep its state quiet so it restarts clean.
            if (e->active[b]) { memset(e->z[b], 0, sizeof(e->z[b])); e->active[b] = 0; }
            continue;
        }
        float *c = e->cache[b];
        if (c[0] != (float)type || c[1] != f || c[2] != g || c[3] != q) {
            e->k[b] = mb_peq_coefs(type, e->sampleRate, f, g, q);
            c[0] = (float)type; c[1] = f; c[2] = g; c[3] = q;
        }
        e->active[b] = 1;
        const MBBiquadCoefs K = e->k[b];
        for (int ch = 0; ch < 2; ch++) {
            float *x = ch == 0 ? ch0 : ch1;
            if (!x) continue;
            float z1 = e->z[b][ch][0], z2 = e->z[b][ch][1];
            for (uint32_t i = 0; i < frames; i++) {
                float v = x[i];
                float y = K.b0 * v + z1;
                z1 = K.b1 * v - K.a1 * y + z2;
                z2 = K.b2 * v - K.a2 * y;
                x[i] = y;
            }
            // Flush denormals.
            if (fabsf(z1) < 1e-20f) z1 = 0.0f;
            if (fabsf(z2) < 1e-20f) z2 = 0.0f;
            e->z[b][ch][0] = z1; e->z[b][ch][1] = z2;
        }
    }
}

void mb_peq_set_enabled(MBPEQ *e, bool enabled) { mb_store_i32(&e->enabled, enabled ? 1 : 0); }

void mb_peq_set_band(MBPEQ *e, int32_t band, bool enabled, int32_t type, float freq, float gainDb, float q) {
    if (band < 0 || band >= MB_PEQ_BANDS) return;
    MBPEQBand *p = &e->band[band];
    mb_store_i32(&p->type, type);
    mb_store_f(&p->freq, freq);
    mb_store_f(&p->gainDb, gainDb);
    mb_store_f(&p->q, q);
    mb_store_i32(&p->enabled, enabled ? 1 : 0);
}
