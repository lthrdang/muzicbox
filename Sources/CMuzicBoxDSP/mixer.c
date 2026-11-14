#include "CMuzicBoxDSP.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

// See LMMixer.h for the signal flow and the routing choices.

static inline float db_lin_inf(float db) { return db <= -90.0f ? 0.0f : powf(10.0f, db / 20.0f); }
static inline float clampf(float v, float lo, float hi) { return v < lo ? lo : (v > hi ? hi : v); }
static inline uint32_t load_u32(const uint32_t *p) { return __atomic_load_n(p, __ATOMIC_RELAXED); }
static inline void store_u32(uint32_t *p, uint32_t v) { __atomic_store_n(p, v, __ATOMIC_RELAXED); }
static inline float snap(float g, float t) { return fabsf(g - t) < 1e-6f ? t : g; }

// MARK: - Strip

typedef struct {
    float trim, fader, panL, panR, main, mon, monPre, sub, subPre, fx, fxPre, solo;
} StripTargets;

static StripTargets strip_targets(const LMStrip *s, uint32_t channels) {
    StripTargets t;
    t.trim = db_lin_inf(lm_load_f(&s->trimDb)) * (lm_load_i32(&s->invert) ? -1.0f : 1.0f);
    t.fader = lm_load_i32(&s->muted) ? 0.0f : db_lin_inf(lm_load_f(&s->faderDb));
    float bal = clampf(lm_load_f(&s->balance), -1.0f, 1.0f);
    if (channels >= 2) {
        // Balance: centre = 0 dB both sides; the opposite side fades linearly to −∞.
        t.panL = bal > 0.0f ? 1.0f - bal : 1.0f;
        t.panR = bal < 0.0f ? 1.0f + bal : 1.0f;
    } else {
        // Constant-power pan (sin/cos): −3 dB each side at centre.
        float th = (bal + 1.0f) * (float)(M_PI / 4.0);
        t.panL = fmaxf(0.0f, cosf(th));
        t.panR = fmaxf(0.0f, sinf(th));
    }
    t.main = lm_load_i32(&s->mainOn) ? 1.0f : 0.0f;
    t.mon = db_lin_inf(lm_load_f(&s->monDb));
    t.monPre = lm_load_i32(&s->monPre) ? 1.0f : 0.0f;
    t.sub = db_lin_inf(lm_load_f(&s->subDb));
    t.subPre = lm_load_i32(&s->subPre) ? 1.0f : 0.0f;
    t.fx = db_lin_inf(lm_load_f(&s->fxDb));
    t.fxPre = lm_load_i32(&s->fxPre) ? 1.0f : 0.0f;
    t.solo = lm_load_i32(&s->solo) ? 1.0f : 0.0f;
    return t;
}

static void strip_snap_gains(LMStrip *s) {
    StripTargets t = strip_targets(s, load_u32(&s->channels));
    s->gTrim = t.trim; s->gFader = t.fader; s->gPanL = t.panL; s->gPanR = t.panR; s->gMain = t.main;
    s->gMon = t.mon; s->gMonPre = t.monPre; s->gSub = t.sub; s->gSubPre = t.subPre;
    s->gFx = t.fx; s->gFxPre = t.fxPre; s->gSolo = t.solo;
}

static void strip_init(LMStrip *s) {
    memset(s, 0, sizeof(*s));
    lm_clean_init(&s->clean);
    lm_fs_init(&s->fs);
    lm_tune_init(&s->tune);
    lm_peq_init(&s->peq);
    lm_comp_init(&s->comp);
    // A new strip is neutral: every processor off, unity fader, centred, on MAIN, no aux sends.
    s->clean.hpfEnabled = 0;
    s->clean.gateEnabled = 0;
    s->clean.preEnabled = 0;
    s->fs.enabled = 0;
    s->tune.enabled = 0;
    s->comp.enabled = 0;
    s->mainOn = 1;
    s->monDb = s->subDb = s->fxDb = -120.0f;
    s->monPre = 1;   // MON default pre-fader, SUB/FX post-fader
    strip_snap_gains(s);
}

static void strip_deallocate(LMStrip *s) {
    lm_clean_deallocate(&s->clean);
    lm_fs_deallocate(&s->fs);
    lm_tune_deallocate(&s->tune);
    lm_comp_deallocate(&s->comp);
    free(s->buf[0]);
    free(s->buf[1]);
    free(s->abl);
    s->buf[0] = s->buf[1] = NULL;
    s->abl = NULL;
}

static bool strip_allocate(LMStrip *s, uint32_t maxFrames, double sr) {
    strip_deallocate(s);
    s->buf[0] = (float *)calloc(maxFrames, sizeof(float));
    s->buf[1] = (float *)calloc(maxFrames, sizeof(float));
    s->abl = (AudioBufferList *)calloc(1, offsetof(AudioBufferList, mBuffers) + 2 * sizeof(AudioBuffer));
    if (!s->buf[0] || !s->buf[1] || !s->abl) return false;
    if (!lm_clean_allocate(&s->clean, 2, 2, maxFrames, sr)) return false;
    if (!lm_fs_allocate(&s->fs, 2, 2, maxFrames, sr)) return false;
    if (!lm_tune_allocate(&s->tune, 2, 2, maxFrames, sr)) return false;
    if (!lm_comp_allocate(&s->comp, 2, 2, maxFrames, sr)) return false;
    lm_peq_reset(&s->peq, sr);
    s->tuneRan = s->compRan = 0;
    s->inMeter.meanSquare = s->outMeter.meanSquare = 0.0f;
    strip_snap_gains(s);
    return true;
}

static void strip_silence_meters(LMStrip *s) {
    lm_store_f(&s->inMeter.peak, 0.0f);
    lm_store_f(&s->inMeter.rms, 0.0f);
    lm_store_f(&s->outMeter.peak, 0.0f);
    lm_store_f(&s->outMeter.rms, 0.0f);
    s->inMeter.meanSquare = s->outMeter.meanSquare = 0.0f;
}

static bool fs_ramping(const LMFSStage *fs) {
    for (int k = 0; k < LM_FS_SLOTS; k++)
        if (fs->currentDb[k] < -0.01f) return true;
    return false;
}

static void strip_process(LMMixer *m, LMStrip *s, uint32_t nch, const AudioBufferList *cap, uint32_t frames) {
    const double sr = m->sampleRate;
    const float k = m->coef;
    const StripTargets t = strip_targets(s, nch);
    float *x0 = s->buf[0], *x1 = s->buf[1];

    // 1. Source → trim × polarity (smoothed, so a polarity flip glides through zero) → input meter.
    {
        const uint32_t off = load_u32(&s->captureOffset);
        const float *src[2] = {NULL, NULL};
        for (uint32_t c = 0; c < nch; c++) {
            uint32_t idx = off + c;
            if (cap && idx < cap->mNumberBuffers) src[c] = (const float *)cap->mBuffers[idx].mData;
        }
        float g = s->gTrim, peak = 0.0f, sumSq = 0.0f;
        uint32_t clips = 0;
        for (uint32_t i = 0; i < frames; i++) {
            g += (t.trim - g) * k;
            for (uint32_t c = 0; c < nch; c++) {
                float v = src[c] ? src[c][i] : 0.0f;
                if (fabsf(v) >= 0.999f) clips++;
                float y = v * g;
                s->buf[c][i] = y;
                float a = fabsf(y);
                if (a > peak) peak = a;
                sumSq += y * y;
            }
        }
        s->gTrim = snap(g, t.trim);
        lm_meter_commit(&s->inMeter, peak, frames ? sumSq / (float)(frames * nch) : 0.0f, clips, frames, sr);
    }

    // 2. Kernels, in place on the strip buffers.
    AudioBufferList *abl = s->abl;
    abl->mNumberBuffers = nch;
    for (uint32_t c = 0; c < nch; c++) {
        abl->mBuffers[c].mNumberChannels = 1;
        abl->mBuffers[c].mDataByteSize = frames * sizeof(float);
        abl->mBuffers[c].mData = s->buf[c];
    }
    lm_clean_process(&s->clean, abl, abl, frames);
    if (lm_load_i32(&s->fsAssigned) || fs_ramping(&s->fs)) lm_fs_process(&s->fs, abl, abl, frames);
    {
        bool tune = lm_load_i32(&s->tune.enabled) || s->tune.wet > 0.0f;
        if (tune || s->tuneRan) lm_tune_process(&s->tune, abl, abl, frames);
        s->tuneRan = tune;
    }
    lm_peq_process(&s->peq, x0, nch > 1 ? x1 : NULL, frames);
    {
        bool comp = lm_load_i32(&s->comp.enabled) || s->comp.bypassMix < 1.0f;
        if (comp) lm_comp_process(&s->comp, abl, abl, frames);
        else if (s->compRan) lm_store_f(&s->comp.reductionDb, 0.0f);
        s->compRan = comp;
    }

    // 3. Balance/pan → pre tap → fader/mute → post tap → sends and meter.
    const bool stereo = nch > 1;
    float *mainL = m->bus[LMBusMain][0], *mainR = m->bus[LMBusMain][1];
    float *monL = m->bus[LMBusMon][0], *monR = m->bus[LMBusMon][1];
    float *sub = m->bus[LMBusSub][0];
    float *fxL = m->bus[LMBusFX][0], *fxR = m->bus[LMBusFX][1];
    const float *solo = m->soloRamp;
    float gF = s->gFader, gPL = s->gPanL, gPR = s->gPanR, gMain = s->gMain, gMon = s->gMon, gMonPre = s->gMonPre;
    float gSub = s->gSub, gSubPre = s->gSubPre, gFx = s->gFx, gFxPre = s->gFxPre, gSolo = s->gSolo;
    float peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0;

    for (uint32_t i = 0; i < frames; i++) {
        gF += (t.fader - gF) * k;
        gPL += (t.panL - gPL) * k;
        gPR += (t.panR - gPR) * k;
        gMain += (t.main - gMain) * k;
        gMon += (t.mon - gMon) * k;
        gMonPre += (t.monPre - gMonPre) * k;
        gSub += (t.sub - gSub) * k;
        gSubPre += (t.subPre - gSubPre) * k;
        gFx += (t.fx - gFx) * k;
        gFxPre += (t.fxPre - gFxPre) * k;
        gSolo += (t.solo - gSolo) * k;

        const float a = x0[i], b = stereo ? x1[i] : a;
        const float pl = a * gPL, pr = b * gPR;          // pre-fader, post-balance
        const float ol = pl * gF, or_ = pr * gF;          // post-fader
        const float mPre = stereo ? 0.5f * (a + b) : a;   // mono, pre-balance
        const float mPost = mPre * gF;

        mainL[i] += ol * gMain;
        mainR[i] += or_ * gMain;

        float sl = (ol + (pl - ol) * gMonPre) * gMon, sr_ = (or_ + (pr - or_) * gMonPre) * gMon;
        const float p = solo[i];
        monL[i] += sl + (pl * gSolo - sl) * p;
        monR[i] += sr_ + (pr * gSolo - sr_) * p;

        sub[i] += (mPost + (mPre - mPost) * gSubPre) * gSub;

        fxL[i] += (ol + (pl - ol) * gFxPre) * gFx;
        fxR[i] += (or_ + (pr - or_) * gFxPre) * gFx;

        float al = fabsf(ol), ar = fabsf(or_);
        float mx = al > ar ? al : ar;
        if (mx > peak) peak = mx;
        if (mx >= 1.0f) clips++;
        sumSq += 0.5f * (ol * ol + or_ * or_);
    }
    s->gFader = snap(gF, t.fader); s->gPanL = snap(gPL, t.panL); s->gPanR = snap(gPR, t.panR);
    s->gMain = snap(gMain, t.main); s->gMon = snap(gMon, t.mon); s->gMonPre = snap(gMonPre, t.monPre);
    s->gSub = snap(gSub, t.sub); s->gSubPre = snap(gSubPre, t.subPre);
    s->gFx = snap(gFx, t.fx); s->gFxPre = snap(gFxPre, t.fxPre); s->gSolo = snap(gSolo, t.solo);
    lm_meter_commit(&s->outMeter, peak, frames ? sumSq / (float)frames : 0.0f, clips, frames, sr);
}

// MARK: - Mixer

void lm_mixer_init(LMMixer *m) {
    memset(m, 0, sizeof(*m));
    m->sampleRate = 48000.0;
    for (int i = 0; i < LM_MIXER_STRIPS; i++) strip_init(&m->strip[i]);
}

void lm_mixer_deallocate(LMMixer *m) {
    for (int i = 0; i < LM_MIXER_STRIPS; i++) strip_deallocate(&m->strip[i]);
    for (int b = 0; b < LM_MIXER_BUSES; b++)
        for (int c = 0; c < 2; c++) { free(m->bus[b][c]); m->bus[b][c] = NULL; }
    free(m->soloRamp);
    m->soloRamp = NULL;
    m->maxFrames = 0;
}

bool lm_mixer_allocate(LMMixer *m, uint32_t maxFrames, double sampleRate) {
    lm_mixer_deallocate(m);
    if (maxFrames == 0) return false;
    m->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    m->coef = (float)(1.0 - exp(-1.0 / (0.010 * m->sampleRate)));
    bool ok = true;
    for (int b = 0; b < LM_MIXER_BUSES; b++)
        for (int c = 0; c < 2; c++) {
            if (b == LMBusSub && c == 1) continue;
            m->bus[b][c] = (float *)calloc(maxFrames, sizeof(float));
            ok = ok && m->bus[b][c];
        }
    m->soloRamp = (float *)calloc(maxFrames, sizeof(float));
    ok = ok && m->soloRamp;
    for (int i = 0; i < LM_MIXER_STRIPS && ok; i++) ok = strip_allocate(&m->strip[i], maxFrames, m->sampleRate);
    if (!ok) { lm_mixer_deallocate(m); return false; }
    m->maxFrames = maxFrames;
    m->soloMix = lm_mixer_solo_active(m) ? 1.0f : 0.0f;
    for (int b = 0; b < LM_MIXER_BUSES; b++) m->busMeter[b].meanSquare = 0.0f;
    return true;
}

bool lm_mixer_set_source(LMMixer *m, int32_t strip, uint32_t captureOffset, uint32_t channels) {
    if (strip < 0 || strip >= LM_MIXER_STRIPS || channels > 2 || captureOffset + channels > LM_MAX_CAPTURE_CHANNELS)
        return false;
    LMStrip *s = &m->strip[strip];
    store_u32(&s->captureOffset, captureOffset);
    store_u32(&s->channels, channels);
    strip_snap_gains(s);   // pan law depends on the channel count
    if (channels == 0) strip_silence_meters(s);
    return true;
}

bool lm_mixer_solo_active(const LMMixer *m) {
    for (int i = 0; i < LM_MIXER_STRIPS; i++) {
        const LMStrip *s = &m->strip[i];
        if (load_u32(&s->channels) > 0 && lm_load_i32(&s->solo)) return true;
    }
    return false;
}

static void bus_meter(LMMixer *m, int b, uint32_t frames) {
    float peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0;
    int nch = b == LMBusSub ? 1 : 2;
    for (int c = 0; c < nch; c++) {
        const float *x = m->bus[b][c];
        for (uint32_t i = 0; i < frames; i++) {
            float a = fabsf(x[i]);
            if (a > peak) peak = a;
            if (a >= 1.0f) clips++;
            sumSq += x[i] * x[i];
        }
    }
    lm_meter_commit(&m->busMeter[b], peak, frames ? sumSq / (float)(frames * nch) : 0.0f, clips, frames,
                    m->sampleRate);
}

void lm_mixer_process(LMMixer *m, const AudioBufferList *capture, uint32_t frames) {
    if (m->maxFrames == 0) return;
    const uint32_t n = frames <= m->maxFrames ? frames : m->maxFrames;
    for (int b = 0; b < LM_MIXER_BUSES; b++)
        for (int c = 0; c < 2; c++)
            if (m->bus[b][c]) memset(m->bus[b][c], 0, n * sizeof(float));
    if (frames > m->maxFrames || frames == 0) return;

    // PFL mode crossfade (MON sends ↔ solo sum).
    const float soloTarget = lm_mixer_solo_active(m) ? 1.0f : 0.0f;
    float sm = m->soloMix;
    if (sm == soloTarget) {
        if (sm == 0.0f) memset(m->soloRamp, 0, frames * sizeof(float));
        else for (uint32_t i = 0; i < frames; i++) m->soloRamp[i] = sm;
    } else {
        for (uint32_t i = 0; i < frames; i++) { sm += (soloTarget - sm) * m->coef; m->soloRamp[i] = sm; }
        m->soloMix = snap(sm, soloTarget);
    }

    for (int i = 0; i < LM_MIXER_STRIPS; i++) {
        LMStrip *s = &m->strip[i];
        uint32_t nch = load_u32(&s->channels);
        if (nch == 0) continue;   // inactive: zero CPU (meters were silenced by set_source)
        strip_process(m, s, nch > 2 ? 2 : nch, capture, frames);
    }
    for (int b = 0; b < LM_MIXER_BUSES; b++) bus_meter(m, b, frames);
}

const float *lm_mixer_bus(const LMMixer *m, int32_t bus, int32_t channel) {
    if (bus < 0 || bus >= LM_MIXER_BUSES || channel < 0 || channel > 1) return NULL;
    return m->bus[bus][channel];
}

LMStrip *lm_mixer_strip(LMMixer *m, int32_t strip) {
    return (strip >= 0 && strip < LM_MIXER_STRIPS) ? &m->strip[strip] : NULL;
}

float lm_mixer_bus_peak(const LMMixer *m, int32_t bus) {
    return (bus >= 0 && bus < LM_MIXER_BUSES) ? lm_load_f(&m->busMeter[bus].peak) : 0.0f;
}
float lm_mixer_bus_rms(const LMMixer *m, int32_t bus) {
    return (bus >= 0 && bus < LM_MIXER_BUSES) ? lm_load_f(&m->busMeter[bus].rms) : 0.0f;
}
uint64_t lm_mixer_bus_clips(const LMMixer *m, int32_t bus) {
    return (bus >= 0 && bus < LM_MIXER_BUSES) ? lm_load_u64(&m->busMeter[bus].clips) : 0;
}

// MARK: - Strip parameters

void lm_strip_set_trim(LMStrip *s, float db) { lm_store_f(&s->trimDb, db); }
void lm_strip_set_invert(LMStrip *s, bool invert) { lm_store_i32(&s->invert, invert ? 1 : 0); }
void lm_strip_set_hpf(LMStrip *s, bool enabled, float freq) { lm_clean_set_hpf(&s->clean, enabled, freq); }
void lm_strip_set_gate(LMStrip *s, bool enabled, float thresholdDb, float rangeDb, float releaseMs) {
    lm_clean_set_gate(&s->clean, enabled, thresholdDb, rangeDb, releaseMs);
}
void lm_strip_set_precomp(LMStrip *s, bool enabled, float amount, bool fast, float outputDb) {
    lm_clean_set_precomp(&s->clean, enabled, amount, fast, outputDb);
}
void lm_strip_set_fs(LMStrip *s, bool assigned) {
    lm_fs_set_enabled(&s->fs, assigned);
    lm_store_i32(&s->fsAssigned, assigned ? 1 : 0);
}
void lm_strip_set_tune(LMStrip *s, bool assigned, int32_t key, int32_t scaleMask, float retuneMs, float amount,
                       float mix, bool hard) {
    lm_store_i32(&s->tuneAssigned, assigned ? 1 : 0);
    lm_tune_set(&s->tune, assigned, key, scaleMask, retuneMs, amount, mix, hard);
}
void lm_strip_set_peq_enabled(LMStrip *s, bool enabled) { lm_peq_set_enabled(&s->peq, enabled); }
void lm_strip_set_peq_band(LMStrip *s, int32_t band, bool enabled, int32_t type, float freq, float gainDb, float q) {
    lm_peq_set_band(&s->peq, band, enabled, type, freq, gainDb, q);
}
void lm_strip_set_comp(LMStrip *s, bool enabled, float thresholdDb, float ratio, float kneeDb, float attackMs,
                       float releaseMs, float makeupDb) {
    lm_comp_set(&s->comp, enabled, thresholdDb, ratio, kneeDb, attackMs, releaseMs, makeupDb);
}
void lm_strip_set_fader(LMStrip *s, float db, bool muted) {
    lm_store_f(&s->faderDb, db);
    lm_store_i32(&s->muted, muted ? 1 : 0);
}
void lm_strip_set_solo(LMStrip *s, bool solo) { lm_store_i32(&s->solo, solo ? 1 : 0); }
void lm_strip_set_balance(LMStrip *s, float balance) { lm_store_f(&s->balance, balance); }
void lm_strip_set_main(LMStrip *s, bool on) { lm_store_i32(&s->mainOn, on ? 1 : 0); }
void lm_strip_set_mon(LMStrip *s, float db, bool pre) {
    lm_store_f(&s->monDb, db);
    lm_store_i32(&s->monPre, pre ? 1 : 0);
}
void lm_strip_set_sub(LMStrip *s, float db, bool pre) {
    lm_store_f(&s->subDb, db);
    lm_store_i32(&s->subPre, pre ? 1 : 0);
}
void lm_strip_set_fx(LMStrip *s, float db, bool pre) {
    lm_store_f(&s->fxDb, db);
    lm_store_i32(&s->fxPre, pre ? 1 : 0);
}

LMFSStage *lm_strip_fs(LMStrip *s) { return &s->fs; }
LMTuneStage *lm_strip_tune(LMStrip *s) { return &s->tune; }
LMCleanStage *lm_strip_clean(LMStrip *s) { return &s->clean; }
LMCompStage *lm_strip_comp(LMStrip *s) { return &s->comp; }
LMPEQ *lm_strip_peq(LMStrip *s) { return &s->peq; }

uint32_t lm_strip_channels(const LMStrip *s) { return load_u32(&s->channels); }
float lm_strip_in_peak(const LMStrip *s) { return lm_load_f(&s->inMeter.peak); }
float lm_strip_in_rms(const LMStrip *s) { return lm_load_f(&s->inMeter.rms); }
uint64_t lm_strip_in_clips(const LMStrip *s) { return lm_load_u64(&s->inMeter.clips); }
float lm_strip_out_peak(const LMStrip *s) { return lm_load_f(&s->outMeter.peak); }
float lm_strip_out_rms(const LMStrip *s) { return lm_load_f(&s->outMeter.rms); }
uint64_t lm_strip_out_clips(const LMStrip *s) { return lm_load_u64(&s->outMeter.clips); }
float lm_strip_comp_reduction_db(const LMStrip *s) { return lm_comp_reduction_db(&s->comp); }
float lm_strip_precomp_reduction_db(const LMStrip *s) { return lm_clean_precomp_reduction_db(&s->clean); }
bool lm_strip_gate_open(const LMStrip *s) { return lm_clean_gate_open(&s->clean); }

// MARK: - Monitor stage

void lm_monitor_init(LMMonitorStage *s) {
    memset(s, 0, sizeof(*s));
    s->levelDb = 0.0f;
    lm_monitor_reset(s, 48000.0);
}

void lm_monitor_reset(LMMonitorStage *s, double sampleRate) {
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->coef = (float)(1.0 - exp(-1.0 / (0.010 * s->sampleRate)));
    s->muteStep = (float)(1.0 / (0.005 * s->sampleRate));
    s->relCoef = (float)(1.0 - exp(-1.0 / (0.050 * s->sampleRate)));
    s->ceiling = powf(10.0f, -1.0f / 20.0f);
    s->gain = db_lin_inf(lm_load_f(&s->levelDb));
    s->muteGain = (lm_load_i32(&s->muted) || lm_load_i32(&s->panic)) ? 0.0f : 1.0f;
    s->limGain = 1.0f;
    s->meter.meanSquare = 0.0f;
}

void lm_monitor_process(LMMonitorStage *s, float *l, float *r, uint32_t frames) {
    const float target = db_lin_inf(lm_load_f(&s->levelDb));
    const float muteTarget = (lm_load_i32(&s->muted) || lm_load_i32(&s->panic)) ? 0.0f : 1.0f;
    const float k = s->coef, step = s->muteStep, rel = s->relCoef, ceil = s->ceiling;
    float g = s->gain, mg = s->muteGain, lim = s->limGain, minLim = 1.0f, peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0;
    for (uint32_t i = 0; i < frames; i++) {
        g += (target - g) * k;
        if (mg < muteTarget) { mg += step; if (mg > muteTarget) mg = muteTarget; }
        else if (mg > muteTarget) { mg -= step; if (mg < muteTarget) mg = muteTarget; }
        const float gg = g * mg;
        float a = l ? l[i] * gg : 0.0f, b = r ? r[i] * gg : 0.0f;
        // Safety peak limiter: instant attack (never above the ceiling), 50 ms release.
        float pk = fmaxf(fabsf(a), fabsf(b));
        lim += (1.0f - lim) * rel;
        if (pk * lim > ceil) lim = ceil / pk;
        if (lim < minLim) minLim = lim;
        a *= lim; b *= lim;
        if (l) l[i] = a;
        if (r) r[i] = b;
        float o = fmaxf(fabsf(a), fabsf(b));
        if (o > peak) peak = o;
        if (pk > 1.0f) clips++;   // input would have clipped
        sumSq += 0.5f * (a * a + b * b);
    }
    s->gain = snap(g, target);
    s->muteGain = mg;
    s->limGain = lim > 0.999999f ? 1.0f : lim;
    lm_store_f(&s->reductionDb, 20.0f * log10f(minLim));
    lm_meter_commit(&s->meter, peak, frames ? sumSq / (float)frames : 0.0f, clips, frames, s->sampleRate);
}

void lm_monitor_set_level(LMMonitorStage *s, float db) { lm_store_f(&s->levelDb, db); }
void lm_monitor_set_muted(LMMonitorStage *s, bool muted) { lm_store_i32(&s->muted, muted ? 1 : 0); }
void lm_monitor_set_panic(LMMonitorStage *s, bool panic) { lm_store_i32(&s->panic, panic ? 1 : 0); }
float lm_monitor_peak(const LMMonitorStage *s) { return lm_load_f(&s->meter.peak); }
float lm_monitor_rms(const LMMonitorStage *s) { return lm_load_f(&s->meter.rms); }
uint64_t lm_monitor_clips(const LMMonitorStage *s) { return lm_load_u64(&s->meter.clips); }
float lm_monitor_reduction_db(const LMMonitorStage *s) { return lm_load_f(&s->reductionDb); }
