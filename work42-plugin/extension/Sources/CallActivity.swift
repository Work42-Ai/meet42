// CallActivity.swift — noticing that a call app opened or closed the microphone, from Work42's microphone activity stream
// (`services.microphoneActivity`, SDK 3.6.0). It replaces the `meet42 watch` command with the same meaning:
//
//   • An app counts when its bundle id is one of the six call apps (`CallCatalog`), or, scoped, is the one app a meeting is in
//     (the id or `id.<anything>`: a browser's helper process holds the microphone, not the browser).
//   • The call OPENS when the first such process starts recording and CLOSES when the last one stops: only that edge is reported,
//     so a second helper starting or one of two stopping says nothing. Work42 already waits 0.5 s before it reports a stop, so a
//     call that blinks off and on never reaches here as a close.
//   • An app already recording when the stream starts (a `.snapshot`) opens the call at once, as `watch` did at launch. A scoped
//     stream that starts with nothing recording reports one close, which is how a meeting whose call already ended is noticed.

import Foundation
import Work42PluginKit

/// A call app: the name shown and the bundle id it is filed under.
nonisolated struct CallApp: Equatable, Sendable {
    var name: String
    var bundleId: String
}

nonisolated enum CallCatalog {
    /// Bundle ids of the known call and video apps with their display names (what `meet42 watch` matched).
    static let apps: [CallApp] = [
        CallApp(name: "Zoom", bundleId: "us.zoom.xos"),
        CallApp(name: "Teams", bundleId: "com.microsoft.teams2"),
        CallApp(name: "Slack", bundleId: "com.tinyspeck.slackmacgap"),
        CallApp(name: "FaceTime", bundleId: "com.apple.FaceTime"),
        CallApp(name: "Chrome", bundleId: "com.google.Chrome"),
        CallApp(name: "Safari", bundleId: "com.apple.Safari"),
    ]

    /// What to ask Work42 for: it matches each id and `id.*`.
    static var bundleIds: [String] { apps.map(\.bundleId) }

    /// The catalog entry a process belongs to (`com.google.Chrome.helper` is Chrome), or nil.
    static func app(for bundleId: String) -> CallApp? {
        apps.first { matches(bundleId, id: $0.bundleId) }
    }

    /// `bundleId` is `id` or starts with `id.`.
    static func matches(_ bundleId: String, id: String) -> Bool {
        bundleId == id || bundleId.hasPrefix(id + ".")
    }
}

/// What a change of the activity stream means for a call.
nonisolated enum CallEdge: Equatable, Sendable {
    case opened(CallApp)
    case closed
}

/// The call state machine: feed it each `MicrophoneActivityEvent`; it answers with an edge only when the call opens or closes.
nonisolated struct CallActivityTracker: Sendable {
    /// One app's id (and its helpers) to follow instead of the catalog.
    let scope: String?

    private var holders: [Int32: CallApp] = [:]
    private var wasActive = false
    private var hasComputed = false

    init(scope: String? = nil) {
        self.scope = scope
    }

    var isActive: Bool { wasActive }

    mutating func apply(_ event: MicrophoneActivityEvent) -> CallEdge? {
        switch event {
        case .snapshot(let clients):
            holders = [:]
            for client in clients { add(client) }
        case .started(let client):
            add(client)
        case .stopped(let client):
            holders[client.pid] = nil
        }
        return recompute()
    }

    /// The stream ended: nothing is known any more. The next stream starts from a snapshot, as a new `watch` did.
    mutating func reset() {
        holders = [:]
        wasActive = false
        hasComputed = false
    }

    private mutating func add(_ client: MicrophoneClient) {
        guard let raw = client.bundleId, !raw.isEmpty else { return }
        if let scope {
            guard CallCatalog.matches(raw, id: scope) else { return }
            holders[client.pid] = CallApp(name: client.name ?? scope, bundleId: raw)
        } else if let app = CallCatalog.app(for: raw) {
            holders[client.pid] = app
        }
    }

    private mutating func recompute() -> CallEdge? {
        let active = !holders.isEmpty
        let initialScopedClose = !hasComputed && scope != nil && !active
        hasComputed = true
        guard active != wasActive || initialScopedClose else { return nil }
        wasActive = active
        guard active else { return .closed }
        // The lowest pid, so the app named for a call does not change with dictionary order.
        return holders.min { $0.key < $1.key }.map { .opened($0.value) }
    }
}

/// Why a watch is not running, handed to the owner so it can clear its state and show a message.
nonisolated struct CallWatchEnd: Equatable, Sendable {
    var issue: HostServiceIssue
}

/// Follows the microphone activity stream until the task is cancelled, handing each call edge to `onEdge`.
///
/// When the stream ends (an error, or Work42 closing it, which is what taking the permission back looks like) the tracker is
/// cleared and `onEnded` says why, so the owner drops what it knew and shows a message. Then it tries again: after `retryDelay` for
/// a plain failure, and for a refused permission only once `permissionGranted()` says it is granted (so nobody is asked again and
/// again). An old Work42 or a missing declaration ends the watch for good.
@MainActor
func watchCalls(
    service: any WidgetMicrophoneActivityService,
    scope: String?,
    retryDelay: Duration = .seconds(2),
    permissionGranted: @escaping @MainActor () async -> Bool,
    permissionRecheck: Duration = .seconds(15),
    onStarted: @escaping @MainActor () -> Void = {},
    onEdge: @escaping @MainActor (CallEdge) async -> Void,
    onEnded: @escaping @MainActor (CallWatchEnd) async -> Void
) async {
    var tracker = CallActivityTracker(scope: scope)
    let bundleIds = scope.map { [$0] } ?? CallCatalog.bundleIds
    while !Task.isCancelled {
        var issue = HostServiceIssue.streamEnded
        do {
            var first = true
            for try await event in service.microphoneActivity(bundleIds: bundleIds) {
                if Task.isCancelled { return }
                if first { first = false; onStarted() }
                if let edge = tracker.apply(event) { await onEdge(edge) }
            }
        } catch {
            if Task.isCancelled { return }
            issue = HostServiceIssue.classify(error)
        }
        if Task.isCancelled { return }
        tracker.reset()
        await onEnded(CallWatchEnd(issue: issue))
        guard await issue.waitToRetry(retryDelay: retryDelay, permissionRecheck: permissionRecheck,
                                      permissionGranted: permissionGranted) else { return }
    }
}
