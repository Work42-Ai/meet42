// BoundedCall.swift — a call to Work42 that is allowed to take a while, but not forever.
//
// Work42 answers a permission request when the person answers its pill. When nothing shows the pill, the answer never comes,
// and whatever awaited it (the Grant button, a recording about to start) waits for good. `boundedCall` gives the call a
// deadline: at the deadline the caller carries on, whether or not the call honours its cancellation.

import Foundation

enum BoundedCallResult<Value: Sendable>: Sendable {
    case value(Value)
    case failed(any Error)
    case timedOut
}

/// The state of one race between a call and its deadline. The first to finish wins; the other is cancelled.
@MainActor
private final class CallRace<Value: Sendable> {
    private var continuation: CheckedContinuation<BoundedCallResult<Value>, Never>?
    private var call: Task<Void, Never>?
    private var deadline: Task<Void, Never>?

    func start(_ continuation: CheckedContinuation<BoundedCallResult<Value>, Never>, timeout: Duration,
               operation: @escaping @Sendable () async throws -> Value) {
        self.continuation = continuation
        call = Task { @MainActor [self] in
            do { finish(.value(try await operation())) } catch { finish(.failed(error)) }
        }
        deadline = Task { @MainActor [self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            finish(.timedOut)
        }
    }

    private func finish(_ result: BoundedCallResult<Value>) {
        guard let continuation else { return }
        self.continuation = nil
        call?.cancel()
        deadline?.cancel()
        continuation.resume(returning: result)
    }
}

/// Runs `operation` and returns what it produced, or `.timedOut` once `timeout` has passed (the call is cancelled then).
@MainActor
func boundedCall<Value: Sendable>(timeout: Duration,
                                  _ operation: @escaping @Sendable () async throws -> Value) async -> BoundedCallResult<Value> {
    let race = CallRace<Value>()
    return await withCheckedContinuation { race.start($0, timeout: timeout, operation: operation) }
}
