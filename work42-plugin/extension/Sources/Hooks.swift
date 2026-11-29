// Hooks.swift — meet42's onCreate session hook.
//
// The hook links a new session to its calendar event in the plugin's own store (`PluginStore`): the event id -> session id and
// session directory the Calendar's reconciler and the mic-detection flow look up. It runs no command.
//
// The session keeps only the calendar event id: `meeting/event_id` is seeded declaratively from
// session-types/event.json's `args` (SessionMint's generic arg->storage path) before onCreate ever runs, and
// the widgets and the agent read the event live through Work42's calendar service. There is no
// meeting.json. This hook only consumes that same `event_id` from `context.params`.
//
// onCreate fires only on a genuinely new session insert (SessionMint.finishMint's `guard inserted else
// { return }`), never on a re-mint — so the link runs exactly once per event session.

import Foundation
import Work42PluginKit

final class Meet42Hooks: Work42SessionHooks {
    private let store: PluginStore

    init(store: PluginStore = .shared) { self.store = store }

    func onCreate(_ context: SessionCreateContext) async throws {
        // Ad-hoc event (no calendar event_id): nothing to link — the
        // session just opens with empty states.
        guard case .string(let eventId)? = context.params["event_id"],
              !eventId.isEmpty else { return }

        // Links the new session back to its calendar event so the next detection finds a session for it (`resolveNow` reads the link
        // back as `sessionId`/`sessionDir`) instead of minting a second one. This is the dedup hook: both the detection pill's YES
        // path and the T-15 reconciler go through onCreate, so both link via this single write. The session directory lets a LATER
        // detection resolve this session's worktree, so the detection agent's YES path can record into it.
        // A failed link means the NEXT detection creates a second session (accepted risk, not a fatal error for the session itself):
        // it is traced, not thrown.
        do {
            try store.linkSession(eventId: eventId, sessionId: context.sessionId, sessionDir: context.worktreePath)
        } catch {
            Meet42Trace.log("hooks", "link-failed", ["eventId": eventId, "error": String(describing: error)])
        }
    }
}
