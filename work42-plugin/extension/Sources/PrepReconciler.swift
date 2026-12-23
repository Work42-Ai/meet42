// PrepReconciler.swift — what the Calendar's background agent derives from the calendars and the plugin store (WOR-901 slice 2).
//
//   • `PrepReconciler.entries`: the sessions to schedule at T-15 min, one per assisted event that has no session yet. The agent adds
//     each to Work42's scheduler under its stable `mtg:<id>` key and cancels keys that drop out.
//   • `NowEvent.resolve`: the current or imminent meeting a detected call belongs to, with the session recorded for it.
//
// Both read events from `services.calendar` and modes and session links from `PluginStore`; neither runs a command.

import Foundation
import Work42PluginKit

/// One session the reconciler wants scheduled.
struct PrepEntry: Equatable {
    let eventId: String
    let key: String
    let title: String
    /// The session type to start (`AssistModes.effectiveType`).
    let typeId: String
    /// When to start it: 15 minutes before the event.
    let at: Date

    static let lead: TimeInterval = 15 * 60

    static func key(for eventId: String) -> String { "mtg:\(eventId)" }
}

enum PrepReconciler {

    /// How far ahead events are considered.
    static let lookAhead: TimeInterval = 30 * 86_400

    /// The sessions to schedule: an assisted event (its own mode, else its calendar's) that has no session yet. An event that already
    /// has one (created on demand, or automatically earlier) gets no second one.
    static func plan(events: [CalEvent], modes: AssistModes) -> [PrepEntry] {
        events.compactMap { event in
            guard modes.effectiveMode(eventId: event.id, calendarId: event.calendarId) == .assisted else { return nil }
            if let sessionId = event.sessionId, !sessionId.isEmpty { return nil }
            // The same title the Calendar's button and the iPad tool give this occurrence (`MeetEventKey.sessionTitle`): the
            // session id is a hash of it, so a scheduled start and a manual one are the same session, not two.
            return PrepEntry(eventId: event.id, key: PrepEntry.key(for: event.id),
                             title: MeetEventKey.sessionTitle(event.title, start: event.startsAt),
                             typeId: modes.effectiveType(eventId: event.id, calendarId: event.calendarId),
                             at: event.startsAt.addingTimeInterval(-PrepEntry.lead))
        }
    }

    /// What one reconcile cycle sends to Work42's scheduler.
    struct SchedulerSync: Equatable {
        /// Entries to (re-)add, in plan order.
        var add: [PrepEntry] = []
        /// Keys the scheduler should hold after this cycle; every other key this agent added earlier is cancelled.
        var desired: Set<String> = []
    }

    /// Entries this close to firing (one cycle is 30 s) take the event's create claim first, so the cycle after them does not
    /// re-add an entry whose session is being created.
    static let claimWindow: TimeInterval = 45

    /// Decides the cycle against the store as it is NOW, not as the plan's calendar read saw it: the link is read again, and an
    /// entry about to fire takes the event's create claim (`PluginStore.claimCreate`, the gate the Calendar's button and the
    /// iPad tool use too). An event linked since the plan needs no entry; one whose session is being created keeps its entry
    /// (cancelling would cancel the fire) and is not re-added.
    static func sync(entries: [PrepEntry], store: PluginStore, now: Date = Date()) -> SchedulerSync {
        var result = SchedulerSync()
        for entry in entries {
            if entry.at <= now.addingTimeInterval(claimWindow) {
                switch (try? store.claimCreate(eventId: entry.eventId, now: now)) ?? .claimed {
                case .linked: continue
                case .inFlight: result.desired.insert(entry.key)
                case .claimed: result.desired.insert(entry.key); result.add.append(entry)
                }
            } else {
                if let sessionId = store.link(for: entry.eventId)?.sessionId, !sessionId.isEmpty { continue }
                result.desired.insert(entry.key)
                result.add.append(entry)
            }
        }
        return result
    }

    /// Reads the next 30 days of events from the calendar service and the modes and links from the store, and plans from them.
    /// Throws what the calendar service throws (a host without it, or Calendar access not granted), so the caller can name it.
    static func entries(calendar: any WidgetCalendarService, store: PluginStore, now: Date = Date()) async throws -> [PrepEntry] {
        plan(events: try await events(calendar: calendar, store: store, now: now), modes: store.modes())
    }

    /// The next 30 days of events, each with the session this plugin recorded for it. One read serves both the sessions to schedule
    /// (`plan`) and the sessions to keep running (`MeetBackgroundHolds.plan`).
    static func events(calendar: any WidgetCalendarService, store: PluginStore, now: Date = Date()) async throws -> [CalEvent] {
        let found = try await calendar.events(from: now, to: now.addingTimeInterval(lookAhead))
        let links = store.allLinks()
        return found.map { CalEvent(calendar: $0, link: links[MeetEventKey.composite(for: $0)]) }
    }
}

extension CalEvent {
    /// The person's own answer to the invitation is "declined".
    var declinedByMe: Bool { attendees.contains { $0.isCurrentUser && $0.status == .declined } }
}

/// What a detected call does about the session, decided from the event it belongs to.
enum CallSessionPlan: Equatable {
    /// No event, or one that has no session and is not assisted: the call gets an ad-hoc session.
    case adHoc
    /// The event already has this session (in any assist mode): the call is recorded into it.
    case existing(sessionId: String)
    /// An assisted event with no session yet: the call creates the event's session (once, through the claim).
    case createForEvent

    static func decide(event: NowEvent?, modes: AssistModes) -> CallSessionPlan {
        guard let event else { return .adHoc }
        if let sessionId = event.sessionId, !sessionId.isEmpty { return .existing(sessionId: sessionId) }
        return modes.effectiveMode(eventId: event.id, calendarId: event.calendarId) == .assisted ? .createForEvent : .adHoc
    }
}

/// An event a call can be attached to: what mic detection needs of it.
struct NowEvent: Equatable {
    let id: String
    let calendarId: String
    let title: String
    let startsAt: Date
    let endsAt: Date
    let source: String?
    /// The session already minted for this event; nil means the record-to-create path.
    let sessionId: String?
    let sessionDir: String?

    /// A call this close to an event's start belongs to it.
    static let imminentWindow: TimeInterval = 5 * 60
    /// Events that started this long ago are still candidates (a long meeting).
    static let lookBehind: TimeInterval = 12 * 3600
    static let lookAhead: TimeInterval = 3600

    /// The meeting a call belongs to. A candidate is an event whose window (five minutes before its start to its end) holds `now` and
    /// that is not canceled, not all-day and not declined by the person. Of several, the one whose start is NEAREST to `now` wins
    /// (an earlier meeting that ran over loses to the one that is just starting); equal distances go to the earlier start, then the
    /// smaller id, so two overlapping events always give the same answer.
    static func resolve(events: [CalEvent], links: [String: SessionLink], now: Date) -> NowEvent? {
        let candidates = events.filter {
            $0.status != .canceled && !$0.allDay && !$0.declinedByMe
                && $0.startsAt.addingTimeInterval(-imminentWindow) <= now && now <= $0.endsAt
        }
        let chosen = candidates.min { a, b in
            let (da, db) = (abs(a.startsAt.timeIntervalSince(now)), abs(b.startsAt.timeIntervalSince(now)))
            if da != db { return da < db }
            if a.startsAt != b.startsAt { return a.startsAt < b.startsAt }
            return a.id < b.id
        }
        guard let chosen else { return nil }
        let link = links[chosen.id]
        return NowEvent(id: chosen.id, calendarId: chosen.calendarId, title: chosen.title, startsAt: chosen.startsAt,
                        endsAt: chosen.endsAt, source: chosen.source.rawValue,
                        sessionId: chosen.sessionId ?? link?.sessionId, sessionDir: link?.sessionDir)
    }

    /// Reads the surrounding window from the calendar service and resolves. Nil when the calendar cannot be read: a call is then
    /// treated as ad hoc rather than attached to a guess.
    static func resolve(calendar: any WidgetCalendarService, store: PluginStore, now: Date = Date()) async -> NowEvent? {
        guard let found = try? await calendar.events(from: now.addingTimeInterval(-lookBehind), to: now.addingTimeInterval(lookAhead))
        else { return nil }
        let links = store.allLinks()
        let events = found.map { CalEvent(calendar: $0, link: links[MeetEventKey.composite(for: $0)]) }
        return resolve(events: events, links: links, now: now)
    }
}
