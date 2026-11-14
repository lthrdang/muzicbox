#include "CMuzicBoxDSP.h"

#include <math.h>
#include <string.h>

#ifndef LM_TUNE_AB_ALPHA
#define LM_TUNE_AB_ALPHA 0.3f
#define LM_TUNE_AB_BETA 0.05f
#endif

void lm_tune_init(LMTuneStage *s) {
    memset(s, 0, sizeof(*s));
    s->enabled = 0;
    s->key = 0;
    s->scaleMask = 0xFFF;
    s->retuneMs = 40.0f;
    s->amount = 1.0f;
    s->mix = 1.0f;
    s->sampleRate = 48000.0;
    s->target = -1.0f;
    s->targetMidi = -1.0f;
}

bool lm_tune_allocate(LMTuneStage *s, uint32_t inChannels, uint32_t outChannels, uint32_t maxFrames, double sampleRate) {
    lm_inbuffer_free(&s->in);
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    memset(s->dec, 0, sizeof(s->dec));
    memset(s->line, 0, sizeof(s->line));
    s->decPos = 0; s->sinceHop = 0; s->decPhase = 0; s->s1 = s->s2 = 0;
    s->period = 0; s->target = -1; s->corrTarget = 0; s->corr = 0;
    s->w = 0;
    s->midiCount = 0;
    s->midiSmooth = 0;
    s->midiSlope = 0;
    s->dMin = (float)(0.0013 * s->sampleRate);            // ~1.3 ms safety behind the write head
    s->L = (float)(0.005 * s->sampleRate);                // jump size until a pitch is known
    s->d = s->dMin + 0.5f * s->L;
    s->dryDelay = s->d;
    s->mixSmoothed = fminf(1.0f, fmaxf(0.0f, lm_load_f(&s->mix)));
    s->xfade = -1.0f;
    s->wet = lm_load_i32(&s->enabled) ? 1.0f : 0.0f;
    return lm_inbuffer_alloc(&s->in, inChannels, outChannels, maxFrames);
}

void lm_tune_deallocate(LMTuneStage *s) { lm_inbuffer_free(&s->in); }
AudioBufferList *lm_tune_prepare(LMTuneStage *s, uint32_t frames) { return lm_inbuffer_prepare(&s->in, frames); }

// MARK: - YIN

float lm_yin(const float *x, double rate, float minHz, float maxHz, float *d) {
    return lm_yin_ex(x, rate, minHz, maxHz, 0.15f, 0.25f, 1e-5f, d);
}

float lm_yin_ex(const float *x, double rate, float minHz, float maxHz, float threshold, float maxAperiodicity,
                float minEnergy, float *d) {
    const int W = LM_TUNE_WIN;
    int tauMin = (int)(rate / maxHz);
    int tauMax = (int)(rate / minHz);
    if (tauMax > LM_TUNE_TAU_MAX) tauMax = LM_TUNE_TAU_MAX;
    if (tauMin < 2) tauMin = 2;

    // Level gate: below ~−50 dBFS RMS there is nothing worth tuning.
    float energy = 0.0f;
    for (int j = 0; j < W; j++) energy += x[j] * x[j];
    if (energy / W < minEnergy) return 0.0f;

    // Difference function + cumulative mean normalisation.
    d[0] = 1.0f;
    float running = 0.0f;
    for (int tau = 1; tau <= tauMax; tau++) {
        float sum = 0.0f;
        for (int j = 0; j < W; j++) {
            float diff = x[j] - x[j + tau];
            sum += diff * diff;
        }
        running += sum;
        d[tau] = running > 0.0f ? sum * (float)tau / running : 1.0f;
    }

    // First dip under the absolute threshold, then walk down to its local minimum.
    int best = -1;
    for (int tau = tauMin; tau < tauMax; tau++) {
        if (d[tau] < threshold) {
            while (tau + 1 < tauMax && d[tau + 1] < d[tau]) tau++;
            best = tau;
            break;
        }
    }
    if (best < 0) {
        // No clear dip: accept the global minimum only if it is reasonably periodic.
        float m = 1e9f;
        for (int tau = tauMin; tau < tauMax; tau++) if (d[tau] < m) { m = d[tau]; best = tau; }
        if (m > maxAperiodicity) return 0.0f;
    }
    // Parabolic interpolation for sub-sample period.
    float t = (float)best;
    if (best > 1 && best < tauMax) {
        float a = d[best - 1], b = d[best], c = d[best + 1];
        float den = a - 2.0f * b + c;
        if (den != 0.0f) t += 0.5f * (a - c) / den;
    }
    return t > 0.0f ? (float)(rate / t) : 0.0f;
}

/// YIN over the newest samples: `x[n − 1]` is the latest, the difference function compares the last `W`
/// samples with the `W` samples `tau` earlier — so every lag measures the most recent audio (centre
/// ≈ (W + tau) / 2 back) instead of the start of the history. Needs n ≥ W + tauMax + 1.
static float yin_recent(const float *x, int n, int W, double rate, float minHz, float maxHz, float threshold,
                        float maxAperiodicity, float minEnergy, float *d) {
    int tauMin = (int)(rate / maxHz);
    int tauMax = (int)(rate / minHz);
    if (tauMax > LM_TUNE_TAU_MAX) tauMax = LM_TUNE_TAU_MAX;
    if (tauMax > n - W - 1) tauMax = n - W - 1;
    if (tauMin < 2) tauMin = 2;
    const float *e = x + n - W;   // e[0 … W) = newest W samples

    float energy = 0.0f;
    for (int j = 0; j < W; j++) energy += e[j] * e[j];
    if (energy / W < minEnergy) return 0.0f;

    d[0] = 1.0f;
    float running = 0.0f;
    for (int tau = 1; tau <= tauMax; tau++) {
        float sum = 0.0f;
        const float *p = e - tau;
        for (int j = 0; j < W; j++) {
            float diff = e[j] - p[j];
            sum += diff * diff;
        }
        running += sum;
        d[tau] = running > 0.0f ? sum * (float)tau / running : 1.0f;
    }
    int best = -1;
    for (int tau = tauMin; tau < tauMax; tau++) {
        if (d[tau] < threshold) {
            while (tau + 1 < tauMax && d[tau + 1] < d[tau]) tau++;
            best = tau;
            break;
        }
    }
    if (best < 0) {
        float m = 1e9f;
        for (int tau = tauMin; tau < tauMax; tau++) if (d[tau] < m) { m = d[tau]; best = tau; }
        if (m > maxAperiodicity) return 0.0f;
    }
    float t = (float)best;
    if (best > 1 && best < tauMax) {
        float a = d[best - 1], b = d[best], c = d[best + 1];
        float den = a - 2.0f * b + c;
        if (den != 0.0f) t += 0.5f * (a - c) / den;
    }
    return t > 0.0f ? (float)(rate / t) : 0.0f;
}

// MARK: - Scale snapping

static inline bool allowed(int note, int32_t key, int32_t mask) {
    int pc = ((note - key) % 12 + 12) % 12;
    return (mask >> pc) & 1;
}

float lm_tune_snap(float midi, int32_t key, int32_t mask, float current) {
    if ((mask & 0xFFF) == 0) mask = 0xFFF;
    int center = (int)lroundf(midi);
    float best = -1.0f, bestDist = 1e9f;
    for (int n = center - 7; n <= center + 7; n++) {
        if (!allowed(n, key, mask)) continue;
        float dist = fabsf((float)n - midi);
        if (dist < bestDist) { bestDist = dist; best = (float)n; }
    }
    // Hysteresis: keep the current note unless another one is clearly closer (0.15 semitone),
    // so a note sung between two scale steps doesn't flip back and forth.
    if (current >= 0.0f && allowed((int)current, key, mask) && fabsf(current - midi) < bestDist + 0.15f
        && fabsf(current - midi) < 1.5f) {
        return current;
    }
    return best;
}

// MARK: - Shifter helpers

static inline float tap(const LMTuneStage *s, float delay) {
    // Cubic (Hermite) read at w − delay. Wrap the write counter into the line *before* converting to
    // float: `w` grows for as long as the app runs, and a float of it loses the fractional read offset
    // after ~2^23 samples (≈ 3 min at 48 kHz), which made the tuned voice step and buzz.
    float pos = (float)(s->w & (LM_TUNE_LINE - 1)) - delay;
    while (pos < 0) pos += (float)LM_TUNE_LINE;
    int i1 = (int)pos;
    float f = pos - (float)i1;
    const unsigned m = LM_TUNE_LINE - 1;
    float y0 = s->line[(i1 - 1) & m], y1 = s->line[i1 & m], y2 = s->line[(i1 + 1) & m], y3 = s->line[(i1 + 2) & m];
    float c1 = 0.5f * (y2 - y0);
    float c2 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
    float c3 = 0.5f * (y3 - y0) + 1.5f * (y1 - y2);
    return ((c3 * f + c2) * f + c1) * f + y1;
}

/// Jump size: whole pitch periods totalling ≥ 4 ms (so the jump lands on the same waveform phase).
static inline float jump_size(const LMTuneStage *s) {
    float minL = (float)(0.004 * s->sampleRate);
    float maxL = (float)(0.025 * s->sampleRate);
    if (s->period <= 0.0f) return (float)(0.005 * s->sampleRate);
    float k = ceilf(minL / s->period);
    float L = k * s->period;
    return L > maxL ? s->period * floorf(maxL / s->period) : L;
}

static void analyze(LMTuneStage *s, int32_t key, int32_t mask, float amount, bool hard) {
    const unsigned m = LM_TUNE_DEC_SIZE - 1;
    const int need = LM_TUNE_WIN + LM_TUNE_TAU_MAX + 1;
    uint32_t start = s->decPos - (uint32_t)need;
    for (int j = 0; j < need; j++) s->yinScratch[j] = s->dec[(start + (uint32_t)j) & m];
    double decRate = s->sampleRate / 2.0;
    // Hard tune accepts rougher, quieter voicing (rap/speech): dip 0.25, aperiodicity ≤ 0.45, level −60 dBFS.
    // Newest-aligned windows (the correction must match the audio being shifted now, or vibrato and
    // pitch moves leak through). Hard tune: half the window (≈ 10.7 ms) so the pitch is locked tight.
    float hz = hard ? yin_recent(s->yinScratch, need, LM_TUNE_WIN / 2, decRate, 70.0f, 1000.0f, 0.25f, 0.45f, 1e-6f, s->yinD)
                    : yin_recent(s->yinScratch, need, LM_TUNE_WIN, decRate, 70.0f, 1000.0f, 0.15f, 0.25f, 1e-5f, s->yinD);
    if (s->sinceVoiced < 1000000) s->sinceVoiced++;
    if (hz > 0.0f && hard && s->lastHz > 0.0f && s->sinceVoiced <= 40) {   // ~100 ms of 2.7 ms hops
        // Looser voicing makes octave errors likelier: a sudden ×2 / ×½ jump from a pitch heard within
        // the last ~100 ms is folded back to that octave.
        float oct = log2f(hz / s->lastHz);
        float r = roundf(oct);
        if (r != 0.0f && fabsf(oct - r) < 0.08f) hz /= exp2f(r);
    }
    if (hz > 0.0f) { s->lastHz = hz; s->sinceVoiced = 0; }
    lm_store_f(&s->detectedHz, hz);
    if (hz <= 0.0f && hard && s->holdHops > 0) {
        // Hard tune: keep the last note's correction through short consonants/breaths so the effect
        // stays locked instead of flickering back to the natural pitch between syllables.
        s->holdHops--;
        return;
    }
    if (hz <= 0.0f) {
        s->midiCount = 0;
        s->period = 0.0f;
        s->target = -1.0f;
        s->corrTarget = 0.0f;
        lm_store_f(&s->targetMidi, -1.0f);
        return;
    }
    s->period = (float)(s->sampleRate / hz);
    float midi = 69.0f + 12.0f * log2f(hz / 440.0f);
    if (hard) {
        // Hard tune applies the correction instantly, so any jitter of the estimate would be heard as a
        // fast random pitch wobble (a harsh, buzzy edge on breathy/quiet voice). De-jitter it with an
        // alpha-beta tracker; a real note change (> 0.6 st off the prediction) is taken at once, so the
        // robotic note steps stay instant.
        if (s->midiCount < 1) s->midiCount = 1; else s->midiCount = 2;
        float m = midi;
        if (s->midiCount == 1 || fabsf(m - (s->midiSmooth + s->midiSlope)) > 0.6f) {
            s->midiSmooth = m;
            s->midiSlope = 0.0f;
        } else {
            // Alpha-beta tracker: follows the pitch *and* its trend, so it smooths noise without lagging
            // behind vibrato or glides (a plain low-pass would let them leak through).
            float pred = s->midiSmooth + s->midiSlope;
            float r = m - pred;
            s->midiSmooth = pred + LM_TUNE_AB_ALPHA * r;
            s->midiSlope += LM_TUNE_AB_BETA * r;
        }
        midi = s->midiSmooth;
    }
    s->target = lm_tune_snap(midi, key, mask, s->target);
    lm_store_f(&s->targetMidi, s->target);
    float c = (s->target - midi) * amount;
    if (c > 3.0f) c = 3.0f;
    if (c < -3.0f) c = -3.0f;
    s->corrTarget = c;
    s->holdHops = (uint32_t)(0.080 * s->sampleRate / (hard ? 128.0 : 256.0));  // ~80 ms
}

// MARK: - Process

void lm_tune_process(LMTuneStage *s, const AudioBufferList *in, AudioBufferList *out, uint32_t frames) {
    uint32_t inCh = in->mNumberBuffers, outCh = out->mNumberBuffers;
    for (uint32_t c = 0; c < outCh; c++) {
        if (out->mBuffers[c].mData == NULL && c < s->in.storageChannels)
            out->mBuffers[c].mData = s->in.storage + (size_t)c * s->in.capacity;
        out->mBuffers[c].mDataByteSize = frames * sizeof(float);
    }
    if (inCh == 0 || outCh == 0) return;

    const bool enabled = lm_load_i32(&s->enabled) != 0;
    const int32_t key = lm_load_i32(&s->key), mask = lm_load_i32(&s->scaleMask);
    const float amount = fminf(1.0f, fmaxf(0.0f, lm_load_f(&s->amount)));
    const bool hard = lm_load_i32(&s->hard) != 0;
    // Hard: ~2 ms instead of a hard step, so the per-hop (2.7 ms) correction updates don't become a
    // 375 Hz buzz; still far faster than any audible glide.
    const float retune = hard ? 1.0f : lm_load_f(&s->retuneMs);
    const float sr = (float)s->sampleRate;
    const float coef = retune <= 0.5f ? 1.0f : 1.0f - expf(-1.0f / (retune * 0.001f * sr));
    const float wetStep = 1.0f / (0.010f * sr);
    const float mixTarget = fminf(1.0f, fmaxf(0.0f, lm_load_f(&s->mix)));
    const float mixCoef = 1.0f - expf(-1.0f / (0.010f * sr));   // ~10 ms one-pole
    const float drySlew = 0.002f;                                // samples/sample ≈ ±3.5 cents transient
    const float dryMax = (float)(LM_TUNE_LINE - 8);
    const float *x = (const float *)in->mBuffers[0].mData;
    float *y0 = (float *)out->mBuffers[0].mData;
    const unsigned lm = LM_TUNE_LINE - 1;

    if (!enabled && s->wet <= 0.0f) {
        // Off: pass through untouched (no added latency), keep the delay line warm for a clean re-enable.
        for (uint32_t i = 0; i < frames; i++) { s->line[s->w & lm] = x[i]; s->w++; }
        for (uint32_t c = 0; c < outCh; c++) {
            float *dst = (float *)out->mBuffers[c].mData;
            if (dst != x) memcpy(dst, x, frames * sizeof(float));
        }
        lm_store_f(&s->detectedHz, 0.0f);
        lm_store_f(&s->targetMidi, -1.0f);
        lm_store_f(&s->correctionCents, 0.0f);
        lm_store_f(&s->latencySeconds, 0.0f);
        s->dryDelay = s->d;
        return;
    }

    for (uint32_t i = 0; i < frames; i++) {
        float xi = x[i];

        // 2× decimation (1-2-1 low-pass) into the detection history.
        if (s->decPhase) {
            s->dec[s->decPos & (LM_TUNE_DEC_SIZE - 1)] = 0.25f * s->s2 + 0.5f * s->s1 + 0.25f * xi;
            s->decPos++;
            if (++s->sinceHop >= (hard ? 64u : 128u)) {
                s->sinceHop = 0;
                if (s->decPos >= (uint32_t)(LM_TUNE_WIN + LM_TUNE_TAU_MAX + 1)) analyze(s, key, mask, amount, hard);
            }
        }
        s->decPhase ^= 1;
        s->s2 = s->s1;
        s->s1 = xi;

        // Retune smoothing of the correction (semitones) → read-rate ratio.
        s->corr += (s->corrTarget - s->corr) * coef;
        float r = exp2f(s->corr / 12.0f);

        s->line[s->w & lm] = xi;

        // Move the read tap(s): r > 1 reads faster (higher pitch, delay shrinks).
        s->d -= (r - 1.0f);
        float wetSample, wetDelay;
        if (s->xfade >= 0.0f) {
            s->dOther -= (r - 1.0f);
            float p = s->xfade;
            wetSample = (1.0f - p) * tap(s, s->d) + p * tap(s, s->dOther);
            wetDelay = (1.0f - p) * s->d + p * s->dOther;
            s->xfade += 1.0f / s->xLen;
            if (s->xfade >= 1.0f) { s->d = s->dOther; s->xfade = -1.0f; }
        } else {
            wetSample = tap(s, s->d);
            wetDelay = s->d;
            if (s->d < s->dMin || s->d > s->dMin + s->L) {
                // Jump by whole periods so the other tap is in phase; crossfade over ≤ 5 ms.
                s->L = jump_size(s);
                s->dOther = s->d < s->dMin ? s->d + s->L : s->d - s->L;
                if (s->dOther < s->dMin) s->dOther = s->dMin;
                if (s->dOther > (float)(LM_TUNE_LINE - 8)) s->dOther = s->dMin + 0.5f * s->L;
                s->xLen = fmaxf(32.0f, fminf(0.5f * s->L, 0.005f * sr));
                s->xfade = 0.0f;
            }
        }

        // Dry/wet mix: the dry voice is read from the same line with a delay that tracks the wet tap's
        // actual (crossfaded) delay, slew-limited so the dry path never pitch-glitches on a jump. When
        // the voice is in tune (r = 1) dry converges onto the wet tap → identical, no comb filter; while
        // correcting, the pitches differ anyway (intended doubling). Uses the same w as the wet tap(s).
        s->mixSmoothed += (mixTarget - s->mixSmoothed) * mixCoef;
        float dd = wetDelay - s->dryDelay;
        if (dd > drySlew) dd = drySlew;
        else if (dd < -drySlew) dd = -drySlew;
        s->dryDelay += dd;
        if (s->dryDelay < s->dMin) s->dryDelay = s->dMin;
        if (s->dryDelay > dryMax) s->dryDelay = dryMax;
        float mixed = wetSample;
        if (s->mixSmoothed < 0.9999f) {
            float drySample = tap(s, s->dryDelay);
            mixed = drySample + (wetSample - drySample) * s->mixSmoothed;
        }
        s->w++;

        // Enable/disable crossfade between the dry (undelayed) and tuned signal.
        if (enabled && s->wet < 1.0f) s->wet = fminf(1.0f, s->wet + wetStep);
        else if (!enabled && s->wet > 0.0f) s->wet = fmaxf(0.0f, s->wet - wetStep);
        y0[i] = xi + (mixed - xi) * s->wet;
    }
    for (uint32_t c = 1; c < outCh; c++) {
        float *dst = (float *)out->mBuffers[c].mData;
        if (dst != y0) memcpy(dst, y0, frames * sizeof(float));
    }
    lm_store_f(&s->correctionCents, 100.0f * s->corr);
    lm_store_f(&s->latencySeconds, (s->dMin + 0.5f * s->L) / sr);
}

void lm_tune_set(LMTuneStage *s, bool enabled, int32_t key, int32_t scaleMask, float retuneMs, float amount, float mix,
                 bool hard) {
    lm_store_i32(&s->hard, hard ? 1 : 0);
    lm_store_i32(&s->key, ((key % 12) + 12) % 12);
    lm_store_i32(&s->scaleMask, scaleMask & 0xFFF);
    lm_store_f(&s->retuneMs, retuneMs);
    lm_store_f(&s->amount, amount);
    lm_store_f(&s->mix, mix != mix ? 1.0f : fminf(1.0f, fmaxf(0.0f, mix)));
    lm_store_i32(&s->enabled, enabled ? 1 : 0);
}

float lm_tune_detected_hz(const LMTuneStage *s) { return lm_load_f(&s->detectedHz); }
float lm_tune_target_midi(const LMTuneStage *s) { return lm_load_f(&s->targetMidi); }
float lm_tune_correction_cents(const LMTuneStage *s) { return lm_load_f(&s->correctionCents); }
float lm_tune_latency(const LMTuneStage *s) { return lm_load_f(&s->latencySeconds); }
