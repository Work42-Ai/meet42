import Foundation
import Testing
import Work42PluginKit
@testable import Meet42PluginWidgets

actor RemoteTools: WidgetPluginToolService {
    struct Call: Sendable { let mcp: String; let tool: String; let arguments: [String: WidgetJSONValue]; let id: UUID }
    var calls: [Call] = []
    var failure: PluginToolFailure?
    var delay: Duration = .zero
    var listing = MeetEventList(events: [])
    func list(_ value: MeetEventList) { listing = value }
    func fail(_ value: PluginToolFailure?) { failure = value }
    func delay(_ value: Duration) { delay = value }
    func call(mcp: String, tool: String, arguments: [String: WidgetJSONValue], requestId: UUID) async throws -> PluginToolResult {
        calls.append(Call(mcp: mcp, tool: tool, arguments: arguments, id: requestId))
        try await Task.sleep(for: delay)
        if let failure { throw failure }
        switch tool {
        case "recording_status", "start_recording", "stop_recording":
            return try .structured(MeetRecordingStatus(recording: true, thisSession: true, startedAt: nil, app: "Test", recordingDir: "/mac/session"))
        case "read_transcript": return try .structured(MeetTranscriptAnswer(lines: [], total: 0, recording: true))
        case "list_events": return try .structured(listing)
        case "set_preference": return try .structured(AssistModes())
        case "get_event": return try .structured(listing.events[0])
        default: throw PluginToolFailure(code: "unknown_tool", message: tool)
        }
    }
}

@MainActor @Suite("Meet iPad tool transport")
struct MeetPluginToolsTransportTests {
    @Test("status, transcript and calendar windows call only the declared MCPs")
    func routes() async throws {
        let tools = RemoteTools()
        let transport = MeetPluginToolsTransport(tools: tools)
        #expect(try await transport.status().thisSession)
        #expect(try await transport.transcript().recording)
        let from = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try await transport.events(from: from, to: from.addingTimeInterval(3600))
        let calls = await tools.calls
        #expect(calls.map(\.mcp) == ["recordings", "recordings", "calendar"])
        #expect(calls.map(\.tool) == ["recording_status", "read_transcript", "list_events"])
        #expect(calls[2].arguments["from"] == .string(MeetEventSummary.iso(from)))
        #expect(Set(calls.map(\.id)).count == 3)
        #expect(CalendarWidget().mcpTools[0].tools.map(\.id) == ["get_event", "list_events", "open_event_session", "cancel_event_schedule", "set_preference"])
    }

    @Test("a timed-out start or stop is unknown, not replayed by reconnect refresh")
    func noReplay() async throws {
        for start in [true, false] {
            let tools = RemoteTools()
            let model = RemoteRecordingModel(tools: tools)
            await tools.fail(PluginToolFailure(code: "mac_unreachable", message: "The Mac did not answer in time"))
            await model.record(start: start)
            #expect(model.actionProblem?.contains("Check the current state on your Mac") == true)
            await tools.fail(nil)
            await model.refresh()
            await model.refresh()
            let calls = await tools.calls
            #expect(calls.filter { $0.tool == (start ? "start_recording" : "stop_recording") }.count == 1)
            #expect(model.status?.thisSession == true && model.problem == nil)
            #expect(model.actionProblem != nil, "a read must not erase the uncertain action warning")
        }
    }

    @Test("cancelling an in-flight recording mutation reports unknown without replay")
    func cancelMutation() async throws {
        let tools = RemoteTools()
        await tools.delay(.seconds(60))
        let model = RemoteRecordingModel(tools: tools)
        let task = Task { await model.record(start: true) }
        while await tools.calls.isEmpty { await Task.yield() }
        task.cancel()
        await task.value
        #expect(model.actionProblem?.contains("Check the current state on your Mac") == true)
        #expect(!model.changing)
        #expect(await tools.calls.count == 1)
    }

    @Test("permission refusal preserves the Mac Settings instruction and never prompts")
    func permission() async {
        let tools = RemoteTools()
        let model = RemoteRecordingModel(tools: tools)
        let message = "meet42 needs microphone. Allow it on your Mac in Settings → Plugins → meet42 → Permissions."
        await tools.fail(PluginToolFailure(code: "not_permitted", message: message))
        await model.record(start: true)
        #expect(model.actionProblem == message)
        #expect(await tools.calls.count == 1)
    }

    @Test("unreachable state clears after a read refresh and waiting is visible while the Mac answers")
    func reconnect() async throws {
        let tools = RemoteTools()
        let model = RemoteRecordingModel(tools: tools)
        await tools.fail(PluginToolFailure(code: "mac_unreachable", message: "No Mac"))
        await model.refresh()
        #expect(model.problem?.contains("Mac asleep or unreachable") == true)
        await tools.fail(nil)
        await tools.delay(.milliseconds(50))
        let task = Task { await model.refresh() }
        await Task.yield()
        #expect(model.waiting)
        await task.value
        #expect(!model.waiting && model.problem == nil && model.status != nil)
    }

    @Test("cancelling polling stops reads and never starts or stops a recording")
    func cancelPolling() async throws {
        let tools = RemoteTools()
        let model = RemoteRecordingModel(tools: tools)
        let task = Task { await model.poll(interval: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(70))
        task.cancel()
        await task.value
        let count = await tools.calls.count
        try await Task.sleep(for: .milliseconds(40))
        #expect(await tools.calls.count == count)
        #expect(await tools.calls.allSatisfy { ["recording_status", "read_transcript"].contains($0.tool) })
    }

    @Test("calendar summary retains the identity, attendees and color needed by the calendar tile")
    func eventRoundTrip() throws {
        var event = CalendarEvent(id: "event", title: "Review", start: Date(timeIntervalSince1970: 1000), end: Date(timeIntervalSince1970: 2000), calendar: "Work")
        event.calendarId = "cal"
        event.calendarColor = "#112233"
        event.attendees = ["Alice"]
        let copy = try MeetEventSummary(event).calendarEvent()
        #expect(copy.id == event.id && copy.calendarId == "cal" && copy.calendarColor == "#112233")
        #expect(copy.start == event.start && copy.attendees == ["Alice"])
    }

    @Test("calendar preference tool updates the supplied Mac store and rejects invalid modes")
    func preferences() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PluginStore(folder: folder)
        let modes = try MeetCalendarPreferences.set(PluginToolArguments([
            "scope": .string("calendar"), "id": .string("cal"), "kind": .string("mode"), "value": .string("assisted")]), store: store)
        #expect(modes.calendars["cal"] == .assisted)
        #expect(throws: PluginToolFailure.self) {
            try MeetCalendarPreferences.set(PluginToolArguments([
                "scope": .string("event"), "id": .string("e"), "kind": .string("mode"), "value": .string("bad")]), store: store)
        }
    }
}
