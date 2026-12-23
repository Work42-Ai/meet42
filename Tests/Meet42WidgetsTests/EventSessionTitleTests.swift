// EventSessionTitleTests.swift — WOR-1082: an event session's title carries the occurrence start, so the app's
// title-derived session id differs for each occurrence of a repeated event.

import Foundation
import Testing
@testable import Meet42PluginWidgets

@Suite("Event session title")
struct EventSessionTitleTests {
    private let utc = TimeZone(identifier: "UTC")!

    @Test("the title gets the occurrence start as yyyy-MM-dd HH:mm in the given time zone")
    func appendsStart() {
        let start = Date(timeIntervalSince1970: 1_798_036_200)   // 2026-12-23 14:30 UTC
        #expect(MeetEventKey.sessionTitle("Standup", start: start, timeZone: utc) == "Standup · 2026-12-23 14:30")
        let madrid = TimeZone(identifier: "Europe/Madrid")!
        #expect(MeetEventKey.sessionTitle("Standup", start: start, timeZone: madrid) == "Standup · 2026-12-23 15:30")
    }

    @Test("two occurrences of the same event get different titles")
    func occurrencesDiffer() {
        let first = Date(timeIntervalSince1970: 1_798_036_200)
        let next = first.addingTimeInterval(7 * 86_400)
        #expect(MeetEventKey.sessionTitle("Standup", start: first, timeZone: utc)
            != MeetEventKey.sessionTitle("Standup", start: next, timeZone: utc))
    }

    @Test("a title that already ends with the stamp is not stamped twice")
    func notStackedTwice() {
        let start = Date(timeIntervalSince1970: 1_798_036_200)
        let once = MeetEventKey.sessionTitle("Standup", start: start, timeZone: utc)
        #expect(MeetEventKey.sessionTitle(once, start: start, timeZone: utc) == once)
    }

    @Test("the start is read back from a composite id, including a host id that contains colons")
    func startFromComposite() throws {
        let start = Date(timeIntervalSince1970: 1_798_036_200.5)
        for host in ["ABC-123", "uid:with:colons"] {
            let composite = MeetEventKey.composite(hostID: host, start: start)
            let parsed = try #require(MeetEventKey.start(fromComposite: composite))
            #expect(abs(parsed.timeIntervalSince(start)) < 0.001)
        }
        #expect(MeetEventKey.start(fromComposite: "no-start-here") == nil)
    }
}
