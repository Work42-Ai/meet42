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
}
