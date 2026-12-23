// MeetBackgroundHolds.swift — a meeting's session runs its plugin agents while the meeting is near, with no one opening it (WOR-1082).
//
// The accessory text ("Starts in N min" → "Live · N min left" → "Ended") and the session info come from agents that Work42 only
// runs for a session that is open or watched. A session minted for a meeting and never opened has none. So the always-running
// Calendar agent asks Work42 to open the meeting's session *in the background* (`session_open_background`: its agents run, no
// window, no focus, no agent process) from an hour before the start until five minutes after the end, and lets go (`session_close_background`)
// when the event is gone, moved out of that window, or the agent stops.
//
// Work42 enforces the limits (at most 3 hours per hold, at most 4 sessions held at once, released on archive and quit), so a
// pile of meetings never runs at once. This file only decides *which* sessions to hold and until when: `plan` is pure, `MeetBackgroundHolder`
// diffs the plan against what it already asked for and calls Work42 only when something changed.

import Foundation
import Work42PluginKit

enum MeetBackgroundHolds {

    /// How long before the start the session is held.
    static let lead: TimeInterval = 3600
    /// How long after the end it is held, so "Ended" shows and a late finish is still counted.
    static let tail: TimeInterval = 5 * 60

    /// The sessions to hold at `now`, each with the moment to let go: events that have a session, are not all-day, and are within
    /// `lead` of their start up to `tail` after their end. A session on several events (a series) keeps the latest end.
    static func plan(events: [CalEvent], now: Date) -> [String: Date] {
        var held: [String: Date] = [:]
        for event in events where !event.allDay && event.status != .canceled {
            guard let sessionId = event.sessionId, !sessionId.isEmpty else { continue }
            let until = event.endsAt.addingTimeInterval(tail)
            guard now >= event.startsAt.addingTimeInterval(-lead), now < until else { continue }
            if let existing = held[sessionId], existing >= until { continue }
            held[sessionId] = until
        }
        return held
    }
}

/// Keeps Work42's holds equal to the plan. One per Calendar agent; it asks only for what changed.
@MainActor
final class MeetBackgroundHolder {

    typealias Call = @MainActor (_ tool: String, _ arguments: [String: WidgetJSONValue]) async -> Bool

    private let call: Call
    /// What Work42 was last asked to hold: session → the end it was given.
    private(set) var held: [String: Date] = [:]

    init(call: @escaping Call) { self.call = call }

    /// Brings Work42's holds in line with `plan`: asks for new or moved ones, lets go of those no longer wanted. A call that
    /// fails (Work42 refused: over the limit, archived) is not remembered, so the next cycle tries again only if still wanted.
    func sync(plan: [String: Date]) async {
        for (sessionId, until) in plan.sorted(by: { $0.key < $1.key }) where held[sessionId] != until {
            let ok = await call("session_open_background", [
                "session_id": .string(sessionId),
                "until": .string(ISO8601DateFormatter().string(from: until)),
                "reason": .string("meeting"),
            ])
            if ok { held[sessionId] = until }
        }
        for sessionId in held.keys.sorted() where plan[sessionId] == nil {
            _ = await call("session_close_background", ["session_id": .string(sessionId)])
            held[sessionId] = nil
        }
    }

    /// The agent stopped: let go of everything.
    func releaseAll() async { await sync(plan: [:]) }
}
