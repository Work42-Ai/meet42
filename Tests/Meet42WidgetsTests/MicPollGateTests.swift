// MicPollGateTests.swift — the microphone list poll: every 2 s while it works, every 30 s after a failure, and one trace line per
// distinct error instead of one per poll.

import Foundation
import Testing
@testable import Meet42PluginWidgets

@Suite("MicPollGate")
struct MicPollGateTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    @Test("a fresh gate is due, and after a success the next poll is 2 s away")
    func healthyInterval() {
        var gate = MicPollGate()
        #expect(gate.isDue(now: t0))
        let recovered = gate.succeeded(now: t0)
        #expect(recovered == false)
        #expect(!gate.isDue(now: t0.addingTimeInterval(1.9)))
        #expect(gate.isDue(now: t0.addingTimeInterval(2)))
    }

    @Test("a failure backs the poll off to 30 s")
    func backsOff() {
        var gate = MicPollGate()
        let outcome = gate.failed("boom", now: t0)
        #expect(outcome.retryAfter == 30)
        #expect(!gate.isDue(now: t0.addingTimeInterval(29)))
        #expect(gate.isDue(now: t0.addingTimeInterval(30)))
    }

    @Test("the same error is logged once, a different one is logged again")
    func logsEachDistinctErrorOnce() {
        var gate = MicPollGate()
        let first = gate.failed("no such command", now: t0)
        let second = gate.failed("no such command", now: t0.addingTimeInterval(30))
        let third = gate.failed("no such command", now: t0.addingTimeInterval(60))
        let different = gate.failed("exit 1: permission denied", now: t0.addingTimeInterval(90))
        #expect(first.shouldLog)
        #expect(!second.shouldLog)
        #expect(!third.shouldLog)
        #expect(different.shouldLog)
        #expect(gate.consecutiveFailures == 4)
    }

    @Test("after a success the same error is news again, and the poll is back to 2 s")
    func recovery() {
        var gate = MicPollGate()
        _ = gate.failed("boom", now: t0)
        let recovered = gate.succeeded(now: t0.addingTimeInterval(30))
        #expect(recovered, "a success after failures reports the recovery")
        #expect(gate.isDue(now: t0.addingTimeInterval(32)))
        let again = gate.failed("boom", now: t0.addingTimeInterval(32))
        #expect(again.shouldLog)
    }
}
