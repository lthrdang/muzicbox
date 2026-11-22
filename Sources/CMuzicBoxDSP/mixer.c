#include "CMuzicBoxDSP.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

// See MBMixer.h for the signal flow and the routing choices.

static inline float db_lin_inf(float db) { return db <= -90.0f ? 0.0f : powf(10.0f, db / 20.0f); }
static inline float clampf(float v, float lo, float hi) { return v < lo ? lo : (v > hi ? hi : v); }
static inline uint32_t load_u32(const uint32_t *p) { return __atomic_load_n(p, __ATOMIC_RELAXED); }
static inline void store_u32(uint32_t *p, uint32_t v) { __atomic_store_n(p, v, __ATOMIC_RELAXED); }
static inline float snap(float g, float t) { return fabsf(g - t) < 1e-6f ? t : g; }

// MARK: - Strip

typedef struct {
    float trim, fader, panL, panR, main, mon, monPre, sub, subPre, rev, revPre, echo, echoPre, solo;
} StripTargets;

static StripTargets strip_targets(const MBStrip *s, uint32_t channels) {
    StripTargets t;
    t.trim = db_lin_inf(mb_load_f(&s->trimDb)) * (mb_load_i32(&s->invert) ? -1.0f : 1.0f);
    t.fader = mb_load_i32(&s->muted) ? 0.0f : db_lin_inf(mb_load_f(&s->faderDb));
    float bal = clampf(mb_load_f(&s->balance), -1.0f, 1.0f);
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
    t.main = mb_load_i32(&s->mainOn) ? 1.0f : 0.0f;
    t.mon = db_lin_inf(mb_load_f(&s->monDb));
    t.monPre = mb_load_i32(&s->monPre) ? 1.0f : 0.0f;
    t.sub = db_lin_inf(mb_load_f(&s->subDb));
    t.subPre = mb_load_i32(&s->subPre) ? 1.0f : 0.0f;
    t.rev = db_lin_inf(mb_load_f(&s->revDb));
    t.revPre = mb_load_i32(&s->revPre) ? 1.0f : 0.0f;
    t.echo = db_lin_inf(mb_load_f(&s->echoDb));
    t.echoPre = mb_load_i32(&s->echoPre) ? 1.0f : 0.0f;
    t.solo = mb_load_i32(&s->solo) ? 1.0f : 0.0f;
    return t;
}

static void strip_snap_gains(MBStrip *s) {
    StripTargets t = strip_targets(s, load_u32(&s->channels));
    s->gTrim = t.trim; s->gFader = t.fader; s->gPanL = t.panL; s->gPanR = t.panR; s->gMain = t.main;
    s->gMon = t.mon; s->gMonPre = t.monPre; s->gSub = t.sub; s->gSubPre = t.subPre;
    s->gRev = t.rev; s->gRevPre = t.revPre; s->gEcho = t.echo; s->gEchoPre = t.echoPre; s->gSolo = t.solo;
}

static void strip_init(MBStrip *s) {
    memset(s, 0, sizeof(*s));
    mb_clean_init(&s->clean);
    mb_fs_init(&s->fs);
    mb_tune_init(&s->tune);
    mb_peq_init(&s->peq);
    mb_comp_init(&s->comp);
    // A new strip is neutral: every processor off, unity fader, centred, on MAIN, no aux sends.
    s->clean.hpfEnabled = 0;
    s->clean.gateEnabled = 0;
    s->clean.preEnabled = 0;
    s->fs.enabled = 0;
    s->tune.enabled = 0;
    s->comp.enabled = 0;
    s->mainOn = 1;
    s->monDb = s->subDb = s->revDb = s->echoDb = -120.0f;
    s->monPre = 1;   // MON default pre-fader, SUB/REVERB/ECHO post-fader
    strip_snap_gains(s);
}

static void strip_deallocate(MBStrip *s) {
    mb_clean_deallocate(&s->clean);
    mb_fs_deallocate(&s->fs);
    mb_tune_deallocate(&s->tune);
    mb_comp_deallocate(&s->comp);
    free(s->buf[0]);
    free(s->buf[1]);
    free(s->abl);
    s->buf[0] = s->buf[1] = NULL;
    s->abl = NULL;
}

static bool strip_allocate(MBStrip *s, uint32_t maxFrames, double sr) {
    strip_deallocate(s);
    s->buf[0] = (float *)calloc(maxFrames, sizeof(float));
    s->buf[1] = (float *)calloc(maxFrames, sizeof(float));
    s->abl = (AudioBufferList *)calloc(1, offsetof(AudioBufferList, mBuffers) + 2 * sizeof(AudioBuffer));
    if (!s->buf[0] || !s->buf[1] || !s->abl) return false;
    if (!mb_clean_allocate(&s->clean, 2, 2, maxFrames, sr)) return false;
    if (!mb_fs_allocate(&s->fs, 2, 2, maxFrames, sr)) return false;
    if (!mb_tune_allocate(&s->tune, 2, 2, maxFrames, sr)) return false;
    if (!mb_comp_allocate(&s->comp, 2, 2, maxFrames, sr)) return false;
    mb_peq_reset(&s->peq, sr);
    s->tuneRan = s->compRan = 0;
    s->inMeter.meanSquare = s->outMeter.meanSquare = 0.0f;
    strip_snap_gains(s);
    return true;
}

static void strip_silence_meters(MBStrip *s) {
    mb_store_f(&s->inMeter.peak, 0.0f);
    mb_store_f(&s->inMeter.rms, 0.0f);
    mb_store_f(&s->outMeter.peak, 0.0f);
    mb_store_f(&s->outMeter.rms, 0.0f);
    s->inMeter.meanSquare = s->outMeter.meanSquare = 0.0f;
}

static bool fs_ramping(const MBFSStage *fs) {
    for (int k = 0; k < MB_FS_SLOTS; k++)
        if (fs->currentDb[k] < -0.01f) return true;
    return false;
}

_Static_assert(MB_REC_STRIPS == MB_MIXER_STRIPS, "the recorder channel map covers every strip");

/// Copies the strip's working buffers into its recorder channels (mono: left channel only).
static inline void strip_record(MBRecorder *rec, const MBMixer *m, const MBStrip *s, uint32_t nch, uint32_t frames) {
    const uint32_t i = (uint32_t)(s - m->strip);
    mb_rec_write(rec, mb_rec_strip_channel(i, 0), s->buf[0], frames);
    if (nch > 1) mb_rec_write(rec, mb_rec_strip_channel(i, 1), s->buf[1], frames);
}

/// `rec` is the recorder with an open cycle whose strip tap is `recTap`, or NULL.
static void strip_process(MBMixer *m, MBStrip *s, uint32_t nch, const AudioBufferList *cap, uint32_t frames,
                          MBRecorder *rec, int32_t recTap) {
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
        mb_meter_commit(&s->inMeter, peak, frames ? sumSq / (float)(frames * nch) : 0.0f, clips, frames, sr);
    }

    // 1b. Key tap: post-trim, before every kernel, fader and mute (mono as is, stereo as (L+R)/2).
    if (mb_load_i32(&s->keySource) && m->keyTap.mix) {
        float *mix = m->keyTap.mix;
        if (nch > 1) for (uint32_t i = 0; i < frames; i++) mix[i] += 0.5f * (x0[i] + x1[i]);
        else for (uint32_t i = 0; i < frames; i++) mix[i] += x0[i];
    }
    // 1c. Recorder raw tap: the same point, each channel on its own.
    if (rec && recTap == MBRecTapRaw) strip_record(rec, m, s, nch, frames);

    // 2. Kernels, in place on the strip buffers.
    AudioBufferList *abl = s->abl;
    abl->mNumberBuffers = nch;
    for (uint32_t c = 0; c < nch; c++) {
        abl->mBuffers[c].mNumberChannels = 1;
        abl->mBuffers[c].mDataByteSize = frames * sizeof(float);
        abl->mBuffers[c].mData = s->buf[c];
    }
    mb_clean_process(&s->clean, abl, abl, frames);
    if (mb_load_i32(&s->fsAssigned) || fs_ramping(&s->fs)) mb_fs_process(&s->fs, abl, abl, frames);
    {
        bool tune = mb_load_i32(&s->tune.enabled) || s->tune.wet > 0.0f;
        if (tune || s->tuneRan) mb_tune_process(&s->tune, abl, abl, frames);
        s->tuneRan = tune;
    }
    mb_peq_process(&s->peq, x0, nch > 1 ? x1 : NULL, frames);
    {
        bool comp = mb_load_i32(&s->comp.enabled) || s->comp.bypassMix < 1.0f;
        if (comp) mb_comp_process(&s->comp, abl, abl, frames);
        else if (s->compRan) mb_store_f(&s->comp.reductionDb, 0.0f);
        s->compRan = comp;
    }
    // 2b. Recorder processed tap: after every kernel, before balance/pan, fader and mute.
    if (rec && recTap == MBRecTapProcessed) strip_record(rec, m, s, nch, frames);

    // 3. Balance/pan → pre tap → fader/mute → post tap → sends and meter.
    const bool stereo = nch > 1;
    float *mainL = m->bus[MBBusMain][0], *mainR = m->bus[MBBusMain][1];
    float *monL = m->bus[MBBusMon][0], *monR = m->bus[MBBusMon][1];
    float *sub = m->bus[MBBusSub][0];
    float *revL = m->bus[MBBusReverb][0], *revR = m->bus[MBBusReverb][1];
    float *echoL = m->bus[MBBusEcho][0], *echoR = m->bus[MBBusEcho][1];
    const float *solo = m->soloRamp;
    float gF = s->gFader, gPL = s->gPanL, gPR = s->gPanR, gMain = s->gMain, gMon = s->gMon, gMonPre = s->gMonPre;
    float gSub = s->gSub, gSubPre = s->gSubPre, gSolo = s->gSolo;
    float gRev = s->gRev, gRevPre = s->gRevPre, gEcho = s->gEcho, gEchoPre = s->gEchoPre;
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
        gRev += (t.rev - gRev) * k;
        gRevPre += (t.revPre - gRevPre) * k;
        gEcho += (t.echo - gEcho) * k;
        gEchoPre += (t.echoPre - gEchoPre) * k;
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

        revL[i] += (ol + (pl - ol) * gRevPre) * gRev;
        revR[i] += (or_ + (pr - or_) * gRevPre) * gRev;
        echoL[i] += (ol + (pl - ol) * gEchoPre) * gEcho;
        echoR[i] += (or_ + (pr - or_) * gEchoPre) * gEcho;

        float al = fabsf(ol), ar = fabsf(or_);
        float mx = al > ar ? al : ar;
        if (mx > peak) peak = mx;
        if (mx >= 1.0f) clips++;
        sumSq += 0.5f * (ol * ol + or_ * or_);
    }
    s->gFader = snap(gF, t.fader); s->gPanL = snap(gPL, t.panL); s->gPanR = snap(gPR, t.panR);
    s->gMain = snap(gMain, t.main); s->gMon = snap(gMon, t.mon); s->gMonPre = snap(gMonPre, t.monPre);
    s->gSub = snap(gSub, t.sub); s->gSubPre = snap(gSubPre, t.subPre);
    s->gRev = snap(gRev, t.rev); s->gRevPre = snap(gRevPre, t.revPre);
    s->gEcho = snap(gEcho, t.echo); s->gEchoPre = snap(gEchoPre, t.echoPre); s->gSolo = snap(gSolo, t.solo);
    mb_meter_commit(&s->outMeter, peak, frames ? sumSq / (float)frames : 0.0f, clips, frames, sr);
}

// MARK: - Key tap

/// Clears the ring and the filter, and computes the anti-alias coefficients. Not real-time.
static void key_tap_reset(MBMixer *m) {
    MBKeyTap *t = &m->keyTap;
    memset(t->ring, 0, sizeof(t->ring));
    __atomic_store_n(&t->writePos, 0, __ATOMIC_RELEASE);
    // 4th-order Butterworth = two sections with Q = 1/(2cos(π/8)) and 1/(2cos(3π/8)).
    t->lp[0] = mb_biquad_lowpass(m->sampleRate, 4500.0, 0.54119610);
    t->lp[1] = mb_biquad_lowpass(m->sampleRate, 4500.0, 1.30656296);
    memset(t->z, 0, sizeof(t->z));
    t->phase = 0;
}

/// Low-passes the scratch mix, keeps every MB_KEY_DECIMATION-th sample, writes it into the ring and
/// publishes the write position. Real-time safe (no allocation, locks or logging).
static void key_tap_commit(MBMixer *m, uint32_t frames) {
    MBKeyTap *t = &m->keyTap;
    const float *mix = t->mix;
    const MBBiquadCoefs k0 = t->lp[0], k1 = t->lp[1];
    float a1 = t->z[0][0], a2 = t->z[0][1], b1 = t->z[1][0], b2 = t->z[1][1];
    uint32_t phase = t->phase;
    const uint64_t wp = t->writePos;
    uint64_t w = wp;
    for (uint32_t i = 0; i < frames; i++) {
        const float x = mix[i];
        float y = k0.b0 * x + a1;
        a1 = k0.b1 * x - k0.a1 * y + a2;
        a2 = k0.b2 * x - k0.a2 * y;
        const float x2 = y;
        y = k1.b0 * x2 + b1;
        b1 = k1.b1 * x2 - k1.a1 * y + b2;
        b2 = k1.b2 * x2 - k1.a2 * y;
        if (++phase == MB_KEY_DECIMATION) {
            phase = 0;
            t->ring[w & (MB_KEY_RING - 1)] = y;
            w++;
        }
    }
    // Flush denormals (the filter rings out to zero when no strip feeds the tap).
    if (fabsf(a1) < 1e-20f) a1 = 0.0f;
    if (fabsf(a2) < 1e-20f) a2 = 0.0f;
    if (fabsf(b1) < 1e-20f) b1 = 0.0f;
    if (fabsf(b2) < 1e-20f) b2 = 0.0f;
    t->z[0][0] = a1; t->z[0][1] = a2; t->z[1][0] = b1; t->z[1][1] = b2;
    t->phase = phase;
    __atomic_store_n(&t->writePos, w, __ATOMIC_RELEASE);
}

uint64_t mb_mixer_key_write_pos(const MBMixer *m) { return __atomic_load_n(&m->keyTap.writePos, __ATOMIC_ACQUIRE); }

void mb_mixer_key_read(const MBMixer *m, uint64_t from, float *dst, uint32_t count) {
    for (uint32_t i = 0; i < count; i++) dst[i] = m->keyTap.ring[(from + i) & (MB_KEY_RING - 1)];
}

double mb_mixer_key_rate(const MBMixer *m) { return m->sampleRate / MB_KEY_DECIMATION; }

// MARK: - Mixer

void mb_mixer_init(MBMixer *m) {
    memset(m, 0, sizeof(*m));
    m->sampleRate = 48000.0;
    for (int i = 0; i < MB_MIXER_STRIPS; i++) strip_init(&m->strip[i]);
}

void mb_mixer_deallocate(MBMixer *m) {
    for (int i = 0; i < MB_MIXER_STRIPS; i++) strip_deallocate(&m->strip[i]);
    free(m->keyTap.mix);
    m->keyTap.mix = NULL;
    for (int b = 0; b < MB_MIXER_BUSES; b++)
        for (int c = 0; c < 2; c++) { free(m->bus[b][c]); m->bus[b][c] = NULL; }
    free(m->soloRamp);
    m->soloRamp = NULL;
    m->maxFrames = 0;
}

bool mb_mixer_allocate(MBMixer *m, uint32_t maxFrames, double sampleRate) {
    mb_mixer_deallocate(m);
    if (maxFrames == 0) return false;
    m->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    m->coef = (float)(1.0 - exp(-1.0 / (0.010 * m->sampleRate)));
    bool ok = true;
    for (int b = 0; b < MB_MIXER_BUSES; b++)
        for (int c = 0; c < 2; c++) {
            if (b == MBBusSub && c == 1) continue;
            m->bus[b][c] = (float *)calloc(maxFrames, sizeof(float));
            ok = ok && m->bus[b][c];
        }
    m->soloRamp = (float *)calloc(maxFrames, sizeof(float));
    ok = ok && m->soloRamp;
    m->keyTap.mix = (float *)calloc(maxFrames, sizeof(float));
    ok = ok && m->keyTap.mix;
    for (int i = 0; i < MB_MIXER_STRIPS && ok; i++) ok = strip_allocate(&m->strip[i], maxFrames, m->sampleRate);
    if (!ok) { mb_mixer_deallocate(m); return false; }
    m->maxFrames = maxFrames;
    key_tap_reset(m);
    m->soloMix = mb_mixer_solo_active(m) ? 1.0f : 0.0f;
    for (int b = 0; b < MB_MIXER_BUSES; b++) m->busMeter[b].meanSquare = 0.0f;
    return true;
}

bool mb_mixer_set_source(MBMixer *m, int32_t strip, uint32_t captureOffset, uint32_t channels) {
    if (strip < 0 || strip >= MB_MIXER_STRIPS || channels > 2 || captureOffset + channels > MB_MAX_CAPTURE_CHANNELS)
        return false;
    MBStrip *s = &m->strip[strip];
    store_u32(&s->captureOffset, captureOffset);
    store_u32(&s->channels, channels);
    strip_snap_gains(s);   // pan law depends on the channel count
    if (channels == 0) strip_silence_meters(s);
    return true;
}

bool mb_mixer_solo_active(const MBMixer *m) {
    for (int i = 0; i < MB_MIXER_STRIPS; i++) {
        const MBStrip *s = &m->strip[i];
        if (load_u32(&s->channels) > 0 && mb_load_i32(&s->solo)) return true;
    }
    return false;
}

static void bus_meter(MBMixer *m, int b, uint32_t frames) {
    float peak = 0.0f, sumSq = 0.0f;
    uint32_t clips = 0;
    int nch = b == MBBusSub ? 1 : 2;
    for (int c = 0; c < nch; c++) {
        const float *x = m->bus[b][c];
        for (uint32_t i = 0; i < frames; i++) {
            float a = fabsf(x[i]);
            if (a > peak) peak = a;
            if (a >= 1.0f) clips++;
            sumSq += x[i] * x[i];
        }
    }
    mb_meter_commit(&m->busMeter[b], peak, frames ? sumSq / (float)(frames * nch) : 0.0f, clips, frames,
                    m->sampleRate);
}

void mb_mixer_process(MBMixer *m, const AudioBufferList *capture, uint32_t frames) {
    if (m->maxFrames == 0) return;
    const uint32_t n = frames <= m->maxFrames ? frames : m->maxFrames;
    for (int b = 0; b < MB_MIXER_BUSES; b++)
        for (int c = 0; c < 2; c++)
            if (m->bus[b][c]) memset(m->bus[b][c], 0, n * sizeof(float));
    if (frames > m->maxFrames || frames == 0) return;

    // PFL mode crossfade (MON sends ↔ solo sum).
    const float soloTarget = mb_mixer_solo_active(m) ? 1.0f : 0.0f;
    float sm = m->soloMix;
    if (sm == soloTarget) {
        if (sm == 0.0f) memset(m->soloRamp, 0, frames * sizeof(float));
        else for (uint32_t i = 0; i < frames; i++) m->soloRamp[i] = sm;
    } else {
        for (uint32_t i = 0; i < frames; i++) { sm += (soloTarget - sm) * m->coef; m->soloRamp[i] = sm; }
        m->soloMix = snap(sm, soloTarget);
    }

    // Recorder: resolved once per block. No recorder, or no open cycle (idle, or the cycle was
    // dropped) → the strips skip their taps.
    MBRecorder *rec = __atomic_load_n(&m->recorder, __ATOMIC_ACQUIRE);
    const int32_t recTap = rec ? mb_rec_cycle_tap(rec) : -1;
    if (recTap < 0) rec = NULL;

    memset(m->keyTap.mix, 0, frames * sizeof(float));
    for (int i = 0; i < MB_MIXER_STRIPS; i++) {
        MBStrip *s = &m->strip[i];
        uint32_t nch = load_u32(&s->channels);
        if (nch == 0) continue;   // inactive: zero CPU (meters were silenced by set_source)
        strip_process(m, s, nch > 2 ? 2 : nch, capture, frames, rec, recTap);
    }
    key_tap_commit(m, frames);
    for (int b = 0; b < MB_MIXER_BUSES; b++) bus_meter(m, b, frames);
}

void mb_mixer_set_recorder(MBMixer *m, MBRecorder *recorder) {
    __atomic_store_n(&m->recorder, recorder, __ATOMIC_RELEASE);
}

const float *mb_mixer_bus(const MBMixer *m, int32_t bus, int32_t channel) {
    if (bus < 0 || bus >= MB_MIXER_BUSES || channel < 0 || channel > 1) return NULL;
    return m->bus[bus][channel];
}

MBStrip *mb_mixer_strip(MBMixer *m, int32_t strip) {
    return (strip >= 0 && strip < MB_MIXER_STRIPS) ? &m->strip[strip] : NULL;
}

float mb_mixer_bus_peak(const MBMixer *m, int32_t bus) {
    return (bus >= 0 && bus < MB_MIXER_BUSES) ? mb_load_f(&m->busMeter[bus].peak) : 0.0f;
}
float mb_mixer_bus_rms(const MBMixer *m, int32_t bus) {
    return (bus >= 0 && bus < MB_MIXER_BUSES) ? mb_load_f(&m->busMeter[bus].rms) : 0.0f;
}
uint64_t mb_mixer_bus_clips(const MBMixer *m, int32_t bus) {
    return (bus >= 0 && bus < MB_MIXER_BUSES) ? mb_load_u64(&m->busMeter[bus].clips) : 0;
}

// MARK: - Strip parameters

void mb_strip_set_trim(MBStrip *s, float db) { mb_store_f(&s->trimDb, db); }
void mb_strip_set_invert(MBStrip *s, bool invert) { mb_store_i32(&s->invert, invert ? 1 : 0); }
void mb_strip_set_hpf(MBStrip *s, bool enabled, float freq) { mb_clean_set_hpf(&s->clean, enabled, freq); }
void mb_strip_set_gate(MBStrip *s, bool enabled, float thresholdDb, float rangeDb, float releaseMs) {
    mb_clean_set_gate(&s->clean, enabled, thresholdDb, rangeDb, releaseMs);
}
void mb_strip_set_precomp(MBStrip *s, bool enabled, float amount, bool fast, float outputDb) {
    mb_clean_set_precomp(&s->clean, enabled, amount, fast, outputDb);
}
void mb_strip_set_fs(MBStrip *s, bool assigned) {
    mb_fs_set_enabled(&s->fs, assigned);
    mb_store_i32(&s->fsAssigned, assigned ? 1 : 0);
}
void mb_strip_set_tune(MBStrip *s, bool assigned, int32_t key, int32_t scaleMask, float retuneMs, float amount,
                       float mix, bool hard) {
    mb_store_i32(&s->tuneAssigned, assigned ? 1 : 0);
    mb_tune_set(&s->tune, assigned, key, scaleMask, retuneMs, amount, mix, hard);
}
void mb_strip_set_peq_enabled(MBStrip *s, bool enabled) { mb_peq_set_enabled(&s->peq, enabled); }
void mb_strip_set_peq_band(MBStrip *s, int32_t band, bool enabled, int32_t type, float freq, float gainDb, float q) {
    mb_peq_set_band(&s->peq, band, enabled, type, freq, gainDb, q);
}
void mb_strip_set_comp(MBStrip *s, bool enabled, float thresholdDb, float ratio, float kneeDb, float attackMs,
                       float releaseMs, float makeupDb) {
    mb_comp_set(&s->comp, enabled, thresholdDb, ratio, kneeDb, attackMs, releaseMs, makeupDb);
}
void mb_strip_set_fader(MBStrip *s, float db, bool muted) {
    mb_store_f(&s->faderDb, db);
    mb_store_i32(&s->muted, muted ? 1 : 0);
}
void mb_strip_set_solo(MBStrip *s, bool solo) { mb_store_i32(&s->solo, solo ? 1 : 0); }
void mb_strip_set_key_source(MBStrip *s, bool on) { mb_store_i32(&s->keySource, on ? 1 : 0); }
void mb_strip_set_balance(MBStrip *s, float balance) { mb_store_f(&s->balance, balance); }
void mb_strip_set_main(MBStrip *s, bool on) { mb_store_i32(&s->mainOn, on ? 1 : 0); }
void mb_strip_set_mon(MBStrip *s, float db, bool pre) {
    mb_store_f(&s->monDb, db);
    mb_store_i32(&s->monPre, pre ? 1 : 0);
}
void mb_strip_set_sub(MBStrip *s, float db, bool pre) {
    mb_store_f(&s->subDb, db);
    mb_store_i32(&s->subPre, pre ? 1 : 0);
}
void mb_strip_set_reverb(MBStrip *s, float db, bool pre) {
    mb_store_f(&s->revDb, db);
    mb_store_i32(&s->revPre, pre ? 1 : 0);
}
void mb_strip_set_echo(MBStrip *s, float db, bool pre) {
    mb_store_f(&s->echoDb, db);
    mb_store_i32(&s->echoPre, pre ? 1 : 0);
}

MBFSStage *mb_strip_fs(MBStrip *s) { return &s->fs; }
MBTuneStage *mb_strip_tune(MBStrip *s) { return &s->tune; }
MBCleanStage *mb_strip_clean(MBStrip *s) { return &s->clean; }
MBCompStage *mb_strip_comp(MBStrip *s) { return &s->comp; }
MBPEQ *mb_strip_peq(MBStrip *s) { return &s->peq; }

uint32_t mb_strip_channels(const MBStrip *s) { return load_u32(&s->channels); }
float mb_strip_in_peak(const MBStrip *s) { return mb_load_f(&s->inMeter.peak); }
float mb_strip_in_rms(const MBStrip *s) { return mb_load_f(&s->inMeter.rms); }
uint64_t mb_strip_in_clips(const MBStrip *s) { return mb_load_u64(&s->inMeter.clips); }
float mb_strip_out_peak(const MBStrip *s) { return mb_load_f(&s->outMeter.peak); }
float mb_strip_out_rms(const MBStrip *s) { return mb_load_f(&s->outMeter.rms); }
uint64_t mb_strip_out_clips(const MBStrip *s) { return mb_load_u64(&s->outMeter.clips); }
float mb_strip_comp_reduction_db(const MBStrip *s) { return mb_comp_reduction_db(&s->comp); }
float mb_strip_precomp_reduction_db(const MBStrip *s) { return mb_clean_precomp_reduction_db(&s->clean); }
bool mb_strip_gate_open(const MBStrip *s) { return mb_clean_gate_open(&s->clean); }

// MARK: - Monitor stage

void mb_monitor_init(MBMonitorStage *s) {
    memset(s, 0, sizeof(*s));
    s->levelDb = 0.0f;
    mb_monitor_reset(s, 48000.0);
}

void mb_monitor_reset(MBMonitorStage *s, double sampleRate) {
    s->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    s->coef = (float)(1.0 - exp(-1.0 / (0.010 * s->sampleRate)));
    s->muteStep = (float)(1.0 / (0.005 * s->sampleRate));
    s->relCoef = (float)(1.0 - exp(-1.0 / (0.050 * s->sampleRate)));
    s->ceiling = powf(10.0f, -1.0f / 20.0f);
    s->gain = db_lin_inf(mb_load_f(&s->levelDb));
    s->muteGain = (mb_load_i32(&s->muted) || mb_load_i32(&s->panic)) ? 0.0f : 1.0f;
    s->limGain = 1.0f;
    s->meter.meanSquare = 0.0f;
}

void mb_monitor_process(MBMonitorStage *s, float *l, float *r, uint32_t frames) {
    const float target = db_lin_inf(mb_load_f(&s->levelDb));
    const float muteTarget = (mb_load_i32(&s->muted) || mb_load_i32(&s->panic)) ? 0.0f : 1.0f;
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
    mb_store_f(&s->reductionDb, 20.0f * log10f(minLim));
    mb_meter_commit(&s->meter, peak, frames ? sumSq / (float)frames : 0.0f, clips, frames, s->sampleRate);
}

void mb_monitor_set_level(MBMonitorStage *s, float db) { mb_store_f(&s->levelDb, db); }
void mb_monitor_set_muted(MBMonitorStage *s, bool muted) { mb_store_i32(&s->muted, muted ? 1 : 0); }
void mb_monitor_set_panic(MBMonitorStage *s, bool panic) { mb_store_i32(&s->panic, panic ? 1 : 0); }
float mb_monitor_peak(const MBMonitorStage *s) { return mb_load_f(&s->meter.peak); }
float mb_monitor_rms(const MBMonitorStage *s) { return mb_load_f(&s->meter.rms); }
uint64_t mb_monitor_clips(const MBMonitorStage *s) { return mb_load_u64(&s->meter.clips); }
float mb_monitor_reduction_db(const MBMonitorStage *s) { return mb_load_f(&s->reductionDb); }
