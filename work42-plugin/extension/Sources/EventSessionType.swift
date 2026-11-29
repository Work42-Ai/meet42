// EventSessionType.swift — the `calendar` MCP of an Event session (WOR-901).
//
// What an Event session's agent can read of its calendar: the event the session is for, and the days around it. It reads through
// `services.calendar` (Work42 holds the Calendar permission). The answers are shaped in MeetTools.swift.

import Foundation
import Work42PluginKit

@MainActor
final class EventSessionType: Work42SessionTypeMCPs {

    var mcpTools: [PluginMCPTools] {
        [
            PluginMCPTools(id: "calendar") {
                PluginTool(id: "get_event",
                           description: "The calendar event this session is for: title, time, place, organizer, attendees and their answers, notes and meeting link.",
                           input: .object(["id": .string("Optional event id; otherwise this session's event").optional])) { args, context in
                    try .structured(try await Self.event(of: context.services, eventID: try args.optionalString("id")))
                }
                PluginTool(id: "list_events",
                           description: "Events on the person's calendars between two times, soonest first (at most 200, at most 90 days).",
                           input: .object([
                               "from": .dateTime("Start of the window (ISO 8601). Default: now.").optional,
                               "to": .dateTime("End of the window (ISO 8601). Default: a week after 'from'.").optional,
                           ])) { args, context in
                    let from: Date? = try args.optionalString("from") == nil ? nil : args.date("from")
                    let to: Date? = try args.optionalString("to") == nil ? nil : args.date("to")
                    let window = try MeetEventListing.window(from: from, to: to, now: Date())
                    let events = try await context.services.calendar.events(from: window.from, to: window.to)
                    var types: [CalTypeChoice]?
                    if let value = try? await context.services.tools.call(server: "work42-session", tool: "session_types", arguments: [:], session: nil),
                       let data = try? JSONEncoder().encode(value), let rows = try? JSONDecoder().decode([CalTypeChoice].self, from: data) {
                        types = rows.filter { $0.id != "main" }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    }
                    return try .structured(MeetEventList(events: MeetEventListing.summaries(events), modes: PluginStore.shared.modes(),
                                                        links: PluginStore.shared.allLinks(), sessionTypes: types))
                }
            }
        ]
    }

    /// The linked event of a session, from its `meeting/event_id`, read through the calendar service.
    static func event(of services: SessionServices, now: Date = Date(), eventID: String? = nil) async throws -> MeetEventSummary {
        let stored = try? await services.storage.get(namespace: "meeting", key: "event_id")
        let storedID: String? = { if case .string(let value)? = stored { return value }; return nil }()
        guard let id = eventID ?? storedID, !id.isEmpty else {
            throw PluginToolFailure(code: "no_event", message: "this session has no calendar event",
                                    suggestion: "it is an ad-hoc event session; list_events shows what is on the calendar")
        }
        guard let found = try await MeetEventLoader.find(eventID: id, calendar: services.calendar, now: now) else {
            throw PluginToolFailure(code: "event_not_found", message: "that event is no longer in the calendars",
                                    suggestion: "it may have been deleted or moved far from today; list_events shows what is there")
        }
        return MeetEventSummary(found)
    }
}
