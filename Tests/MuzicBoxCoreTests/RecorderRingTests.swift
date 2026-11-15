import CMuzicBoxDSP
import Foundation
import Testing

/// Owns an MBRecorder for one test and plays both the IO thread and the consumer.
final class TestRecorder {
    let r: UnsafeMutablePointer<MBRecorder>

    static let idle = Int32(MBRecIdle.rawValue)
    static let active = Int32(MBRecActive.rawValue)
    static let stopping = Int32(MBRecStopping.rawValue)
    static let processed = Int32(MBRecTapProcessed.rawValue)
    static let raw = Int32(MBRecTapRaw.rawValue)

    init(capacity: UInt32) {
        r = UnsafeMutablePointer<MBRecorder>.allocate(capacity: 1)
        mb_rec_init(r)
        let ok = mb_rec_allocate(r, capacity)
        precondition(ok)
    }

    deinit {
        mb_rec_halt(r)
        mb_rec_deallocate(r)
        r.deallocate()
    }

    static func mask(_ channels: [UInt32]) -> UInt32 { channels.reduce(0) { $0 | (1 << $1) } }

    /// Arms `channels` and starts a take.
    func start(_ channels: [UInt32], tap: Int32 = TestRecorder.processed) {
        precondition(mb_rec_arm(r, Self.mask(channels), tap))
        precondition(mb_rec_start(r))
    }

    /// One IO cycle: begin, the given tap writes, commit.
    func cycle(_ frames: UInt32, complete: Bool = true, _ writes: [(UInt32, [Float])] = []) {
        mb_rec_begin(r, frames)
        for (channel, samples) in writes {
            samples.withUnsafeBufferPointer { mb_rec_write(r, channel, $0.baseAddress, UInt32($0.count)) }
        }
        mb_rec_commit(r, complete)
    }

    /// Copies `count` frames of `channel` from the read position (does not advance).
    func read(_ channel: UInt32, _ count: UInt32, offset: UInt32 = 0) -> [Float] {
        var out = [Float](repeating: .nan, count: Int(count))
        let n = out.withUnsafeMutableBufferPointer { mb_rec_read(r, channel, offset, $0.baseAddress, count) }
        return Array(out.prefix(Int(n)))
    }

    func popGap() -> MBRecGap? {
        var g = MBRecGap()
        return mb_rec_pop_gap(r, &g) ? g : nil
    }

    /// Fills the whole storage with `value`, so a test can see which samples were written.
    func fillStorage(_ value: Float) {
        let n = Int(MB_REC_CHANNELS) * Int(mb_rec_capacity(r))
        for i in 0..<n { r.pointee.storage[i] = value }
    }

    func storageCount(of value: Float) -> Int {
        let n = Int(MB_REC_CHANNELS) * Int(mb_rec_capacity(r))
        var count = 0
        for i in 0..<n where r.pointee.storage[i] == value { count += 1 }
        return count
    }
}

private func ramp(_ start: Int, _ count: Int, scale: Float = 1) -> [Float] {
    (0..<count).map { Float(start + $0) * scale }
}

@Suite struct RecorderRingTests {
    @Test func capacityRoundsUpToAPowerOfTwo() {
        let rec = TestRecorder(capacity: 100)
        #expect(mb_rec_capacity(rec.r) == 128)
        #expect(mb_rec_state(rec.r) == TestRecorder.idle)
        #expect(mb_rec_available(rec.r) == 0)
        #expect(!mb_rec_start(rec.r), "nothing armed: start is refused")
    }

    @Test func beginCommitPublishesExactlyFrames() {
        let rec = TestRecorder(capacity: 256)
        rec.start([0, 1])
        let a = ramp(1, 48), b = ramp(1, 48, scale: -1)

        mb_rec_begin(rec.r, 48)
        #expect(mb_rec_cycle_tap(rec.r) == TestRecorder.processed)
        a.withUnsafeBufferPointer { mb_rec_write(rec.r, 0, $0.baseAddress, 48) }
        b.withUnsafeBufferPointer { mb_rec_write(rec.r, 1, $0.baseAddress, 48) }
        #expect(mb_rec_write_pos(rec.r) == 0, "nothing is published before commit")
        #expect(mb_rec_available(rec.r) == 0)
        mb_rec_commit(rec.r, true)

        #expect(mb_rec_write_pos(rec.r) == 48)
        #expect(mb_rec_available(rec.r) == 48)
        #expect(mb_rec_cycle_tap(rec.r) == -1, "the cycle is closed")
        #expect(rec.read(0, 48) == a)
        #expect(rec.read(1, 48) == b)
        #expect(rec.read(0, 100).count == 48, "a read never passes the write position")
        #expect(rec.read(0, 8, offset: 40) == Array(a[40...]))

        mb_rec_advance(rec.r, 48)
        #expect(mb_rec_read_pos(rec.r) == 48 && mb_rec_available(rec.r) == 0)
        rec.cycle(16, [(0, ramp(49, 16)), (1, ramp(49, 16, scale: -1))])
        #expect(mb_rec_write_pos(rec.r) == 64 && mb_rec_available(rec.r) == 16)
        #expect(mb_rec_dropped_frames(rec.r) == 0 && mb_rec_tap_mismatches(rec.r) == 0)
        #expect(mb_rec_unwritten_cycles(rec.r) == 0)
    }

    @Test func wrapAroundKeepsEveryChannelContinuous() {
        // 48-frame cycles in a 64-frame ring: every second cycle straddles the end of the ring.
        let rec = TestRecorder(capacity: 64)
        rec.start([0, 17])
        var written = 0
        for _ in 0..<21 {
            rec.cycle(48, [(0, ramp(written, 48)), (17, ramp(written, 48, scale: -0.5))])
            #expect(mb_rec_available(rec.r) == 48)
            #expect(rec.read(0, 48) == ramp(written, 48))
            #expect(rec.read(17, 48) == ramp(written, 48, scale: -0.5))
            mb_rec_advance(rec.r, 48)
            written += 48
        }
        #expect(mb_rec_write_pos(rec.r) == UInt64(written) && mb_rec_read_pos(rec.r) == UInt64(written))
        #expect(mb_rec_dropped_cycles(rec.r) == 0)

        // A tap that delivers its block in two slices is appended, also across the wrap: 21 × 48 frames
        // leave the write position at ring offset 48, so the first slice (20 frames) crosses the end.
        #expect(written % 64 == 48)
        mb_rec_begin(rec.r, 48)
        let block = ramp(written, 48)
        block.withUnsafeBufferPointer {
            mb_rec_write(rec.r, 0, $0.baseAddress, 20)
            mb_rec_write(rec.r, 0, $0.baseAddress! + 20, 28)
        }
        mb_rec_commit(rec.r, false)
        #expect(rec.read(0, 48) == block)
        #expect(mb_rec_tap_mismatches(rec.r) == 0)
    }

    @Test func overrunDropsTheCycleAndReportsOneGap() {
        let rec = TestRecorder(capacity: 64)
        rec.start([0])
        rec.cycle(48, [(0, ramp(0, 48))])
        #expect(rec.popGap() == nil)

        // 48 used + 48 > 64: the cycle is dropped for every channel.
        mb_rec_begin(rec.r, 48)
        #expect(mb_rec_cycle_tap(rec.r) == -1, "no cycle is open: taps do nothing")
        ramp(1000, 48).withUnsafeBufferPointer { mb_rec_write(rec.r, 0, $0.baseAddress, 48) }
        mb_rec_commit(rec.r, true)
        #expect(mb_rec_write_pos(rec.r) == 48, "the write position does not move over a gap")
        #expect(mb_rec_dropped_frames(rec.r) == 48 && mb_rec_dropped_cycles(rec.r) == 1)
        #expect(rec.read(0, 48) == ramp(0, 48), "published audio is not overwritten")

        let gap = rec.popGap()
        #expect(gap?.position == 48 && gap?.length == 48)
        #expect(rec.popGap() == nil, "exactly one event")

        // Once the consumer catches up, recording continues at the same position.
        mb_rec_advance(rec.r, 48)
        rec.cycle(48, [(0, ramp(96, 48))])
        #expect(mb_rec_write_pos(rec.r) == 96)
        #expect(rec.read(0, 48) == ramp(96, 48))
        #expect(rec.popGap() == nil)
        #expect(mb_rec_dropped_frames(rec.r) == 48 && mb_rec_dropped_cycles(rec.r) == 1)
        #expect(mb_rec_unwritten_cycles(rec.r) == 0)
    }

    @Test func aFullGapQueueKeepsDroppingAndLosesNothing() {
        let rec = TestRecorder(capacity: 16)
        rec.start([0])
        rec.cycle(16, [(0, ramp(0, 16))])   // ring full
        let slots = Int(MB_REC_GAPS)
        for _ in 0..<(slots + 6) { rec.cycle(8) }   // 64 queued events, 6 × 8 frames pending
        #expect(mb_rec_dropped_cycles(rec.r) == UInt64(slots + 6))
        #expect(mb_rec_dropped_frames(rec.r) == UInt64((slots + 6) * 8))

        // The ring has room again, but the pending gap cannot be queued: still dropped.
        mb_rec_advance(rec.r, 16)
        rec.cycle(8, [(0, ramp(16, 8))])
        #expect(mb_rec_write_pos(rec.r) == 16, "no audio is published past an unpublished gap")

        var total: UInt64 = 0
        for _ in 0..<slots {
            let g = rec.popGap()
            #expect(g?.position == 16 && g?.length == 8)
            total += g?.length ?? 0
        }
        #expect(rec.popGap() == nil)

        // The queue has room: the pending gap is queued first, then the cycle is recorded.
        rec.cycle(8, [(0, ramp(100, 8))])
        let rest = rec.popGap()
        #expect(rest?.position == 16 && rest?.length == 7 * 8)
        total += rest?.length ?? 0
        #expect(total == mb_rec_dropped_frames(rec.r))
        #expect(mb_rec_write_pos(rec.r) == 24 && rec.read(0, 8) == ramp(100, 8))
    }

    @Test func aGapThatNeverFitsTheQueueSurvivesTheStop() {
        let rec = TestRecorder(capacity: 16)
        rec.start([0])
        rec.cycle(16, [(0, ramp(0, 16))])
        let slots = Int(MB_REC_GAPS)
        for _ in 0..<(slots + 2) { rec.cycle(8) }
        var g = MBRecGap()
        #expect(!mb_rec_take_final_gap(rec.r, &g), "only readable once Idle")

        #expect(mb_rec_stop(rec.r))
        rec.cycle(8)   // the IO thread acknowledges; the queue is still full
        #expect(mb_rec_state(rec.r) == TestRecorder.idle)
        #expect(mb_rec_take_final_gap(rec.r, &g))
        #expect(g.position == 16 && g.length == 16)
        #expect(!mb_rec_take_final_gap(rec.r, &g), "taken once")
        var queued: UInt64 = 0
        while let q = rec.popGap() { queued += q.length }
        #expect(queued + g.length == mb_rec_dropped_frames(rec.r))
    }

    @Test func anArmedChannelLeftUnwrittenReadsAsZeros() {
        let rec = TestRecorder(capacity: 64)
        rec.fillStorage(-7)
        rec.start([0, 1, 2])
        // Channel 0 fully written, channel 1 not at all, channel 2 only its first 10 frames.
        rec.cycle(48, [(0, ramp(1, 48)), (2, ramp(1, 10))])
        #expect(rec.read(0, 48) == ramp(1, 48))
        #expect(rec.read(1, 48) == [Float](repeating: 0, count: 48))
        #expect(rec.read(2, 48) == ramp(1, 10) + [Float](repeating: 0, count: 38))
        #expect(mb_rec_unwritten_cycles(rec.r) == 1, "channel 1 got nothing in a complete cycle")
        #expect(mb_rec_tap_mismatches(rec.r) == 1, "channel 2 got a short block")
        // Nothing but the three armed channels' 48 frames was touched.
        #expect(rec.storageCount(of: -7) == Int(MB_REC_CHANNELS) * 64 - 3 * 48)

        // A cycle that is not complete (no tap was expected) is zero-filled without being counted.
        mb_rec_advance(rec.r, 48)
        rec.cycle(32, complete: false)
        #expect(rec.read(0, 32) == [Float](repeating: 0, count: 32))
        #expect(mb_rec_unwritten_cycles(rec.r) == 1)

        // A tap that delivers too many frames is truncated and counted.
        mb_rec_advance(rec.r, 32)
        rec.cycle(8, [(0, ramp(1, 12)), (1, ramp(1, 8)), (2, ramp(1, 8))])
        #expect(rec.read(0, 8) == ramp(1, 8) && mb_rec_available(rec.r) == 8)
        #expect(mb_rec_tap_mismatches(rec.r) == 2)
    }

    @Test func anInactiveRecorderTouchesNothing() {
        let rec = TestRecorder(capacity: 64)
        rec.fillStorage(-7)
        let all = Int(MB_REC_CHANNELS) * 64
        #expect(mb_rec_arm(rec.r, TestRecorder.mask([0, 1, 16, 17]), TestRecorder.raw))

        // Armed but not started.
        mb_rec_begin(rec.r, 48)
        #expect(mb_rec_cycle_tap(rec.r) == -1)
        rec.cycle(48, [(0, ramp(1, 48)), (16, ramp(1, 48))])
        #expect(rec.storageCount(of: -7) == all, "buffers untouched")
        #expect(mb_rec_write_pos(rec.r) == 0 && mb_rec_available(rec.r) == 0)
        #expect(mb_rec_dropped_cycles(rec.r) == 0 && rec.popGap() == nil)

        // Active: a channel that is not armed is never written.
        #expect(mb_rec_start(rec.r))
        mb_rec_begin(rec.r, 16)
        #expect(mb_rec_cycle_tap(rec.r) == TestRecorder.raw)
        ramp(1, 16).withUnsafeBufferPointer {
            mb_rec_write(rec.r, 5, $0.baseAddress, 16)
            mb_rec_write(rec.r, UInt32(MB_REC_CHANNELS), $0.baseAddress, 16)   // out of range
        }
        mb_rec_commit(rec.r, false)
        #expect(rec.storageCount(of: -7) == all - 4 * 16, "only the four armed channels were zero-filled")

        // Stopped and acknowledged: untouched again.
        #expect(mb_rec_stop(rec.r))
        rec.cycle(16, [(0, ramp(1, 16))])
        #expect(mb_rec_state(rec.r) == TestRecorder.idle)
        rec.cycle(16, [(0, ramp(1, 16))])
        #expect(mb_rec_write_pos(rec.r) == 16)
        #expect(rec.storageCount(of: -7) == all - 4 * 16)
    }

    @Test func armAndStartAreOnlyLegalWhileIdle() {
        let rec = TestRecorder(capacity: 64)
        #expect(!mb_rec_stop(rec.r), "not active")
        rec.start([0])
        #expect(mb_rec_state(rec.r) == TestRecorder.active)
        #expect(!mb_rec_arm(rec.r, 3, TestRecorder.raw), "arm while Active is refused")
        #expect(!mb_rec_start(rec.r), "already active")
        #expect(!mb_rec_allocate(rec.r, 128), "allocate while Active is refused")
        rec.cycle(8, [(0, ramp(0, 8))])

        #expect(mb_rec_stop(rec.r))
        #expect(mb_rec_state(rec.r) == TestRecorder.stopping)
        #expect(!mb_rec_arm(rec.r, 3, TestRecorder.raw), "the IO thread has not acknowledged yet")
        #expect(!mb_rec_start(rec.r), "a start cannot cancel a pending stop")
        #expect(mb_rec_armed_mask(rec.r) == 1)

        rec.cycle(8, [(0, ramp(8, 8))])   // acknowledgement cycle: records nothing
        #expect(mb_rec_state(rec.r) == TestRecorder.idle)
        #expect(mb_rec_write_pos(rec.r) == 8, "the write position is final")

        // A new take starts at position 0 with clean counters.
        #expect(mb_rec_arm(rec.r, TestRecorder.mask([2, 3]), TestRecorder.raw))
        #expect(mb_rec_write_pos(rec.r) == 0 && mb_rec_read_pos(rec.r) == 0)
        #expect(mb_rec_armed_mask(rec.r) == 12)
        #expect(mb_rec_start(rec.r))

        // No IO thread (AUHAL stopped): halt forces Idle.
        #expect(mb_rec_stop(rec.r))
        mb_rec_halt(rec.r)
        #expect(mb_rec_state(rec.r) == TestRecorder.idle)
        #expect(mb_rec_arm(rec.r, 1, TestRecorder.processed))
    }

    /// A producer thread and a consumer thread on a small ring: the consumer falls behind on purpose.
    /// Every sample carries its index in the produced stream, so the consumer can check that ring
    /// position + gaps reproduces the stream exactly (nothing duplicated, nothing silently lost).
    @Test func concurrentProducerAndConsumerStayAligned() {
        let rec = TestRecorder(capacity: 1024)
        rec.start([0, 3])
        let r = rec.r
        let frames = 64, cycles = 4000
        let done = DispatchSemaphore(value: 0)

        func produce(_ range: Range<Int>) {
            var block = [Float](repeating: 0, count: frames)
            var negated = [Float](repeating: 0, count: frames)
            for c in range {
                for i in 0..<frames {
                    block[i] = Float(c * frames + i)
                    negated[i] = -block[i]
                }
                mb_rec_begin(r, UInt32(frames))
                block.withUnsafeBufferPointer { mb_rec_write(r, 0, $0.baseAddress, UInt32(frames)) }
                negated.withUnsafeBufferPointer { mb_rec_write(r, 3, $0.baseAddress, UInt32(frames)) }
                mb_rec_commit(r, true)
                if c % 16 == 0 { usleep(50) }
            }
        }
        // The first 20 cycles run before the consumer exists: 16 fill the ring, 4 are dropped. So the
        // gap path is exercised however the two threads are scheduled afterwards.
        produce(0..<20)
        #expect(mb_rec_dropped_cycles(r) == 4)
        let producer = Thread {
            produce(20..<cycles)
            done.signal()
        }

        var gapTotal: UInt64 = 0      // frames of every gap applied so far
        var held: [MBRecGap] = []     // popped gaps not applied yet (positions never decrease)
        var errors = 0
        var a = [Float](repeating: 0, count: 1024), b = [Float](repeating: 0, count: 1024)

        // One consumer round, as documented in MBRecorder.h.
        func round() {
            let n = mb_rec_available(r)
            var g = MBRecGap()
            while mb_rec_pop_gap(r, &g) { held.append(g) }
            let start = mb_rec_read_pos(r)
            _ = a.withUnsafeMutableBufferPointer { mb_rec_read(r, 0, 0, $0.baseAddress, n) }
            _ = b.withUnsafeMutableBufferPointer { mb_rec_read(r, 3, 0, $0.baseAddress, n) }
            for i in 0..<Int(n) {
                let pos = start + UInt64(i)
                while let first = held.first, first.position <= pos {
                    if first.position != pos { errors += 1 }   // a gap behind audio already consumed
                    gapTotal += first.length
                    held.removeFirst()
                }
                let expected = Float(pos + gapTotal)
                if a[i] != expected || b[i] != -expected { errors += 1 }
            }
            mb_rec_advance(r, n)
        }

        producer.start()
        var finished = false
        while !finished {
            finished = done.wait(timeout: .now()) == .success
            round()
            usleep(300)
        }
        // The producer is gone (as after AudioOutputUnitStop): force Idle, then the final round.
        #expect(mb_rec_stop(r))
        mb_rec_halt(r)
        round()
        let end = mb_rec_read_pos(r)
        for g in held {
            if g.position != end { errors += 1 }
            gapTotal += g.length
        }
        var last = MBRecGap()
        if mb_rec_take_final_gap(r, &last) {
            if last.position != end { errors += 1 }
            gapTotal += last.length
        }

        #expect(errors == 0)
        #expect(mb_rec_available(r) == 0)
        #expect(end + gapTotal == UInt64(frames * cycles), "audio + gaps = everything produced")
        #expect(gapTotal == mb_rec_dropped_frames(r))
        #expect(gapTotal >= UInt64(4 * frames), "the overrun path was exercised")
        #expect(mb_rec_tap_mismatches(r) == 0 && mb_rec_unwritten_cycles(r) == 0)
    }
}
