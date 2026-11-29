// HostServiceIssue.swift — why a Work42 service call (microphone list, microphone activity) did not go ahead, and what to tell the
// person. The calls are gated by the plugin's `microphone` permission in Work42's own ask flow (SDK 3.6.0), so they can fail
// four ways, and each has its own sentence; none of them is allowed to crash a widget.

import Foundation
import Work42PluginKit

nonisolated enum HostServiceIssue: Equatable, Sendable {
    /// plugin.yaml does not declare `microphone`.
    case notDeclared
    /// The person (or macOS) refused, or dismissed the question. `message` is Work42's own wording, possibly empty.
    case denied(message: String)
    /// Work42 is older than SDK 3.6.0 and has no such service.
    case hostLacks
    /// The stream ended with no error: Work42 closed it (the permission was taken back, the connection dropped).
    case streamEnded
    /// Any other failure.
    case failed(String)

    static func classify(_ error: any Error) -> HostServiceIssue {
        let typed = PluginPermissionError.typed(error)
        if let permission = typed as? PluginPermissionError {
            switch permission {
            case .notDeclared: return .notDeclared
            case .denied(_, let message): return .denied(message: message)
            @unknown default: return .failed(permission.errorDescription ?? String(describing: permission))
            }
        }
        if let service = error as? WidgetServiceError {
            if service.message.hasPrefix("this host does not support") { return .hostLacks }
            return .failed(service.message)
        }
        return .failed(error.localizedDescription)
    }

    /// Whether trying again later can work without anyone changing something first: not for an old Work42 or a missing declaration.
    var canRecoverByItself: Bool {
        switch self {
        case .notDeclared, .hostLacks: return false
        case .denied, .streamEnded, .failed: return true
        }
    }

    /// True for the refusals a granted permission fixes, so the caller waits for the grant instead of asking again.
    var needsPermission: Bool {
        if case .denied = self { return true }
        return false
    }

    /// What to say, for `feature` ("choose a microphone", "notice calls").
    func message(for feature: String) -> String {
        switch self {
        case .notDeclared:
            return "meet42 cannot \(feature): this version of the plugin does not declare the microphone permission."
        case .denied(let message):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "meet42 cannot \(feature) until microphone access is allowed in Work42\u{2019}s permissions." : detail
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
        case .notDeclared: return "Microphone permission missing"
        case .denied: return "Microphone access off"
        case .hostLacks: return "Update Work42 to 3.6"
        case .streamEnded, .failed: return "Call detection paused"
        }
    }

    /// Waits before a stream is opened again; false when it should not be (an old Work42, a missing declaration, or the task was
    /// cancelled). A plain failure waits `retryDelay`. A refusal waits until `permissionGranted()` says the permission is granted,
    /// looking every `permissionRecheck`, so nobody is asked again and again.
    @MainActor
    func waitToRetry(
        retryDelay: Duration, permissionRecheck: Duration, permissionGranted: @MainActor () async -> Bool
    ) async -> Bool {
        guard canRecoverByItself else { return false }
        if needsPermission {
            while !Task.isCancelled {
                try? await Task.sleep(for: permissionRecheck)
                if await permissionGranted() { break }
            }
        } else {
            try? await Task.sleep(for: retryDelay)
        }
        return !Task.isCancelled
    }

    /// Short trace form: stable, no free text from the host.
    var traceName: String {
        switch self {
        case .notDeclared: return "not-declared"
        case .denied: return "denied"
        case .hostLacks: return "host-lacks"
        case .streamEnded: return "stream-ended"
        case .failed: return "failed"
        }
    }
}
