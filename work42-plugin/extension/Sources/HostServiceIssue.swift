// HostServiceIssue.swift — why a Work42 service call (microphone list, microphone activity) did not go ahead, and what to tell the
// person. Both calls are open in SDK 3.6.0 (macOS does not protect which devices exist or which apps record), so no Work42 question
// or macOS prompt stands in front of them: they fail only because Work42 is too old, the stream ended, or something else broke.
// Each has its own sentence; none of them is allowed to crash a widget.

import Foundation
import Work42PluginKit

nonisolated enum HostServiceIssue: Equatable, Sendable {
    /// Work42 is older than SDK 3.6.0 and has no such service.
    case hostLacks
    /// The stream ended with no error: Work42 closed it (the connection dropped).
    case streamEnded
    /// Any other failure.
    case failed(String)

    static func classify(_ error: any Error) -> HostServiceIssue {
        if let service = error as? WidgetServiceError {
            if service.message.hasPrefix("this host does not support") { return .hostLacks }
            return .failed(service.message)
        }
        return .failed(error.localizedDescription)
    }

    /// Whether trying again later can work without anyone changing something first: not for an old Work42.
    var canRecoverByItself: Bool {
        switch self {
        case .hostLacks: return false
        case .streamEnded, .failed: return true
        }
    }

    /// What to say, for `feature` ("choose a microphone", "notice calls").
    func message(for feature: String) -> String {
        switch self {
        case .hostLacks:
            return "meet42 cannot \(feature): update Work42 to 3.6 or later."
        case .streamEnded:
            return "meet42 lost its connection to Work42\u{2019}s microphone service and cannot \(feature) for now."
        case .failed(let detail):
            return "meet42 cannot \(feature) right now: \(detail)"
        }
    }

    /// A few words for a header label, which links to the full explanation.
    var shortLabel: String {
        switch self {
        case .hostLacks: return "Update Work42 to 3.6"
        case .streamEnded, .failed: return "Call detection paused"
        }
    }

    /// Waits `retryDelay` before a stream is opened again; false when it should not be (an old Work42, or the task was cancelled).
    @MainActor
    func waitToRetry(retryDelay: Duration) async -> Bool {
        guard canRecoverByItself else { return false }
        try? await Task.sleep(for: retryDelay)
        return !Task.isCancelled
    }

    /// Short trace form: stable, no free text from the host.
    var traceName: String {
        switch self {
        case .hostLacks: return "host-lacks"
        case .streamEnded: return "stream-ended"
        case .failed: return "failed"
        }
    }
}
