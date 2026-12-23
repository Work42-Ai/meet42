// EventSessionRaceTests.swift — WOR-1082: one session per occurrence of a calendar event, however many paths ask for it.
//
// The paths are the reconcile cycle's scheduled start (every 30 s), the Calendar's "Create session now" button and the iPad's
// `open_event_session` tool. They share `PluginStore.claimCreate` (through `EventSessionRequest` and `PrepReconciler.sync`).
// "Created" below is a counter in a fake intent host: the real `session.open` is Work42's, and is covered by its own tests
// (`SchedulerEventSessionTests` in the app repo for the id and the single flight at the mint).

import Foundation
import Testing
import Work42PluginKit
@testable import Meet42PluginWidgets

private func tempFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("meet42-race-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func calendarEvent(_ id: String, in minutes: Double, title: String = "Standup") -> CalendarEvent {
    let start = t0.addingTimeInterval(minutes * 60)
    return CalendarEvent(id: id, title: title, start: start, end: start.addingTimeInterval(30 * 60), calendar: "Work", calendarId: "cal-1")
}

private let assisted = AssistModes(calendars: ["cal-1": .assisted])

/// The fake intent host: counts the sessions "created", slowly, so overlapping asks really overlap.
private actor FakeHost {
    private(set) var created = 0
    func create(delay: Duration = .milliseconds(80)) async {
        created += 1
        try? await Task.sleep(for: delay)
    }
}

private func plan(_ events: [CalendarEvent]) -> [PrepEntry] {
    PrepReconciler.plan(events: events.map { CalEvent(calendar: $0, link: nil) }, modes: assisted)
}

@Suite("one session per event occurrence (WOR-1082)")
struct EventSessionRaceTests {

    @Test("the scheduled start and the button name an occurrence the same way, so Work42 derives the same id")
    func samePathsSameTitle() throws {
        let event = calendarEvent("host-1", in: 10)
        let entry = try #require(plan([event]).first)
        let composite = MeetEventKey.composite(for: event)
        // What CalendarWidget.createEventSession and the open_event_session tool send as the name.
        let buttonTitle = MeetEventKey.start(fromComposite: composite).map { MeetEventKey.sessionTitle("Standup", start: $0) }
        #expect(entry.eventId == composite)
        #expect(entry.title == buttonTitle)
    }

    @Test("several paths asking at once for the same occurrence create it once")
    func concurrentAsksCreateOnce() async throws {
        let store = PluginStore(folder: tempFolder())
        let host = FakeHost()
        let id = MeetEventKey.composite(for: calendarEvent("host-1", in: 10))
        let claims = try await withThrowingTaskGroup(of: CreateClaim.self) { group in
            for _ in 0..<8 {
                group.addTask { try await EventSessionRequest.run(eventId: id, store: store, now: t0) { await host.create() } }
            }
            var all: [CreateClaim] = []
            for try await claim in group { all.append(claim) }
            return all
        }
        #expect(await host.created == 1)
        #expect(claims.filter { $0 == .claimed }.count == 1)
        #expect(claims.filter { $0 == .inFlight }.count == 7)
    }

    @Test("the scheduled start, then the button before the session is linked: one create, and the button is told it is in progress")
    func schedulerThenButton() async throws {
        let store = PluginStore(folder: tempFolder())
        let host = FakeHost()
        let entries = plan([calendarEvent("host-1", in: 10)])   // T-15 has passed: due
        // The cycle claims and adds (the scheduler's fire is the create).
        let sync = PrepReconciler.sync(entries: entries, store: store, now: t0)
        #expect(sync.add.count == 1)
        await host.create()
        let claim = try await EventSessionRequest.run(eventId: entries[0].eventId, store: store, now: t0.addingTimeInterval(5)) {
            await host.create()
        }
        #expect(claim == .inFlight)
        #expect(await host.created == 1)
    }

    @Test("the button, then the cycle before the session is linked: the entry is kept (not cancelled) and not added again")
    func buttonThenScheduler() async throws {
        let store = PluginStore(folder: tempFolder())
        let host = FakeHost()
        let entries = plan([calendarEvent("host-1", in: 10)])
        try await EventSessionRequest.run(eventId: entries[0].eventId, store: store, now: t0) { await host.create() }
        let sync = PrepReconciler.sync(entries: entries, store: store, now: t0.addingTimeInterval(30))
        #expect(sync.add.isEmpty)
        #expect(sync.desired == [entries[0].key])
        #expect(await host.created == 1)
    }

    @Test("the cycle repeating every 30 s while the first create is still running adds the entry once")
    func cycleDoesNotReAddWhileInFlight() {
        let store = PluginStore(folder: tempFolder())
        let entries = plan([calendarEvent("host-1", in: 10)])
        var added = 0
        for cycle in 0..<5 {   // 0 s ... 120 s, the session never gets linked
            let sync = PrepReconciler.sync(entries: entries, store: store, now: t0.addingTimeInterval(Double(cycle) * 30))
            added += sync.add.count
            #expect(sync.desired == [entries[0].key])
        }
        #expect(added == 1)
    }

    @Test("a plan made before the hook linked the session no longer schedules it")
    func stalePlanAfterLink() throws {
        let store = PluginStore(folder: tempFolder())
        let entries = plan([calendarEvent("host-1", in: 10), calendarEvent("host-2", in: 600)])
        // The hook links host-1's session after the calendar read that produced `entries`.
        try store.linkSession(eventId: entries[0].eventId, sessionId: "S1")
        try store.linkSession(eventId: entries[1].eventId, sessionId: "S2")
        let sync = PrepReconciler.sync(entries: entries, store: store, now: t0)
        #expect(sync.add.isEmpty && sync.desired.isEmpty)   // due and far-off alike: cancelled, not re-added
    }

    @Test("after a restart (a new store on the same folder) a pending ask still holds; linked ends it; a stale one is retried")
    func acrossRestart() throws {
        let folder = tempFolder()
        let id = MeetEventKey.composite(for: calendarEvent("host-1", in: 10))
        #expect(try PluginStore(folder: folder).claimCreate(eventId: id, now: t0) == .claimed)

        let restarted = PluginStore(folder: folder)
        #expect(try restarted.claimCreate(eventId: id, now: t0.addingTimeInterval(20)) == .inFlight)

        // The create never finished: after the TTL the next ask is allowed again (a failed mint is retried).
        let later = t0.addingTimeInterval(PluginStore.createClaimTTL + 1)
        #expect(try restarted.claimCreate(eventId: id, now: later) == .claimed)

        // The hook links the session: from then on every ask answers with it, now or after another restart.
        try restarted.linkSession(eventId: id, sessionId: "S1", sessionDir: "/w")
        #expect(try PluginStore(folder: folder).claimCreate(eventId: id, now: later) == .linked(sessionId: "S1"))
        #expect(try PluginStore(folder: folder).claimCreate(eventId: id, now: later.addingTimeInterval(86_400)) == .linked(sessionId: "S1"))
    }

    @Test("a create that fails gives the claim back, so the next ask is not held for the whole TTL")
    func failedCreateReleases() async throws {
        struct Boom: Error {}
        let store = PluginStore(folder: tempFolder())
        let id = "host-1:2026-12-23T19:30:00.000Z"
        await #expect(throws: Boom.self) {
            try await EventSessionRequest.run(eventId: id, store: store, now: t0) { throw Boom() }
        }
        #expect(try store.claimCreate(eventId: id, now: t0.addingTimeInterval(1)) == .claimed)
    }

    @Test("a moved meeting is a new occurrence: the old entry is cancelled, the new one scheduled once under its own key and title")
    func movedMeeting() throws {
        let store = PluginStore(folder: tempFolder())
        let original = plan([calendarEvent("host-1", in: 120)])[0]
        let moved = plan([calendarEvent("host-1", in: 180)])[0]
        #expect(original.eventId != moved.eventId && original.key != moved.key && original.title != moved.title)

        // Not created yet: the cycle after the move schedules only the new key; the old one drops out of `desired` (cancelled).
        var scheduledKeys: Set<String> = PrepReconciler.sync(entries: [original], store: store, now: t0).desired
        let after = PrepReconciler.sync(entries: [moved], store: store, now: t0)
        #expect(after.add == [moved] && after.desired == [moved.key])
        #expect(scheduledKeys.subtracting(after.desired) == [original.key])
        scheduledKeys = after.desired

        // Already created for the old time: the moved occurrence has its own key, so it is asked for on its own
        // (the plugin cannot tell a moved one-off from the next occurrence of a series; see the PR).
        try store.linkSession(eventId: original.eventId, sessionId: "S-OLD")
        #expect(try store.claimCreate(eventId: moved.eventId, now: t0) == .claimed)
    }

    @Test("a links file written before the claim existed still reads, and keeps its sessions")
    func legacyLinksFile() throws {
        let folder = tempFolder()
        let dir = folder.appendingPathComponent("plugin-store", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"version":1,"links":{"e1":{"sessionId":"S1","sessionDir":"/w","prepFiredAt":"2026-11-20T00:00:00.000Z"}}}"#.utf8)
            .write(to: dir.appendingPathComponent("links.json"))
        let store = PluginStore(folder: folder)
        #expect(store.link(for: "e1") == SessionLink(sessionId: "S1", sessionDir: "/w", prepFiredAt: "2026-11-20T00:00:00.000Z"))
        #expect(try store.claimCreate(eventId: "e1", now: t0) == .linked(sessionId: "S1"))
    }
}
