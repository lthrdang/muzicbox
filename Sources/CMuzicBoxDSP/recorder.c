#include "CMuzicBoxDSP.h"

#include <stdlib.h>
#include <sys/mman.h>
#include <string.h>

// See MBRecorder.h for the threads, the state machine and the memory ordering of every field.

_Static_assert((MB_REC_GAPS & (MB_REC_GAPS - 1)) == 0, "the gap queue size must be a power of two");
_Static_assert(MB_REC_CHANNELS == MB_REC_STRIPS * 2 + 2, "ring channels = strips x 2 + MIX x 2");
_Static_assert(MB_REC_CHANNELS <= 32, "armedMask is 32 bits");

#define REC_ALL_CHANNELS ((1u << MB_REC_CHANNELS) - 1u)

static inline uint64_t load_acq_u64(const uint64_t *p) { return __atomic_load_n(p, __ATOMIC_ACQUIRE); }
static inline void store_rel_u64(uint64_t *p, uint64_t v) { __atomic_store_n(p, v, __ATOMIC_RELEASE); }
static inline uint32_t load_acq_u32(const uint32_t *p) { return __atomic_load_n(p, __ATOMIC_ACQUIRE); }
static inline void store_rel_u32(uint32_t *p, uint32_t v) { __atomic_store_n(p, v, __ATOMIC_RELEASE); }
static inline uint64_t load_rlx_u64(const uint64_t *p) { return __atomic_load_n(p, __ATOMIC_RELAXED); }
static inline uint32_t load_rlx_u32(const uint32_t *p) { return __atomic_load_n(p, __ATOMIC_RELAXED); }

static inline bool state_cas(int32_t *p, int32_t from, int32_t to) {
    return __atomic_compare_exchange_n(p, &from, to, false, __ATOMIC_RELEASE, __ATOMIC_RELAXED);
}

// MARK: - Control (non-real-time)

void mb_rec_init(MBRecorder *r) { memset(r, 0, sizeof(*r)); }

/// Brings every page of the ring into memory (an idle ring may have been compressed or paged out),
/// so the IO thread does not fault on its first pass. Not real-time.
static void touch_pages(const MBRecorder *r) {
    const size_t bytes = (size_t)MB_REC_CHANNELS * r->capacity * sizeof(float);
    volatile const char *p = (volatile const char *)r->storage;
    char sink = 0;
    for (size_t i = 0; i < bytes; i += 4096) sink ^= p[i];
    (void)sink;
}

void mb_rec_deallocate(MBRecorder *r) {
    // Refused while a take is running: the IO thread would write through a freed pointer.
    if (__atomic_load_n(&r->state, __ATOMIC_ACQUIRE) != MBRecIdle) return;
    if (r->storage) munlock(r->storage, (size_t)MB_REC_CHANNELS * r->capacity * sizeof(float));
    free(r->storage);
    r->storage = NULL;
    r->capacity = 0;
    r->armedMask = 0;
}

bool mb_rec_allocate(MBRecorder *r, uint32_t capacityFrames) {
    if (__atomic_load_n(&r->state, __ATOMIC_ACQUIRE) != MBRecIdle) return false;
    mb_rec_deallocate(r);
    if (capacityFrames == 0) capacityFrames = MB_REC_DEFAULT_CAPACITY;
    if (capacityFrames > MB_REC_MAX_CAPACITY) return false;
    uint32_t cap = 16;
    while (cap < capacityFrames) cap <<= 1;
    const size_t bytes = (size_t)MB_REC_CHANNELS * cap * sizeof(float);
    float *p = (float *)calloc(1, bytes);
    if (!p) return false;
    // Write to every page now: calloc memory is mapped lazily, and the first write to a page must not
    // happen on the IO thread. Then pin the pages (best effort; mb_rec_arm re-touches them anyway).
    volatile char *touch = (volatile char *)p;
    for (size_t i = 0; i < bytes; i += 4096) touch[i] = 0;
    (void)mlock(p, bytes);
    r->storage = p;
    r->capacity = cap;
    return mb_rec_arm(r, 0, MBRecTapProcessed);
}

bool mb_rec_arm(MBRecorder *r, uint32_t channelMask, int32_t tap) {
    if (!r->storage || __atomic_load_n(&r->state, __ATOMIC_ACQUIRE) != MBRecIdle) return false;
    r->armedMask = channelMask & REC_ALL_CHANNELS;
    r->tap = tap == MBRecTapRaw ? MBRecTapRaw : MBRecTapProcessed;
    store_rel_u64(&r->writePos, 0);
    store_rel_u64(&r->readPos, 0);
    store_rel_u32(&r->gapWrite, 0);
    store_rel_u32(&r->gapRead, 0);
    __atomic_store_n(&r->droppedFrames, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&r->droppedCycles, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&r->tapMismatches, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&r->unwrittenCycles, 0, __ATOMIC_RELAXED);
    // cycOpen is NOT written here: an attached IO thread reads it at every tap even while Idle, and
    // it is already 0 on every route to Idle (init, the stop acknowledgement, halt). The other cycle
    // fields are only read by the IO thread inside a cycle it opened, i.e. after the next start.
    r->cycFrames = r->cycMask = 0;
    r->cycTap = r->cycMismatch = 0;
    memset(r->cycFilled, 0, sizeof(r->cycFilled));
    r->pendingGapPos = r->pendingGapLen = 0;
    touch_pages(r);
    return true;
}

bool mb_rec_start(MBRecorder *r) {
    if (!r->storage || r->armedMask == 0) return false;
    // The release store publishes the configuration and the reset positions to the IO thread.
    return state_cas(&r->state, MBRecIdle, MBRecActive);
}

bool mb_rec_stop(MBRecorder *r) { return state_cas(&r->state, MBRecActive, MBRecStopping); }

void mb_rec_halt(MBRecorder *r) {
    // No IO thread exists (caller's guarantee), so its private state is ours to close.
    r->cycOpen = 0;
    __atomic_store_n(&r->state, MBRecIdle, __ATOMIC_RELEASE);
}

int32_t mb_rec_state(const MBRecorder *r) { return __atomic_load_n(&r->state, __ATOMIC_ACQUIRE); }

bool mb_rec_take_final_gap(MBRecorder *r, MBRecGap *gap) {
    if (__atomic_load_n(&r->state, __ATOMIC_ACQUIRE) != MBRecIdle || r->pendingGapLen == 0) return false;
    if (gap) *gap = (MBRecGap){r->pendingGapPos, r->pendingGapLen};
    r->pendingGapLen = 0;
    return true;
}

uint32_t mb_rec_capacity(const MBRecorder *r) { return r->capacity; }
uint32_t mb_rec_armed_mask(const MBRecorder *r) { return r->armedMask; }

// MARK: - Producer (IO thread)

/// Moves the pending gap into the queue. False when the queue is full (the gap stays pending).
static bool gap_flush(MBRecorder *r) {
    if (r->pendingGapLen == 0) return true;
    const uint32_t w = load_rlx_u32(&r->gapWrite);   // only this thread writes it
    if (w - load_acq_u32(&r->gapRead) >= MB_REC_GAPS) return false;
    r->gaps[w & (MB_REC_GAPS - 1)] = (MBRecGap){r->pendingGapPos, r->pendingGapLen};
    store_rel_u32(&r->gapWrite, w + 1);
    r->pendingGapLen = 0;
    return true;
}

/// Writes `n` samples (NULL = zeros) of `channel` at absolute position `pos`, wrapping at the end.
static inline void ring_put(MBRecorder *r, uint32_t channel, uint64_t pos, const float *src, uint32_t n) {
    float *base = r->storage + (size_t)channel * r->capacity;
    const uint32_t at = (uint32_t)(pos & (r->capacity - 1));
    const uint32_t first = n < r->capacity - at ? n : r->capacity - at;
    if (src) {
        memcpy(base + at, src, first * sizeof(float));
        if (n > first) memcpy(base, src + first, (n - first) * sizeof(float));
    } else {
        memset(base + at, 0, first * sizeof(float));
        if (n > first) memset(base, 0, (n - first) * sizeof(float));
    }
}

void mb_rec_begin(MBRecorder *r, uint32_t frames) {
    const int32_t st = __atomic_load_n(&r->state, __ATOMIC_ACQUIRE);
    if (st != MBRecActive) {
        if (st == MBRecStopping) {
            // Acknowledge the stop: after this CAS the IO thread touches nothing until the next start.
            // A gap that does not fit stays in pendingGap* for mb_rec_take_final_gap.
            r->cycOpen = 0;
            gap_flush(r);
            state_cas(&r->state, MBRecStopping, MBRecIdle);
        }
        return;
    }
    r->cycOpen = 0;
    if (frames == 0) return;
    const uint64_t w = load_rlx_u64(&r->writePos);   // only this thread writes it while Active
    const uint64_t used = w - load_acq_u64(&r->readPos);
    // No audio may be published past an unpublished gap: a stuck gap drops the cycle as well.
    const bool flushed = gap_flush(r);
    if (!flushed || used > r->capacity || frames > r->capacity - used) {
        __atomic_fetch_add(&r->droppedFrames, frames, __ATOMIC_RELAXED);
        __atomic_fetch_add(&r->droppedCycles, 1, __ATOMIC_RELAXED);
        if (r->pendingGapLen == 0) r->pendingGapPos = w;
        r->pendingGapLen += frames;
        gap_flush(r);
        return;
    }
    r->cycFrames = frames;
    r->cycMask = r->armedMask;
    r->cycTap = r->tap;
    r->cycMismatch = 0;
    memset(r->cycFilled, 0, sizeof(r->cycFilled));
    r->cycOpen = 1;
}

int32_t mb_rec_cycle_tap(const MBRecorder *r) { return r->cycOpen ? r->cycTap : -1; }

void mb_rec_write(MBRecorder *r, uint32_t channel, const float *src, uint32_t frames) {
    if (!r->cycOpen || channel >= MB_REC_CHANNELS || !((r->cycMask >> channel) & 1u)) return;
    const uint32_t done = r->cycFilled[channel];
    const uint32_t room = r->cycFrames - done;
    const uint32_t n = frames < room ? frames : room;
    if (n < frames) r->cycMismatch = 1;
    if (n == 0) return;
    ring_put(r, channel, load_rlx_u64(&r->writePos) + done, src, n);
    r->cycFilled[channel] = done + n;
}

void mb_rec_commit(MBRecorder *r, bool complete) {
    if (!r->cycOpen) return;
    const uint64_t w = load_rlx_u64(&r->writePos);
    const uint32_t frames = r->cycFrames;
    bool unwritten = false;
    for (uint32_t c = 0; c < MB_REC_CHANNELS; c++) {
        if (!((r->cycMask >> c) & 1u)) continue;
        const uint32_t done = r->cycFilled[c];
        if (done >= frames) continue;
        ring_put(r, c, w + done, NULL, frames - done);
        if (done) r->cycMismatch = 1;
        else unwritten = true;
    }
    if (r->cycMismatch) __atomic_fetch_add(&r->tapMismatches, 1, __ATOMIC_RELAXED);
    if (complete && unwritten) __atomic_fetch_add(&r->unwrittenCycles, 1, __ATOMIC_RELAXED);
    r->cycOpen = 0;
    store_rel_u64(&r->writePos, w + frames);   // publishes the samples written above
}

// MARK: - Consumer

uint64_t mb_rec_write_pos(const MBRecorder *r) { return load_acq_u64(&r->writePos); }
uint64_t mb_rec_read_pos(const MBRecorder *r) { return load_rlx_u64(&r->readPos); }

uint32_t mb_rec_available(const MBRecorder *r) {
    return (uint32_t)(load_acq_u64(&r->writePos) - load_rlx_u64(&r->readPos));
}

uint32_t mb_rec_read(const MBRecorder *r, uint32_t channel, uint32_t offset, float *dst, uint32_t count) {
    if (!r->storage || channel >= MB_REC_CHANNELS) return 0;
    const uint64_t rd = load_rlx_u64(&r->readPos);   // only the consumer writes it
    const uint64_t avail = load_acq_u64(&r->writePos) - rd;
    if (offset >= avail) return 0;
    const uint32_t n = count < avail - offset ? count : (uint32_t)(avail - offset);
    const float *base = r->storage + (size_t)channel * r->capacity;
    const uint32_t at = (uint32_t)((rd + offset) & (r->capacity - 1));
    const uint32_t first = n < r->capacity - at ? n : r->capacity - at;
    memcpy(dst, base + at, first * sizeof(float));
    if (n > first) memcpy(dst + first, base, (n - first) * sizeof(float));
    return n;
}

void mb_rec_advance(MBRecorder *r, uint32_t count) {
    const uint64_t rd = load_rlx_u64(&r->readPos);
    const uint64_t avail = load_acq_u64(&r->writePos) - rd;
    store_rel_u64(&r->readPos, rd + (count < avail ? count : avail));
}

bool mb_rec_pop_gap(MBRecorder *r, MBRecGap *gap) {
    const uint32_t rd = load_rlx_u32(&r->gapRead);   // only the consumer writes it
    if (rd == load_acq_u32(&r->gapWrite)) return false;
    if (gap) *gap = r->gaps[rd & (MB_REC_GAPS - 1)];
    store_rel_u32(&r->gapRead, rd + 1);
    return true;
}

// MARK: - Counters

uint64_t mb_rec_dropped_frames(const MBRecorder *r) { return load_rlx_u64(&r->droppedFrames); }
uint64_t mb_rec_dropped_cycles(const MBRecorder *r) { return load_rlx_u64(&r->droppedCycles); }
uint64_t mb_rec_tap_mismatches(const MBRecorder *r) { return load_rlx_u64(&r->tapMismatches); }
uint64_t mb_rec_unwritten_cycles(const MBRecorder *r) { return load_rlx_u64(&r->unwrittenCycles); }
