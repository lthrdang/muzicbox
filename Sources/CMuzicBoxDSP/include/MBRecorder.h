// Recorder ring: the real-time side of audio recording. Real-time C.
//
// One shared ring holds a whole take: up to MB_REC_CHANNELS planar float channels with ONE write
// position and ONE read position for all of them. Every source is therefore sample-aligned by
// construction, and an overrun removes the same frames from every channel.
//
// Fixed channel map:
//   strip i (0 … 7)  → ring channels 2i (left, or the mono signal) and 2i+1 (right, stereo strips only)
//   MIX              → ring channels 16 (left) and 17 (right)
//
// Threads:
// - Producer = the IO thread (mb_io_render). Per IO cycle: mb_rec_begin reserves `frames` frames or
//   drops the cycle; the tap points call mb_rec_write; mb_rec_commit zero-fills what no tap wrote and
//   publishes the write position. None of these allocates, locks, logs or leaves plain C.
// - Consumer = one non-real-time thread: mb_rec_write_pos / mb_rec_available / mb_rec_read /
//   mb_rec_advance / mb_rec_pop_gap.
// - Control = non-real-time (may be the consumer thread): allocate, arm, start, stop, halt.
//
// Tap points (see mixer.c and stages.c):
// - Strip, MBRecTapRaw: right after trim/polarity, where the key tap reads; before every kernel.
// - Strip, MBRecTapProcessed: after HPF/gate/FS/tune/EQ/compressor, BEFORE balance/pan, fader and mute.
//   A muted strip still records at full level (a console direct out).
// - MIX: the input of mb_output_process, i.e. after the limiter and before master volume, MUTE ALL,
//   the restart fade-in and the safety clamp.
//
// Cross-thread fields and their memory ordering:
//   state        control: CAS (release) · IO thread: acquire load once per cycle, CAS 2→0 (release)
//   writePos     IO thread: release store in commit · consumer: acquire load
//   readPos      consumer: release store in advance · IO thread: acquire load in begin
//   gapWrite     IO thread: release store after the slot is written · consumer: acquire load
//   gapRead      consumer: release store · IO thread: acquire load
//   counters     IO thread: relaxed fetch-add · anyone: relaxed load
// The configuration (armedMask, tap) and the IO thread's private fields are plain: they are written by
// mb_rec_arm only while the recorder is Idle and reach the IO thread through the release store of
// state = Active; the IO thread's last writes reach control through its release CAS back to Idle.
// cycOpen is the one private field the IO thread also reads while Idle (every tap checks it), so no
// other thread writes it while an IO thread may run: only mb_rec_init (before attaching) and
// mb_rec_halt (no IO thread) do.
//
// Attachment pointers (MBIO.recorder, MBMixer.recorder, MBOutputStage.recorder; set with
// mb_io_set_recorder, mb_mixer_set_recorder, mb_output_set_recorder): release store by control, acquire
// load by the IO thread, once per cycle or block, so an initialised recorder may be attached while the
// AUHAL runs (the release store publishes mb_rec_init's writes). The pointee must outlive the attachment. Attach before the take starts; detach only while the recorder is Idle or the
// AUHAL is stopped (a pointer swapped mid-take would leave that tap's channels zero-filled).
//
// State machine and quiescence:
//   Idle ──mb_rec_start──▶ Active ──mb_rec_stop──▶ Stopping ──(IO thread, next cycle)──▶ Idle
// The IO thread acknowledges a stop at the start of its next cycle: it opens no cycle, flushes a
// pending gap if the queue has room, and moves Stopping → Idle. Once control reads Idle, the IO thread
// writes no recorder field and reads only `state` (one atomic load per cycle) and its own cycOpen flag
// (a plain read per tap point); the write position is final, and mb_rec_arm is legal. If the IO thread is not running (AUHAL stopped or
// disposed, device lost) the acknowledgement never comes: the caller waits with a timeout, makes sure
// the AUHAL is stopped (AudioOutputUnitStop has returned), then calls mb_rec_halt.
// A take must not span an engine restart: stop or halt it before the AUHAL is disposed.
//
// Overruns: a cycle that does not fit (the consumer is behind by the whole ring) is dropped for every
// channel, counted (droppedFrames, droppedCycles) and reported as a gap event {position, length}:
// "`length` frames are missing right before ring position `position`". The write position does not
// advance over a gap, so file position = ring position + the lengths of all gaps before it. While a
// gap cannot be queued (queue full) further cycles are dropped too, so no audio is ever published past
// an unpublished gap.
//
// Consumer round (keeps every file aligned):
//   1. n = mb_rec_available(); use this ONE count for every channel in this round.
//   2. Pop every queued gap. Gap positions never decrease. A gap with position < readPos + n was
//      queued before those frames were published, so it is always visible here. A gap with position
//      == readPos + n is appended after this round's audio; if it only becomes visible next round it
//      is then at the read position and goes before any audio. A gap with a larger position is kept
//      for the next round.
//   3. mb_rec_read(channel, offset, dst, count) per channel, inserting silence at each gap position.
//   4. mb_rec_advance(n).
// After the stop is acknowledged (or after mb_rec_halt): run one more round, then
// mb_rec_take_final_gap for a trailing gap that never fitted in the queue.
#pragma once

#include "CMuzicBoxDSP.h"

#define MB_REC_STRIPS 8
#define MB_REC_CHANNELS 18            // MB_REC_STRIPS × 2 + MIX × 2
#define MB_REC_MIX_CHANNEL 16         // first MIX ring channel
#define MB_REC_DEFAULT_CAPACITY 131072   // frames, power of two: ~2.73 s at 48 kHz (18 ch ≈ 9.4 MB)
#define MB_REC_MAX_CAPACITY 4194304
#define MB_REC_GAPS 64                // gap queue slots (power of two)

typedef enum { MBRecIdle = 0, MBRecActive = 1, MBRecStopping = 2 } MBRecState;
typedef enum { MBRecTapProcessed = 0, MBRecTapRaw = 1 } MBRecTap;

/// `length` frames were dropped right before ring position `position`.
typedef struct {
    uint64_t position;
    uint64_t length;
} MBRecGap;

struct MBRecorder {
    // Allocation (mb_rec_allocate; fixed while any thread uses the recorder)
    float *storage;            // MB_REC_CHANNELS × capacity floats, channel-major, pages pre-touched
    uint32_t capacity;         // frames per channel, power of two
    // Configuration (mb_rec_arm, Idle only)
    uint32_t armedMask;        // bit c = ring channel c is recorded
    int32_t tap;               // MBRecTap of the strip channels
    // Cross-thread (see the ordering table above)
    int32_t state;             // MBRecState
    uint64_t writePos;         // frames published since arm
    uint64_t readPos;          // frames consumed since arm
    MBRecGap gaps[MB_REC_GAPS];
    uint32_t gapWrite, gapRead;   // free-running indices
    uint64_t droppedFrames, droppedCycles;
    uint64_t tapMismatches;    // cycles where a tap wrote a different frame count than the cycle's
    uint64_t unwrittenCycles;  // complete cycles where an armed channel got no tap write at all
    // IO-thread state (plain; control may read or reset it only while Idle)
    int32_t cycOpen;           // a cycle is reserved (between begin and commit)
    uint32_t cycFrames, cycMask;
    int32_t cycTap, cycMismatch;
    uint32_t cycFilled[MB_REC_CHANNELS];   // frames each channel got so far in this cycle
    uint64_t pendingGapPos, pendingGapLen; // dropped frames not yet in the gap queue
};

/// Ring channel of a strip: `side` 0 = left or mono, 1 = right.
static inline uint32_t mb_rec_strip_channel(uint32_t strip, uint32_t side) { return 2 * strip + (side ? 1 : 0); }
/// Ring channel of MIX: `side` 0 = left, 1 = right.
static inline uint32_t mb_rec_mix_channel(uint32_t side) { return MB_REC_MIX_CHANNEL + (side ? 1 : 0); }

// MARK: Control (non-real-time)

void mb_rec_init(MBRecorder *r);
/// Allocates the ring (`capacityFrames` rounded up to a power of two; 0 = MB_REC_DEFAULT_CAPACITY) and
/// touches and pins every page, so the IO thread never takes a first-touch page fault. Meant to be called once
/// and kept for the app's lifetime. Only while Idle and attached to no running IO. False on failure.
bool mb_rec_allocate(MBRecorder *r, uint32_t capacityFrames);
/// Only while Idle (ignored otherwise), attached to nothing and with no consumer running.
void mb_rec_deallocate(MBRecorder *r);
/// Configures the next take and resets positions, the gap queue and the counters (a take starts at
/// position 0), and pages the ring back in if it sat idle for long. `channelMask`: bit c = record ring channel c; arm only channels a tap will write (a
/// mono strip's right channel or an inactive strip would be zero-filled and counted as unwritten).
/// `tap`: MBRecTap for the strip channels. Legal only while Idle (acknowledged by the IO thread or
/// forced by mb_rec_halt) and while the consumer is not reading. False when not Idle or not allocated.
bool mb_rec_arm(MBRecorder *r, uint32_t channelMask, int32_t tap);
/// Idle → Active. False when not allocated, nothing is armed, or the recorder is not Idle.
bool mb_rec_start(MBRecorder *r);
/// Active → Stopping; the IO thread acknowledges with Idle at its next cycle. False when not Active.
bool mb_rec_stop(MBRecorder *r);
/// Forces Idle without the IO thread. Legal ONLY when no IO cycle can run or be in flight: the AUHAL
/// is stopped (AudioOutputUnitStop returned) or was never started.
void mb_rec_halt(MBRecorder *r);
/// MBRecState (acquire).
int32_t mb_rec_state(const MBRecorder *r);
/// Only while Idle: a trailing gap that never reached the queue. True (and clears it) when there is one.
bool mb_rec_take_final_gap(MBRecorder *r, MBRecGap *gap);
uint32_t mb_rec_capacity(const MBRecorder *r);
uint32_t mb_rec_armed_mask(const MBRecorder *r);

// MARK: Producer (the IO thread; real-time safe)

/// Starts an IO cycle: reserves `frames` frames when Active, otherwise drops the cycle (overrun) or
/// does nothing (not Active). Call once per cycle before any tap runs.
void mb_rec_begin(MBRecorder *r, uint32_t frames);
/// MBRecTap of the open cycle, or −1 when no cycle is open (taps must then do nothing).
int32_t mb_rec_cycle_tap(const MBRecorder *r);
/// Tap write: appends `frames` samples (NULL `src` = silence) to `channel` of the open cycle. No-op
/// when no cycle is open or the channel is not armed. Frames beyond the cycle's count are discarded
/// and counted as a tap mismatch. Only between mb_rec_begin and mb_rec_commit, on the same thread.
void mb_rec_write(MBRecorder *r, uint32_t channel, const float *src, uint32_t frames);
/// Ends the cycle: zero-fills what the taps left unwritten in every armed channel and publishes the
/// write position. `complete` = every tap was expected to run this cycle (false for a cycle that only
/// outputs silence); an armed channel with no write in a complete cycle counts in unwrittenCycles.
void mb_rec_commit(MBRecorder *r, bool complete);

// MARK: Consumer (one non-real-time thread)

/// Frames published since arm (acquire).
uint64_t mb_rec_write_pos(const MBRecorder *r);
/// Frames consumed since arm.
uint64_t mb_rec_read_pos(const MBRecorder *r);
/// Frames ready to read: write position − read position.
uint32_t mb_rec_available(const MBRecorder *r);
/// Copies `count` frames of `channel` starting `offset` frames after the read position, without
/// advancing. Keep offset + count within ONE mb_rec_available() snapshot shared by all channels.
/// Returns the frames copied (less than `count` only if the range is not available).
uint32_t mb_rec_read(const MBRecorder *r, uint32_t channel, uint32_t offset, float *dst, uint32_t count);
/// Releases `count` frames (clamped to what is available) for the producer to reuse.
void mb_rec_advance(MBRecorder *r, uint32_t count);
/// Pops the oldest gap event. False when the queue is empty.
bool mb_rec_pop_gap(MBRecorder *r, MBRecGap *gap);

// MARK: Counters (any thread)

uint64_t mb_rec_dropped_frames(const MBRecorder *r);
uint64_t mb_rec_dropped_cycles(const MBRecorder *r);
uint64_t mb_rec_tap_mismatches(const MBRecorder *r);
uint64_t mb_rec_unwritten_cycles(const MBRecorder *r);
