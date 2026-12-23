// PluginStoreTests.swift — the plugin's own session-link and assist-mode store, the one-time import of what meet42's old files kept
// (calendar.db, modes.json), the composite event ids, the prep reconciler and the call -> event resolution (WOR-901 slice 2).
// Every test works in a folder of its own: nothing here reads or writes the person's ~/.work42.

import Foundation
import SQLite3
import Testing
import Work42PluginKit
@testable import Meet42PluginWidgets

// MARK: - Fixtures

private func tempFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("meet42-store-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private struct Row {
    var eventId: String?
    var sessionId: String? = nil
    var sessionDir: String? = nil
    var prepFiredAt: String? = nil
}

/// Makes a `calendar.db` with the old database's real schema (the columns the importer reads, plus the NOT NULL ones).
@discardableResult
private func makeDatabase(at folder: URL, rows: [Row], keepOpenInWAL: Bool = false) -> OpaquePointer? {
    let path = folder.appendingPathComponent("calendar.db").path
    var db: OpaquePointer?
    #expect(sqlite3_open(path, &db) == SQLITE_OK)
    let schema = """
    PRAGMA journal_mode = WAL;
    \(keepOpenInWAL ? "PRAGMA wal_autocheckpoint = 0;" : "")
    CREATE TABLE calendar_events (
      event_id TEXT PRIMARY KEY, calendar_id TEXT NOT NULL, calendar_title TEXT, source TEXT, title TEXT, notes TEXT,
      location TEXT, starts_at TEXT NOT NULL, ends_at TEXT NOT NULL, all_day INTEGER NOT NULL DEFAULT 0, organizer TEXT,
      attendees_json TEXT, status TEXT, url TEXT, meeting_url TEXT, last_modified TEXT, synced_at TEXT NOT NULL,
      session_id TEXT, session_dir TEXT, prep_fired_at TEXT, calendar_color TEXT);
    """
    #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
    for row in rows {
        var statement: OpaquePointer?
        let sql = """
        INSERT INTO calendar_events (event_id, calendar_id, starts_at, ends_at, synced_at, session_id, session_dir, prep_fired_at)
        VALUES (?, 'cal', '2026-11-20T01:15:00.000Z', '2026-11-20T02:00:00.000Z', '2026-11-20T00:00:00.000Z', ?, ?, ?)
        """
        #expect(sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in [row.eventId, row.sessionId, row.sessionDir, row.prepFiredAt].enumerated() {
            if let value { sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) } else { sqlite3_bind_null(statement, Int32(index + 1)) }
        }
        #expect(sqlite3_step(statement) == SQLITE_DONE)
        sqlite3_finalize(statement)
    }
    if keepOpenInWAL { return db }
    sqlite3_close(db)
    return nil
}

private func write(_ text: String, to name: String, in folder: URL) {
    try? Data(text.utf8).write(to: folder.appendingPathComponent(name))
}

private let sampleModes = """
{
  "calendarTypes": { "cal-1": "onboarding" },
  "calendars": { "cal-1": "assisted", "cal-2": "view_only" },
  "eventTypes": { "ev-1": "onboarding" },
  "events": { "ev-1": "assisted", "ev-2": "ai_scheduled" }
}
"""

private func snapshot(_ folder: URL) -> [String: Data] {
    var out: [String: Data] = [:]
    for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path, isDirectory: &isDirectory)
        if !isDirectory.boolValue { out[name] = try? Data(contentsOf: folder.appendingPathComponent(name)) }
    }
    return out
}

// MARK: - Import

@Suite("plugin store: legacy import")
struct LegacyImportTests {

    @Test("a fresh import brings in the session links and the modes, and leaves the old files exactly as they were")
    func freshImport() throws {
        let folder = tempFolder()
        makeDatabase(at: folder, rows: [
            Row(eventId: "ev-a:2026-11-20T01:15:00.000Z", sessionId: "S-A", sessionDir: "/work/a"),
            Row(eventId: "ev-b:2026-11-21T01:15:00.000Z", sessionId: "S-B"),
            Row(eventId: "ev-c:2026-11-22T01:15:00.000Z", prepFiredAt: "2026-11-22T01:00:00.000Z"),
            Row(eventId: "ev-d:2026-11-23T01:15:00.000Z"),
            Row(eventId: "ev-e:2026-11-24T01:15:00.000Z"),
        ])
        write(sampleModes, to: "modes.json", in: folder)
        let before = snapshot(folder)

        let store = PluginStore(folder: folder)
        let report = store.importLegacyIfNeeded()
        #expect(report.links == .imported(added: 3, merged: 0, skipped: 0))
        #expect(report.modes == .imported(added: 6, merged: 0, skipped: 0))

        let links = store.allLinks()
        #expect(links.count == 3)   // the two rows with nothing to keep are not copied
        #expect(links["ev-a:2026-11-20T01:15:00.000Z"] == SessionLink(sessionId: "S-A", sessionDir: "/work/a", prepFiredAt: nil))
        #expect(links["ev-b:2026-11-21T01:15:00.000Z"]?.sessionDir == nil)
        #expect(links["ev-c:2026-11-22T01:15:00.000Z"]?.prepFiredAt == "2026-11-22T01:00:00.000Z")
        let modes = store.modes()
        #expect(modes.calendars == ["cal-1": .assisted, "cal-2": .viewOnly])
        #expect(modes.events == ["ev-1": .assisted, "ev-2": .aiScheduled])
        #expect(modes.calendarTypes == ["cal-1": "onboarding"] && modes.eventTypes == ["ev-1": "onboarding"])

        // The old files were only read: same bytes, and nothing (a -shm, a -wal, a temp file) left beside them.
        let after = snapshot(folder)
        #expect(after["calendar.db"] == before["calendar.db"])
        #expect(after["modes.json"] == before["modes.json"])
        #expect(Set(after.keys).subtracting(before.keys).isEmpty)
    }

    @Test("running it again, even from a new process, imports nothing and keeps changes made since")
    func idempotent() throws {
        let folder = tempFolder()
        makeDatabase(at: folder, rows: [Row(eventId: "ev-a", sessionId: "S-A", sessionDir: "/work/a")])
        write(sampleModes, to: "modes.json", in: folder)
        let first = PluginStore(folder: folder)
        first.importLegacyIfNeeded()
        try first.linkSession(eventId: "ev-a", sessionId: "S-NEW")
        try first.setEventMode(.viewOnly, for: "ev-1")
        try first.setCalendarMode(nil, for: "cal-1")

        // The old file changes after the import (a new session in it): it is not picked up.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("calendar.db"))
        makeDatabase(at: folder, rows: [Row(eventId: "ev-a", sessionId: "S-OLD2"), Row(eventId: "ev-z", sessionId: "S-Z")])
        let second = PluginStore(folder: folder)
        let report = second.importLegacyIfNeeded()
        #expect(report == LegacyImportReport(links: .alreadyImported, modes: .alreadyImported))
        #expect(second.link(for: "ev-a")?.sessionId == "S-NEW")
        #expect(second.modes().events["ev-1"] == .viewOnly)
        #expect(second.modes().calendars["cal-1"] == nil)   // cleared on purpose, not brought back
        #expect(second.allLinks().count == 1)
    }

    @Test("every read of a store imports first, once, without being asked")
    func importsOnFirstUse() {
        let folder = tempFolder()
        makeDatabase(at: folder, rows: [Row(eventId: "ev-a", sessionId: "S-A")])
        let store = PluginStore(folder: folder)
        #expect(store.link(for: "ev-a")?.sessionId == "S-A")
    }

    @Test("with only one old file the other source is reported missing and is imported when it appears")
    func partial() {
        let folder = tempFolder()
        write(sampleModes, to: "modes.json", in: folder)
        let first = PluginStore(folder: folder).importLegacyIfNeeded()
        #expect(first.links == .missing)
        #expect(first.modes == .imported(added: 6, merged: 0, skipped: 0))

        makeDatabase(at: folder, rows: [Row(eventId: "ev-a", sessionId: "S-A")])
        let second = PluginStore(folder: folder).importLegacyIfNeeded()
        #expect(second.links == .imported(added: 1, merged: 0, skipped: 0))
        #expect(second.modes == .alreadyImported)
    }

    @Test("with no old files there is nothing to import, and nothing is created until something is written")
    func bothMissing() throws {
        let folder = tempFolder()
        let store = PluginStore(folder: folder)
        #expect(store.importLegacyIfNeeded() == LegacyImportReport(links: .missing, modes: .missing))
        #expect(store.allLinks().isEmpty)
        #expect(store.modes() == AssistModes())
        #expect(!FileManager.default.fileExists(atPath: store.root.path))
        try store.linkSession(eventId: "ev", sessionId: "S")
        #expect(store.link(for: "ev")?.sessionId == "S")
    }

    @Test("rows with no event id and values that are not modes are skipped and counted, the rest imported")
    func corruptRows() throws {
        let folder = tempFolder()
        makeDatabase(at: folder, rows: [
            Row(eventId: nil, sessionId: "S-orphan"),
            Row(eventId: "  ", sessionId: "S-blank-id"),
            Row(eventId: "ev-ok", sessionId: "S-OK", sessionDir: "/work/ok"),
            Row(eventId: "ev-blank-session", sessionId: "   ", sessionDir: ""),
        ])
        write("""
        { "calendars": { "c1": "assisted", "c2": "bogus", "c3": 7 }, "events": { "": "assisted", "e1": "view_only" },
          "calendarTypes": { "c1": "" }, "eventTypes": { "e1": "ok", "e2": ["no"] } }
        """, to: "modes.json", in: folder)
        let store = PluginStore(folder: folder)
        let report = store.importLegacyIfNeeded()
        #expect(report.links == .imported(added: 1, merged: 0, skipped: 2))
        #expect(store.allLinks().keys.sorted() == ["ev-ok"])
        #expect(report.modes == .imported(added: 3, merged: 0, skipped: 5))
        let modes = store.modes()
        #expect(modes.calendars == ["c1": .assisted])
        #expect(modes.events == ["e1": .viewOnly])
        #expect(modes.eventTypes == ["e1": "ok"])
        #expect(modes.calendarTypes.isEmpty)
    }

    @Test("an unreadable database or modes file imports nothing, is not marked done, and is retried")
    func unreadableFiles() {
        let folder = tempFolder()
        write("this is not a database, not even close, but it is long enough to look like a file", to: "calendar.db", in: folder)
        write("{ not json", to: "modes.json", in: folder)
        let first = PluginStore(folder: folder).importLegacyIfNeeded()
        if case .failed = first.links {} else { Issue.record("a damaged calendar.db must fail: \(first.links)") }
        if case .failed = first.modes {} else { Issue.record("a damaged modes.json must fail: \(first.modes)") }

        try? FileManager.default.removeItem(at: folder.appendingPathComponent("calendar.db"))
        makeDatabase(at: folder, rows: [Row(eventId: "ev-a", sessionId: "S-A")])
        write(sampleModes, to: "modes.json", in: folder)
        let second = PluginStore(folder: folder).importLegacyIfNeeded()
        #expect(second.links == .imported(added: 1, merged: 0, skipped: 0))
        #expect(second.modes == .imported(added: 6, merged: 0, skipped: 0))
    }

    @Test("a database without a calendar_events table fails by name; an empty modes file is an empty import")
    func wrongShape() {
        let folder = tempFolder()
        var db: OpaquePointer?
        sqlite3_open(folder.appendingPathComponent("calendar.db").path, &db)
        sqlite3_exec(db, "CREATE TABLE other (x TEXT)", nil, nil, nil)
        sqlite3_close(db)
        write("  \n", to: "modes.json", in: folder)
        let report = PluginStore(folder: folder).importLegacyIfNeeded()
        if case .failed(let reason) = report.links { #expect(reason.contains("calendar_events")) } else { Issue.record("expected a failure") }
        #expect(report.modes == .imported(added: 0, merged: 0, skipped: 0))
    }

    @Test("what the store already has wins; the old file only fills what is empty")
    func existingWins() throws {
        let folder = tempFolder()
        makeDatabase(at: folder, rows: [
            Row(eventId: "ev-a", sessionId: "S-OLD", sessionDir: "/work/old", prepFiredAt: "2026-11-01T00:00:00.000Z"),
            Row(eventId: "ev-b", sessionId: "S-B"),
        ])
        write(sampleModes, to: "modes.json", in: folder)
        // The plugin store already has data (written before the import ran, as a new install's first hook would).
        let root = folder.appendingPathComponent("plugin-store", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        write(#"{"version":1,"links":{"ev-a":{"sessionId":"S-NEW"}}}"#, to: "links.json", in: root)
        write(#"{"version":1,"events":{"ev-1":"view_only"}}"#, to: "assist.json", in: root)

        let store = PluginStore(folder: folder)
        let report = store.importLegacyIfNeeded()
        #expect(report.links == .imported(added: 1, merged: 1, skipped: 0))
        #expect(store.link(for: "ev-a") == SessionLink(sessionId: "S-NEW", sessionDir: "/work/old", prepFiredAt: "2026-11-01T00:00:00.000Z"))
        #expect(store.link(for: "ev-b")?.sessionId == "S-B")
        #expect(store.modes().events == ["ev-1": .viewOnly, "ev-2": .aiScheduled])
        if case .imported(let added, let merged, _) = report.modes { #expect(added == 5 && merged == 1) } else { Issue.record("modes not imported") }
    }

    @Test("rows still in the write-ahead log (not yet checkpointed) are imported")
    func writeAheadLog() throws {
        let folder = tempFolder()
        let open = makeDatabase(at: folder, rows: [Row(eventId: "ev-wal", sessionId: "S-WAL")], keepOpenInWAL: true)
        defer { sqlite3_close(open) }
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("calendar.db-wal").path))
        let store = PluginStore(folder: folder)
        #expect(store.link(for: "ev-wal")?.sessionId == "S-WAL")
    }
}

// MARK: - Links and modes

@Suite("plugin store: links and modes")
struct LinkAndModeStoreTests {

    @Test("a link is stored, found by its composite id, and survives a new process")
    func linkRoundTrip() throws {
        let folder = tempFolder()
        let store = PluginStore(folder: folder)
        try store.linkSession(eventId: "ev:2026-11-20T01:15:00.000Z", sessionId: "S1", sessionDir: "/work/s1")
        #expect(PluginStore(folder: folder).link(for: "ev:2026-11-20T01:15:00.000Z") == SessionLink(sessionId: "S1", sessionDir: "/work/s1"))
        #expect(store.link(for: "ev:2026-11-21T01:15:00.000Z") == nil)   // another occurrence of the series
    }

    @Test("linking again with the same values changes nothing; without a directory the known one is kept; a new session replaces")
    func linkIsIdempotent() throws {
        let store = PluginStore(folder: tempFolder())
        try store.linkSession(eventId: "ev", sessionId: "S1", sessionDir: "/work/s1")
        let once = store.allLinks()
        try store.linkSession(eventId: "ev", sessionId: "S1", sessionDir: "/work/s1")
        #expect(store.allLinks() == once)
        try store.linkSession(eventId: "ev", sessionId: "S1")
        #expect(store.link(for: "ev")?.sessionDir == "/work/s1")
        try store.linkSession(eventId: "ev", sessionId: "S2", sessionDir: "/work/s2")
        #expect(store.link(for: "ev") == SessionLink(sessionId: "S2", sessionDir: "/work/s2"))
    }

    @Test("prep is marked on the event's link and an empty id is refused")
    func prepAndValidation() throws {
        let store = PluginStore(folder: tempFolder())
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        try store.markPrepFired(eventId: "ev", at: at)
        #expect(store.link(for: "ev")?.prepFiredAt == MeetEventKey.iso(at))
        try store.linkSession(eventId: "ev", sessionId: "S1")
        #expect(store.link(for: "ev")?.prepFiredAt == MeetEventKey.iso(at))   // linking keeps it
        #expect(throws: PluginStoreError.emptyID) { try store.linkSession(eventId: "", sessionId: "S") }
        #expect(throws: PluginStoreError.emptyID) { try store.linkSession(eventId: "ev", sessionId: "") }
        #expect(throws: PluginStoreError.emptyID) { try store.markPrepFired(eventId: "") }
    }

    @Test("modes: set, override, clear, and the precedence event > calendar > view only")
    func modes() throws {
        let folder = tempFolder()
        let store = PluginStore(folder: folder)
        #expect(store.modes().effectiveMode(eventId: "e", calendarId: "c") == .viewOnly)
        try store.setCalendarMode(.assisted, for: "c")
        #expect(store.modes().effectiveMode(eventId: "e", calendarId: "c") == .assisted)
        try store.setEventMode(.viewOnly, for: "e")
        #expect(store.modes().effectiveMode(eventId: "e", calendarId: "c") == .viewOnly)
        try store.setEventMode(nil, for: "e")
        #expect(store.modes().effectiveMode(eventId: "e", calendarId: "c") == .assisted)
        try store.setCalendarType("onboarding", for: "c")
        #expect(store.modes().effectiveType(eventId: "e", calendarId: "c") == "onboarding")
        try store.setEventType("review", for: "e")
        #expect(store.modes().effectiveType(eventId: "e", calendarId: "c") == "review")
        try store.setEventType(nil, for: "e")
        try store.setCalendarType(nil, for: "c")
        #expect(store.modes().effectiveType(eventId: "e", calendarId: "c") == "event")
        #expect(PluginStore(folder: folder).modes().calendars == ["c": .assisted])
    }

    @Test("a damaged file of the store is set aside, not overwritten, and the store carries on empty")
    func damagedOwnFile() throws {
        let folder = tempFolder()
        let store = PluginStore(folder: folder)
        try store.linkSession(eventId: "ev", sessionId: "S1")
        let links = store.root.appendingPathComponent("links.json")
        try Data("{ truncated".utf8).write(to: links)
        #expect(store.allLinks().isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
        #expect(names.contains { $0.hasPrefix("links.json.corrupt-") })
        try store.linkSession(eventId: "ev2", sessionId: "S2")
        #expect(store.allLinks().keys.sorted() == ["ev2"])
    }

    @Test("the hook records the new session under its event id and runs no command")
    func hookLinks() async throws {
        let store = PluginStore(folder: tempFolder())
        let shell = ForbiddenShell()
        let context = SessionCreateContext(sessionId: "S9", name: "Standup", worktreePath: "/work/s9",
                                           params: ["event_id": .string("ev:2026-11-20T01:15:00.000Z")],
                                           storage: EmptyStorage(), shell: shell)
        try await Meet42Hooks(store: store).onCreate(context)
        #expect(store.link(for: "ev:2026-11-20T01:15:00.000Z") == SessionLink(sessionId: "S9", sessionDir: "/work/s9"))
        #expect(shell.ran == 0)

        let adHoc = SessionCreateContext(sessionId: "S10", name: "Ad hoc", worktreePath: "/work/s10", params: [:],
                                         storage: EmptyStorage(), shell: shell)
        try await Meet42Hooks(store: store).onCreate(adHoc)
        #expect(store.allLinks().count == 1)
    }
}

private nonisolated final class ForbiddenShell: WidgetShellService, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var ran: Int { lock.withLock { count } }
    nonisolated func run(command: String) async throws -> WidgetShellResult {
        lock.withLock { count += 1 }
        return WidgetShellResult(stdout: "", stderr: "", exitCode: 1)
    }
}

private nonisolated final class EmptyStorage: WidgetStorageService, @unchecked Sendable {
    nonisolated func get(namespace: String, key: String) async throws -> WidgetJSONValue? { nil }
    nonisolated func list(namespace: String) async throws -> [String: WidgetJSONValue] { [:] }
    nonisolated func set(key: String, value: WidgetJSONValue) async throws {}
    nonisolated func delete(key: String) async throws {}
}

// MARK: - Ids, reconciler, call -> event

private nonisolated final class StubCalendar: WidgetCalendarService, @unchecked Sendable {
    private let lock = NSLock()
    private let all: [CalendarEvent]
    private var asked: [(Date, Date)] = []
    var failure: (any Error)?
    init(_ events: [CalendarEvent]) { all = events }
    var windows: [(Date, Date)] { lock.withLock { asked } }
    nonisolated func events(from: Date, to: Date) async throws -> [CalendarEvent] {
        lock.withLock { asked.append((from, to)) }
        if let failure { throw failure }
        return all.filter { $0.end > from && $0.start < to }.sorted { $0.start < $1.start }
    }
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func calendarEvent(_ id: String, in minutes: Double, lasting: Double = 30, calendarId: String = "cal-1",
                           status: String? = nil, title: String = "Sync") -> CalendarEvent {
    let start = t0.addingTimeInterval(minutes * 60)
    return CalendarEvent(id: id, title: title, start: start, end: start.addingTimeInterval(lasting * 60), calendar: "Work",
                         calendarId: calendarId, status: status)
}

@Suite("event ids and calendar events")
struct EventIdTests {

    @Test("the composite id is the host id, a colon and the start with fractional seconds; the loader's parser takes it apart again")
    func compositeRoundTrip() throws {
        let hostID = "4FD6E401-12D0-4A82-910A-D39DAD927325:43bq5m8mmut4cq6kd60ooh81j4@google.com"
        let start = try #require(MeetEventLoader.OccurrenceID.parseDate("2026-11-20T01:15:00.000Z"))
        let event = CalendarEvent(id: hostID, title: "x", start: start, end: start.addingTimeInterval(1800))
        let composite = MeetEventKey.composite(for: event)
        // The id calendar.db and modes.json hold for this event today.
        #expect(composite == hostID + ":2026-11-20T01:15:00.000Z")
        let parsed = try #require(MeetEventLoader.OccurrenceID(composite))
        #expect(parsed.hostID == hostID && parsed.start == start)
        #expect(MeetEventLoader.OccurrenceID(hostID) == nil)
    }

    @Test("a calendar event is drawn under its composite id with the linked session, and without one when it has none")
    func calEventMapping() throws {
        var event = calendarEvent("host-1", in: 60)
        event.location = "https://meet.google.com/abc-defg-hij"
        let composite = MeetEventKey.composite(for: event)
        let plain = CalEvent(calendar: event, link: nil)
        #expect(plain.id == composite && plain.sessionId == nil)
        #expect(plain.calendarId == "cal-1" && plain.meetingURL == "https://meet.google.com/abc-defg-hij")
        let linked = CalEvent(calendar: event, link: SessionLink(sessionId: "S1", sessionDir: "/w", prepFiredAt: nil))
        #expect(linked.sessionId == "S1")
        #expect(CalEvent(calendar: event, link: SessionLink(sessionId: "", sessionDir: "/w", prepFiredAt: nil)).sessionId == nil)
        #expect(CalEvent(calendar: calendarEvent("x", in: 1, title: ""), link: nil).title == "(Untitled)")
    }

    @Test("a session linked under an id imported from calendar.db is found for the same occurrence reported by the service")
    func importedLinkMeetsServiceEvent() throws {
        let folder = tempFolder()
        let start = try #require(MeetEventLoader.OccurrenceID.parseDate("2026-11-20T01:15:00.000Z"))
        let hostID = "4FD6E401-12D0-4A82-910A-D39DAD927325:43bq5m8mmut4cq6kd60ooh81j4@google.com"
        makeDatabase(at: folder, rows: [Row(eventId: hostID + ":2026-11-20T01:15:00.000Z", sessionId: "S-OLD", sessionDir: "/w/old")])
        let store = PluginStore(folder: folder)
        let event = CalendarEvent(id: hostID, title: "x", start: start, end: start.addingTimeInterval(1800))
        let drawn = CalEvent(calendar: event, link: store.link(for: MeetEventKey.composite(for: event)))
        #expect(drawn.sessionId == "S-OLD")
    }
}

@Suite("prep reconciler")
struct PrepReconcilerTests {

    @Test("assisted events with no session are planned 15 minutes ahead under a stable key; others are not")
    func plan() {
        let events = [
            CalEvent(calendar: calendarEvent("a", in: 120), link: nil),
            CalEvent(calendar: calendarEvent("b", in: 180, calendarId: "cal-2"), link: nil),
            CalEvent(calendar: calendarEvent("c", in: 240), link: SessionLink(sessionId: "S-C")),
            CalEvent(calendar: calendarEvent("d", in: 300, calendarId: "cal-2"), link: nil),
        ]
        let a = events[0], d = events[3]
        let modes = AssistModes(calendars: ["cal-1": .assisted, "cal-2": .viewOnly], events: [d.id: .assisted],
                                calendarTypes: ["cal-1": "onboarding"], eventTypes: [d.id: "review"])
        let planned = PrepReconciler.plan(events: events, modes: modes)
        // a: its calendar is assisted. b: view only. c: assisted but already has a session. d: its own override.
        #expect(planned.map(\.eventId) == [a.id, d.id])
        #expect(planned[0] == PrepEntry(eventId: a.id, key: "mtg:" + a.id,
                                        title: MeetEventKey.sessionTitle("Sync", start: a.startsAt), typeId: "onboarding",
                                        at: a.startsAt.addingTimeInterval(-15 * 60)))
        #expect(planned[1].typeId == "review")
    }

    @Test("an event override beats its calendar: view only on an assisted calendar is not planned")
    func overrideBeatsCalendar() {
        let event = CalEvent(calendar: calendarEvent("a", in: 120), link: nil)
        let modes = AssistModes(calendars: ["cal-1": .assisted], events: [event.id: .viewOnly])
        #expect(PrepReconciler.plan(events: [event], modes: modes).isEmpty)
        #expect(PrepReconciler.plan(events: [event], modes: AssistModes()).isEmpty)
    }

    @Test("it works off the store: modes and links imported from the old files decide what is scheduled")
    func worksOffTheStore() async throws {
        let folder = tempFolder()
        let linked = calendarEvent("host-linked", in: 120)
        let open = calendarEvent("host-open", in: 180)
        makeDatabase(at: folder, rows: [Row(eventId: MeetEventKey.composite(for: linked), sessionId: "S-LINKED", sessionDir: "/w")])
        write(#"{"calendars":{"cal-1":"assisted"},"calendarTypes":{},"events":{},"eventTypes":{}}"#, to: "modes.json", in: folder)
        let store = PluginStore(folder: folder)
        let calendar = StubCalendar([linked, open])

        let entries = try await PrepReconciler.entries(calendar: calendar, store: store, now: t0)
        #expect(entries.map(\.eventId) == [MeetEventKey.composite(for: open)])
        #expect(entries.first?.typeId == "event")
        // 30 days ahead from now, in one read
        #expect(calendar.windows.count == 1)
        #expect(calendar.windows[0].0 == t0 && calendar.windows[0].1 == t0.addingTimeInterval(30 * 86_400))

        // A session minted since (the hook linked it) takes the event out of the plan.
        try store.linkSession(eventId: MeetEventKey.composite(for: open), sessionId: "S-NEW")
        #expect(try await PrepReconciler.entries(calendar: calendar, store: store, now: t0).isEmpty)
        // And switching the calendar to view only empties it too.
        try store.setCalendarMode(.viewOnly, for: "cal-1")
        try store.setEventMode(.viewOnly, for: MeetEventKey.composite(for: linked))
        #expect(try await PrepReconciler.entries(calendar: calendar, store: store, now: t0).isEmpty)
    }

    @Test("a calendar that cannot be read throws its own named error, never a crash")
    func calendarError() async {
        let calendar = StubCalendar([])
        calendar.failure = WidgetServiceError.hostLacks("calendar.events(from:to:)")
        await #expect(throws: WidgetServiceError.self) {
            try await PrepReconciler.entries(calendar: calendar, store: PluginStore(folder: tempFolder()), now: t0)
        }
        // The default service of a host without one throws the same named error.
        await #expect(throws: WidgetServiceError.self) {
            try await UnsupportedWidgetCapability().events(from: t0, to: t0.addingTimeInterval(60))
        }
    }
}

@Suite("call -> meeting")
struct NowEventTests {

    private func resolve(_ events: [CalendarEvent], links: [String: SessionLink] = [:]) -> NowEvent? {
        NowEvent.resolve(events: events.map { CalEvent(calendar: $0, link: links[MeetEventKey.composite(for: $0)]) }, links: links, now: t0)
    }

    @Test("a meeting that is on, or starts within five minutes, is the one; a later one is not")
    func currentAndImminent() {
        #expect(resolve([calendarEvent("on", in: -10, lasting: 30)])?.title == "Sync")
        #expect(resolve([calendarEvent("starting", in: 4)]) != nil)
        #expect(resolve([calendarEvent("later", in: 6)]) == nil)
        #expect(resolve([calendarEvent("over", in: -40, lasting: 30)]) == nil)
        // A meeting's window opens five minutes before its start, and the start nearest to now wins (WOR-1082).
        let both = resolve([calendarEvent("next", in: 3), calendarEvent("on", in: -5, lasting: 20), calendarEvent("longer", in: -30, lasting: 60)])
        #expect(both?.id == MeetEventKey.composite(for: calendarEvent("next", in: 3)))
    }

    @Test("a canceled meeting is never picked")
    func canceledSkipped() {
        #expect(resolve([calendarEvent("on", in: -5, status: "canceled")]) == nil)
        #expect(resolve([calendarEvent("on", in: -5, status: "canceled"), calendarEvent("ok", in: 2)])?.id
                == MeetEventKey.composite(for: calendarEvent("ok", in: 2)))
    }

    @Test("its recorded session and directory come back with it")
    func carriesLink() {
        let event = calendarEvent("on", in: -5)
        let id = MeetEventKey.composite(for: event)
        let resolved = resolve([event], links: [id: SessionLink(sessionId: "S1", sessionDir: "/w/s1")])
        #expect(resolved?.sessionId == "S1" && resolved?.sessionDir == "/w/s1" && resolved?.calendarId == "cal-1")
        #expect(resolve([event])?.sessionId == nil)
    }

    @Test("it reads a window around now from the service, and an unreadable calendar means no meeting")
    func readsTheService() async {
        let calendar = StubCalendar([calendarEvent("on", in: -5)])
        let store = PluginStore(folder: tempFolder())
        #expect(await NowEvent.resolve(calendar: calendar, store: store, now: t0) != nil)
        #expect(calendar.windows[0].0 == t0.addingTimeInterval(-12 * 3600) && calendar.windows[0].1 == t0.addingTimeInterval(3600))
        calendar.failure = WidgetServiceError.hostLacks("calendar.events(from:to:)")
        #expect(await NowEvent.resolve(calendar: calendar, store: store, now: t0) == nil)
    }
}
