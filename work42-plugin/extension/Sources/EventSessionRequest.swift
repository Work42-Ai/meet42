// EventSessionRequest.swift — the one door every way of creating an event's session goes through (WOR-1082).
//
// The ways are the Calendar's "Create session now" button, the iPad's `open_event_session` tool and the reconcile cycle's scheduled
// start. Each asks `PluginStore.claimCreate` first: the claim is written to `links.json` before anything is created, so two paths
// asking at once (or one asking again before the first session is linked) get exactly one create.

import Foundation

/// The event's session is already being created by another path; the caller does not create a second one.
struct EventSessionPending: LocalizedError {
    var errorDescription: String? { "This event's session is being created. Try again in a moment." }
}

nonisolated enum EventSessionRequest {

    /// Runs `create` when this path wins the claim for `eventId` (the composite id) and gives the claim back if it throws. Returns
    /// what the claim said, so a caller can tell "created" (`.claimed`) from "already there" (`.linked`) and "being created".
    @discardableResult
    static func run(
        eventId: String, store: PluginStore, now: Date = Date(),
        isolation: isolated (any Actor)? = #isolation, create: () async throws -> Void
    ) async throws -> CreateClaim {
        let claim = try store.claimCreate(eventId: eventId, now: now)
        guard claim == .claimed else { return claim }
        do {
            try await create()
        } catch {
            try? store.releaseCreate(eventId: eventId)
            throw error
        }
        return claim
    }

    /// A call's session for an event: the one it already has, the one another path is creating right now (waited for), or one
    /// created here under the claim. `create` returns the new session's id (nil: it could not be created). Never two creates for the
    /// same occurrence, whether the other asker is the scheduled start, the button, or a second detection of the same call.
    static func sessionForCall(
        eventId: String, store: PluginStore, now: Date = Date(), waits: Int = 60, pause: Duration = .milliseconds(500),
        isolation: isolated (any Actor)? = #isolation, create: () async throws -> String?
    ) async throws -> (sessionId: String, created: Bool) {
        switch try store.claimCreate(eventId: eventId, now: now) {
        case .linked(let sessionId):
            return (sessionId, false)
        case .claimed:
            do {
                guard let sessionId = try await create(), !sessionId.isEmpty else { throw EventSessionPending() }
                // The onCreate hook links it too; this ends the claim even if the hook could not.
                try? store.linkSession(eventId: eventId, sessionId: sessionId)
                return (sessionId, true)
            } catch {
                try? store.releaseCreate(eventId: eventId)
                throw error
            }
        case .inFlight:
            for _ in 0..<waits {
                try await Task.sleep(for: pause)
                if let sessionId = store.link(for: eventId)?.sessionId, !sessionId.isEmpty { return (sessionId, false) }
            }
            throw EventSessionPending()
        }
    }
}
