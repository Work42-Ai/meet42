// CallDetectionSessionTests.swift — WOR-1082 (Behaviour B): a detected call goes to its calendar event's session, never an ad-hoc one
// beside it. The matching rule is `NowEvent.resolve`; what to do about the session is `CallSessionPlan`; the create goes through
// `EventSessionRequest.sessionForCall` (the claim the button and the scheduled start share). A counter stands in for `session_start`.

import Foundation
import Testing
import Work42PluginKit
@testable import Meet42PluginWidgets

private func tempFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("meet42-call-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func event(_ id: String, in minutes: Double, lasting: Double = 30, status: String? = nil, allDay: Bool = false,
                   myAnswer: String? = nil) -> CalendarEvent {
    let start = now.addingTimeInterval(minutes * 60)
    var e = CalendarEvent(id: id, title: "Standup", start: start, end: start.addingTimeInterval(lasting * 60), calendar: "Work",
                          calendarId: "cal-1", status: status)
    e.isAllDay = allDay
    if let myAnswer {
        e.attendeeDetails = [CalendarAttendee(name: "Me", email: "me@x.io", status: myAnswer, isOrganizer: false, isCurrentUser: true)]
    }
    return e
}

private func resolve(_ events: [CalendarEvent], store: PluginStore) -> NowEvent? {
    let links = store.allLinks()
    return NowEvent.resolve(
        events: events.map { CalEvent(calendar: $0, link: links[MeetEventKey.composite(for: $0)]) }, links: links, now: now)
}

private let assisted = AssistModes(calendars: ["cal-1": .assisted])

private actor FakeSessionStart {
    private(set) var created = 0
    func start(delay: Duration = .milliseconds(60)) async -> String {
        created += 1
        let id = "S-\(created)"
        try? await Task.sleep(for: delay)
        return id
    }
}

@Suite("a detected call and its event's session (WOR-1082)")
struct CallDetectionSessionTests {

    // MARK: Which event

    @Test("the call belongs to the overlapping event whose start is nearest; ties go to the earlier start, then the smaller id, in any input order")
    func nearestStartDeterministic() {
        let store = PluginStore(folder: tempFolder())
        let early = event("a-early", in: -20, lasting: 60), late = event("b-late", in: -2, lasting: 60)
        #expect(resolve([early, late], store: store)?.id == MeetEventKey.composite(for: late))
        #expect(resolve([late, early], store: store)?.id == MeetEventKey.composite(for: late))
        // Same start: the id decides, whichever order the calendar lists them in.
        let one = event("id-1", in: -3), two = event("id-2", in: -3)
        let expected = [MeetEventKey.composite(for: one), MeetEventKey.composite(for: two)].min()
        #expect(resolve([one, two], store: store)?.id == expected)
        #expect(resolve([two, one], store: store)?.id == expected)
    }

    @Test("canceled, all-day and declined events never match; an unanswered or accepted one does; no event at all means ad hoc")
    func eligibility() {
        let store = PluginStore(folder: tempFolder())
        #expect(resolve([event("c", in: -5, status: "canceled")], store: store) == nil)
        #expect(resolve([event("d", in: -5, allDay: true)], store: store) == nil)
        #expect(resolve([event("x", in: -5, myAnswer: "declined")], store: store) == nil)
        #expect(resolve([event("p", in: -5, myAnswer: "pending")], store: store) != nil)
        #expect(resolve([event("y", in: -5, myAnswer: "accepted")], store: store) != nil)
        // A declined one next to an accepted one: the accepted one, even if the declined one starts nearer.
        let picked = resolve([event("x", in: -1, myAnswer: "declined"), event("y", in: -10, myAnswer: "accepted")], store: store)
        #expect(picked?.id == MeetEventKey.composite(for: event("y", in: -10)))
        // Outside every window: nothing, so the call is ad hoc.
        #expect(resolve([event("later", in: 6), event("over", in: -40)], store: store) == nil)
        #expect(CallSessionPlan.decide(event: nil, modes: assisted) == .adHoc)
    }

    // MARK: What to do about the session

    @Test("a linked session is recorded into in any mode; an unlinked event is created only when assisted; otherwise ad hoc")
    func plan() throws {
        let store = PluginStore(folder: tempFolder())
        let e = event("host", in: -5)
        let id = MeetEventKey.composite(for: e)
        #expect(CallSessionPlan.decide(event: resolve([e], store: store), modes: assisted) == .createForEvent)
        #expect(CallSessionPlan.decide(event: resolve([e], store: store), modes: AssistModes()) == .adHoc)
        try store.linkSession(eventId: id, sessionId: "S1")
        #expect(CallSessionPlan.decide(event: resolve([e], store: store), modes: assisted) == .existing(sessionId: "S1"))
        #expect(CallSessionPlan.decide(event: resolve([e], store: store), modes: AssistModes()) == .existing(sessionId: "S1"))
    }

    // MARK: Creating it once

    @Test("a call during an event whose session is linked records into it and creates nothing")
    func linkedSession() async throws {
        let store = PluginStore(folder: tempFolder())
        let host = FakeSessionStart()
        let id = MeetEventKey.composite(for: event("host", in: -5))
        try store.linkSession(eventId: id, sessionId: "S1")
        let got = try await EventSessionRequest.sessionForCall(eventId: id, store: store, now: now) { await host.start() }
        #expect(got.sessionId == "S1" && !got.created)
        #expect(await host.created == 0)
    }

    @Test("a call during an assisted event with no session creates the event's session once; a second detection of the call uses it")
    func noSessionYetThenDetectedAgain() async throws {
        let store = PluginStore(folder: tempFolder())
        let host = FakeSessionStart()
        let id = MeetEventKey.composite(for: event("host", in: -5))
        let first = try await EventSessionRequest.sessionForCall(eventId: id, store: store, now: now) { await host.start() }
        #expect(first.created && first.sessionId == "S-1")
        // The call is detected again straight away (a new call id, the same event): the claim is already linked.
        let again = try await EventSessionRequest.sessionForCall(eventId: id, store: store, now: now) { await host.start() }
        #expect(!again.created && again.sessionId == "S-1")
        #expect(await host.created == 1)
    }

    @Test("two detections at once, or a detection while the scheduled start is creating the session, create it once")
    func concurrent() async throws {
        let store = PluginStore(folder: tempFolder())
        let host = FakeSessionStart()
        let id = MeetEventKey.composite(for: event("host", in: -5))
        let results = try await withThrowingTaskGroup(of: (sessionId: String, created: Bool).self) { group in
            // One is the scheduled start / button (claims, creates, links); the rest are detections that arrive meanwhile.
            group.addTask {
                try await EventSessionRequest.sessionForCall(eventId: id, store: store, now: now) { await host.start(delay: .milliseconds(150)) }
            }
            for _ in 0..<4 {
                group.addTask {
                    try await Task.sleep(for: .milliseconds(20))
                    return try await EventSessionRequest.sessionForCall(
                        eventId: id, store: store, now: now, waits: 100, pause: .milliseconds(10)) { await host.start() }
                }
            }
            var all: [(sessionId: String, created: Bool)] = []
            for try await r in group { all.append(r) }
            return all
        }
        #expect(await host.created == 1)
        #expect(Set(results.map(\.sessionId)) == ["S-1"])
        #expect(results.filter(\.created).count == 1)
    }

    @Test("a create that fails gives the claim back, so the next detection can create it; one that never finishes is reported, not duplicated")
    func failureAndStall() async throws {
        struct Boom: Error {}
        let store = PluginStore(folder: tempFolder())
        let host = FakeSessionStart()
        let id = MeetEventKey.composite(for: event("host", in: -5))
        await #expect(throws: Boom.self) {
            try await EventSessionRequest.sessionForCall(eventId: id, store: store, now: now) { throw Boom() }
        }
        // nil from `session_start` (could not create) is a failure too, and releases.
        await #expect(throws: EventSessionPending.self) {
            try await EventSessionRequest.sessionForCall(eventId: id, store: store, now: now) { nil }
        }
        let ok = try await EventSessionRequest.sessionForCall(eventId: id, store: store, now: now) { await host.start() }
        #expect(ok.created)

        // Somebody else holds the claim and never links: the detection waits a bounded time, then throws; it creates nothing.
        let other = MeetEventKey.composite(for: event("other", in: -5))
        _ = try store.claimCreate(eventId: other, now: now)
        await #expect(throws: EventSessionPending.self) {
            try await EventSessionRequest.sessionForCall(eventId: other, store: store, now: now, waits: 3, pause: .milliseconds(5)) {
                await host.start()
            }
        }
        #expect(await host.created == 1)
    }
}
