// BoundedCallTests.swift — a call to Work42 that nobody answers must end (the Grant button that stayed greyed out).

import Foundation
import Testing
@testable import Meet42PluginWidgets

@Suite("Bounded call")
@MainActor
struct BoundedCallTests {

    private struct Refused: Error {}

    @Test("a value before the deadline is returned")
    func returnsTheValue() async {
        let result = await boundedCall(timeout: .seconds(5)) { 42 }
        guard case .value(let value) = result else { Issue.record("not a value"); return }
        #expect(value == 42)
    }

    @Test("a thrown error before the deadline is returned, not rethrown")
    func returnsTheFailure() async {
        let result = await boundedCall(timeout: .seconds(5)) { () -> Int in throw Refused() }
        guard case .failed(let error) = result else { Issue.record("not a failure"); return }
        #expect(error is Refused)
    }

    @Test("a call nobody answers times out")
    func timesOut() async {
        let started = ContinuousClock.now
        let result = await boundedCall(timeout: .milliseconds(100)) { () -> Int in
            try await Task.sleep(for: .seconds(60))
            return 1
        }
        guard case .timedOut = result else { Issue.record("not timed out"); return }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test("a call that ignores cancellation still times out")
    func timesOutWhenCancellationIsIgnored() async {
        let result = await boundedCall(timeout: .milliseconds(100)) { () -> Int in
            await withCheckedContinuation { (_: CheckedContinuation<Int, Never>) in }
        }
        guard case .timedOut = result else { Issue.record("not timed out"); return }
    }
}
