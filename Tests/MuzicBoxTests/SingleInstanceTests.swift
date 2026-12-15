import Foundation
import Testing
@testable import MuzicBox

@Suite struct SingleInstanceTests {
    typealias Copy = SingleInstance.Copy
    let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func aloneKeepsRunning() {
        let me = Copy(pid: 10, launched: t0)
        #expect(SingleInstance.earlierCopy(me: me, others: [me]) == nil)
    }

    @Test func laterCopyHandsOverToTheEarlierOne() {
        let first = Copy(pid: 50, launched: t0)
        let me = Copy(pid: 10, launched: t0.addingTimeInterval(5))
        #expect(SingleInstance.earlierCopy(me: me, others: [first, me]) == first)
    }

    @Test func earlierCopyKeepsRunning() {
        let me = Copy(pid: 50, launched: t0)
        let later = Copy(pid: 10, launched: t0.addingTimeInterval(5))
        #expect(SingleInstance.earlierCopy(me: me, others: [me, later]) == nil)
    }

    @Test func sameLaunchTimeLetsTheLowerPIDWin() {
        let a = Copy(pid: 10, launched: t0), b = Copy(pid: 11, launched: t0)
        #expect(SingleInstance.earlierCopy(me: b, others: [a, b]) == a)
        #expect(SingleInstance.earlierCopy(me: a, others: [a, b]) == nil)
    }

    @Test func headlessCopyIsIgnored() {
        let selftest = Copy(pid: 50, launched: t0, headless: true)
        let me = Copy(pid: 10, launched: t0.addingTimeInterval(5))
        #expect(SingleInstance.earlierCopy(me: me, others: [selftest, me]) == nil)
    }

    @Test func terminatedCopyIsIgnored() {
        let quit = Copy(pid: 50, launched: t0, terminated: true)
        let me = Copy(pid: 10, launched: t0.addingTimeInterval(5))
        #expect(SingleInstance.earlierCopy(me: me, others: [quit, me]) == nil)
    }
}
