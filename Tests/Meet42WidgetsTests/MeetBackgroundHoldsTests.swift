// MeetBackgroundHoldsTests.swift — a meeting's session is kept running in the background while the meeting is near (WOR-1082).

import Foundation
import Testing
import Work42PluginKit
@testable import Meet42PluginWidgets

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

private func event(_ id: String, session: String?, start: Double, end: Double, allDay: Bool = false,
                   status: CalEvent.Status = .confirmed) -> CalEvent {
    CalEvent(id: id, calendarId: "c", calendarTitle: nil, source: .google, title: id, notes: nil, location: nil,
             startsAt: at(start), endsAt: at(end), allDay: allDay, organizer: nil, attendees: [], status: status,
             url: nil, meetingURL: nil, sessionId: session)
}

@Suite("meeting background holds")
@MainActor
struct MeetBackgroundHoldsTests {

    @Test("an event's session is held from an hour before the start until five minutes after the end")
    func window() {
        let e = [event("a", session: "s1", start: 90, end: 120)]
        #expect(MeetBackgroundHolds.plan(events: e, now: at(29)).isEmpty)                  // 61 min before the start
        #expect(MeetBackgroundHolds.plan(events: e, now: at(30)) == ["s1": at(125)])       // the hour opens
        #expect(MeetBackgroundHolds.plan(events: e, now: at(100)) == ["s1": at(125)])      // running
        #expect(MeetBackgroundHolds.plan(events: e, now: at(124.9)) == ["s1": at(125)])    // just ended
        #expect(MeetBackgroundHolds.plan(events: e, now: at(125)).isEmpty)                 // let go
    }

    @Test("only events that have a session, are timed and are not cancelled are held")
    func filters() {
        let events = [
            event("none", session: nil, start: 10, end: 40),
            event("empty", session: "", start: 10, end: 40),
            event("allDay", session: "s2", start: 10, end: 40, allDay: true),
            event("cancelled", session: "s3", start: 10, end: 40, status: .canceled),
            event("ok", session: "s4", start: 10, end: 40),
        ]
        #expect(MeetBackgroundHolds.plan(events: events, now: at(0)) == ["s4": at(45)])
    }

    @Test("an event that moved or was extended is just a new plan, and a session on a series keeps the latest end")
    func movedAndSeries() {
        #expect(MeetBackgroundHolds.plan(events: [event("a", session: "s1", start: 10, end: 40)], now: at(20)) == ["s1": at(45)])
        #expect(MeetBackgroundHolds.plan(events: [event("a", session: "s1", start: 10, end: 70)], now: at(20)) == ["s1": at(75)])
        #expect(MeetBackgroundHolds.plan(events: [event("a", session: "s1", start: 500, end: 560)], now: at(20)).isEmpty)
        let series = [event("x", session: "s1", start: 10, end: 40), event("y", session: "s1", start: 15, end: 80)]
        #expect(MeetBackgroundHolds.plan(events: series, now: at(20)) == ["s1": at(85)])
    }

    private final class Recorder {
        var calls: [String] = []
        var fail = false
    }

    private func holder(_ recorder: Recorder) -> MeetBackgroundHolder {
        MeetBackgroundHolder { tool, arguments in
            if case .string(let session)? = arguments["session_id"] { recorder.calls.append("\(tool) \(session)") }
            return !recorder.fail
        }
    }

    @Test("the holder asks Work42 only for what changed, and lets go of what is no longer wanted")
    func diff() async {
        let recorder = Recorder()
        let holder = holder(recorder)
        await holder.sync(plan: ["s1": at(60)])
        await holder.sync(plan: ["s1": at(60)])                               // unchanged: no call
        #expect(recorder.calls == ["session_open_background s1"])
        await holder.sync(plan: ["s1": at(90), "s2": at(70)])                 // s1 moved, s2 new
        #expect(recorder.calls == ["session_open_background s1", "session_open_background s1", "session_open_background s2"])
        await holder.sync(plan: ["s2": at(70)])                               // s1's event is gone
        #expect(recorder.calls.last == "session_close_background s1")
        #expect(Set(holder.held.keys) == ["s2"])
        await holder.releaseAll()
        #expect(recorder.calls.last == "session_close_background s2" && holder.held.isEmpty)
    }

    @Test("a refused hold is not remembered, so the next cycle asks again only while it is still wanted")
    func refused() async {
        let recorder = Recorder()
        recorder.fail = true
        let holder = holder(recorder)
        await holder.sync(plan: ["s1": at(60)])
        #expect(holder.held.isEmpty)
        recorder.fail = false
        await holder.sync(plan: ["s1": at(60)])
        #expect(Set(holder.held.keys) == ["s1"])
        #expect(recorder.calls == ["session_open_background s1", "session_open_background s1"])
    }
}
