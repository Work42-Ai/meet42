// MeetAccessoryClockTests.swift — the accessory's time text follows the event's own times, with no session opened (WOR-1082).

import Foundation
import Testing
import Work42PluginKit
@testable import Meet42PluginWidgets

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
private let min1: TimeInterval = 60

/// An event from t0+10min to t0+40min unless told otherwise.
private func meetEvent(start: TimeInterval = 600, end: TimeInterval = 2400, allDay: Bool = false) -> MeetEvent {
    let ev = CalendarEvent(id: "e", title: "Standup", start: at(start), end: at(end), calendar: "Work")
    var calendarEvent = ev
    calendarEvent.isAllDay = allDay
    return MeetEvent(calendar: calendarEvent)
}

@Suite("accessory clock")
struct MeetAccessoryClockTests {

    private func phase(_ now: TimeInterval, start: TimeInterval = 600, end: TimeInterval = 2400, allDay: Bool = false) -> MeetAccessoryPhase {
        MeetAccessoryClock.phase(now: at(now), start: at(start), end: at(end), allDay: allDay)
    }

    @Test("before the window nothing shows; inside it the minutes to the start count down")
    func beforeStart() {
        #expect(phase(-3600) == .hidden)   // 70 min before
        #expect(MeetAccessoryClock.phase(now: at(0), start: at(3600), end: at(5400), allDay: false) == .upcoming(minutes: 60))
        #expect(phase(0) == .upcoming(minutes: 10))
        #expect(phase(1) == .upcoming(minutes: 10))
        #expect(phase(540) == .upcoming(minutes: 1))
        #expect(phase(599) == .upcoming(minutes: 1))
    }

    @Test("from the start it is in progress with the minutes left, then ended")
    func inProgressAndEnded() {
        #expect(phase(600) == .inProgress(minutesLeft: 30))
        #expect(phase(601) == .inProgress(minutesLeft: 30))
        #expect(phase(660) == .inProgress(minutesLeft: 29))
        #expect(phase(2399) == .inProgress(minutesLeft: 1))
        #expect(phase(2400) == .ended(at: at(2400)))
        #expect(phase(99_999) == .ended(at: at(2400)))
    }

    @Test("an all-day event shows nothing and never changes")
    func allDay() {
        #expect(phase(0, allDay: true) == .hidden)
        #expect(phase(700, allDay: true) == .hidden)
        #expect(MeetAccessoryClock.nextChange(now: at(0), start: at(600), end: at(2400), allDay: true) == nil)
    }

    @Test("a zero-length event goes from upcoming straight to ended")
    func zeroLength() {
        #expect(phase(599, start: 600, end: 600) == .upcoming(minutes: 1))
        #expect(phase(600, start: 600, end: 600) == .ended(at: at(600)))
    }

    @Test("a moved or extended event is just a new (start, end)")
    func movedOrExtended() {
        // Running at +1200 with the end at +2400: 20 min left. Extended by 10 min: 30. Cut short to +1260: 1. Moved to later: upcoming.
        #expect(phase(1200) == .inProgress(minutesLeft: 20))
        #expect(phase(1200, end: 3000) == .inProgress(minutesLeft: 30))
        #expect(phase(1200, end: 1260) == .inProgress(minutesLeft: 1))
        #expect(phase(1200, start: 1500, end: 3000) == .upcoming(minutes: 5))
        // An ended event that is extended is live again.
        #expect(phase(2500) == .ended(at: at(2400)))
        #expect(phase(2500, end: 3000) == .inProgress(minutesLeft: 9))
    }

    @Test("the next change is where the shown text changes: window, each minute, the start, each minute, the end")
    func nextChange() {
        func next(_ now: TimeInterval) -> Date? { MeetAccessoryClock.nextChange(now: at(now), start: at(600), end: at(2400), allDay: false) }
        // 70 min out: the window opens at start-60min.
        #expect(MeetAccessoryClock.nextChange(now: at(-3600), start: at(600), end: at(2400), allDay: false) == at(600 - 3600))
        // 10 min to the start -> "9 min" once 9 minutes are left.
        #expect(next(0) == at(60))
        #expect(next(30) == at(60))
        // in the last minute before the start, the start itself.
        #expect(next(545) == at(600))
        // in progress: 30 left -> 29 left a minute in; the last minute ends at the end.
        #expect(next(600) == at(660))
        #expect(next(2399) == at(2400))
        #expect(next(2400) == nil)
        // Always strictly in the future and within a minute while a count shows.
        for s in stride(from: 0.0, to: 2400.0, by: 7.0) {
            let n = try! #require(next(s))
            #expect(n > at(s) && n.timeIntervalSince(at(s)) <= 60)
            // and the text really differs from then on, not before.
            let before = MeetAccessoryClock.phase(now: n.addingTimeInterval(-0.5), start: at(600), end: at(2400), allDay: false)
            let after = MeetAccessoryClock.phase(now: n, start: at(600), end: at(2400), allDay: false)
            #expect(before == MeetAccessoryClock.phase(now: at(s), start: at(600), end: at(2400), allDay: false))
            #expect(before != after)
        }
    }

    @Test("past the end a view that stays on ticks each minute of overtime")
    func overtime() {
        #expect(MeetAccessoryClock.nextTick(now: at(2400), start: at(600), end: at(2400)) == at(2460))
        #expect(MeetAccessoryClock.nextTick(now: at(2461), start: at(600), end: at(2400)) == at(2520))
        #expect(MeetAccessoryClock.nextTick(now: at(660), start: at(600), end: at(2400)) == at(720))
    }

    @Test("the schedule timeline has an entry per change, not per second")
    func timelineEntries() {
        let schedule = MeetScheduleTimeline(start: at(600), end: at(780))
        var entries = schedule.entries(from: at(600), mode: .normal)
        var got: [Date] = []
        while got.count < 4, let d = entries.next() { got.append(d) }
        #expect(got == [at(600), at(660), at(720), at(780)])
        var none = MeetScheduleTimeline(start: nil, end: nil).entries(from: at(0), mode: .normal)
        #expect(none.next() == at(0))
        #expect(none.next() == nil)
    }

    @Test("the header label text, from the same phase")
    func labels() {
        let event = meetEvent()
        #expect(MeetTimeLabel.label(for: event, now: at(-3600 - 60)) == nil)
        #expect(MeetTimeLabel.label(for: event, now: at(0))?.text == "Starts in 10 min")
        #expect(MeetTimeLabel.label(for: event, now: at(600))?.text == "Live \u{00B7} 30 min left")
        #expect(MeetTimeLabel.label(for: event, now: at(2400))?.text.hasPrefix("Ended ") == true)
        #expect(MeetTimeLabel.label(for: meetEvent(allDay: true), now: at(0)) == nil)
    }
}

// MARK: - The ticker, on a fake clock

/// Time that moves only when the test says; a sleep returns once the clock has reached its deadline.
private nonisolated final class FakeClock: @unchecked Sendable {
    private struct Waiter {
        let id: Int
        let deadline: Date
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var current: Date
    private var waiters: [Waiter] = []
    private var nextID = 0
    private var asked: [TimeInterval] = []

    init(_ start: Date) { current = start }

    var now: Date { lock.withLock { current } }
    var pendingSleeps: Int { lock.withLock { waiters.count } }
    var requested: [TimeInterval] { lock.withLock { asked } }

    func sleep(_ seconds: TimeInterval) async throws {
        let id = lock.withLock { nextID += 1; return nextID }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let cancelledAlready: Bool = lock.withLock {
                    asked.append(seconds)
                    if Task.isCancelled { return true }
                    waiters.append(Waiter(id: id, deadline: current.addingTimeInterval(seconds), continuation: c))
                    return false
                }
                if cancelledAlready { c.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let mine: Waiter? = lock.withLock {
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index)
            }
            mine?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Move to `date`, waking every sleep due by then.
    func advance(to date: Date) {
        let due: [Waiter] = lock.withLock {
            current = date
            let ready = waiters.filter { $0.deadline <= date }
            waiters.removeAll { $0.deadline <= date }
            return ready
        }
        for waiter in due { waiter.continuation.resume() }
    }
}

private func settle() async { for _ in 0..<40 { await Task.yield() } }

@Suite("accessory ticker")
@MainActor
struct MeetAccessoryTickerTests {

    private final class Probe {
        var event: MeetEvent?
        var texts: [String?] = []
        var loads = 0
    }

    private func make(_ clock: FakeClock, _ probe: Probe, changes: AsyncStream<Void> = AsyncStream { $0.finish() }) -> MeetAccessoryTicker {
        MeetAccessoryTicker(
            now: { clock.now },
            sleep: { try await clock.sleep($0) },
            load: { probe.loads += 1; return probe.event },
            changes: { changes },
            update: { event, now in
                probe.texts.append(event.flatMap { MeetTimeLabel.label(for: $0, now: now)?.text })
            }
        )
    }

    @Test("the label goes starts-in -> live -> ended by itself, with no session opened and no poll")
    func countsDownByItself() async {
        let clock = FakeClock(at(0))
        let probe = Probe()
        probe.event = meetEvent()           // +10 min .. +40 min
        let ticker = make(clock, probe)
        ticker.start()
        await settle()
        #expect(probe.texts.last == "Starts in 10 min")
        #expect(clock.pendingSleeps == 1)   // exactly one timer

        clock.advance(to: at(60)); await settle()
        #expect(probe.texts.last == "Starts in 9 min")
        clock.advance(to: at(600)); await settle()
        #expect(probe.texts.last == "Live \u{00B7} 30 min left")
        clock.advance(to: at(660)); await settle()
        #expect(probe.texts.last == "Live \u{00B7} 29 min left")
        clock.advance(to: at(2400)); await settle()
        #expect(probe.texts.last??.hasPrefix("Ended ") == true)
        #expect(ticker.isIdle)              // ended: no timer left
        #expect(clock.pendingSleeps == 0)
        ticker.stop()
    }

    @Test("every sleep is at most a minute while a count shows, and a far meeting sleeps until its window")
    func sleepLengths() async {
        let clock = FakeClock(at(0))
        let probe = Probe()
        probe.event = meetEvent(start: 6 * 3600, end: 7 * 3600)
        let ticker = make(clock, probe)
        ticker.start(); await settle()
        #expect(probe.texts.last == .some(nil))               // nothing to say yet
        #expect(clock.requested == [5 * 3600])                // one sleep to the start of the window
        clock.advance(to: at(5 * 3600)); await settle()
        #expect(probe.texts.last == "Starts in 60 min" || probe.texts.last == "Starts in 1 h 0 min")
        #expect(clock.requested.dropFirst().allSatisfy { $0 <= 60 })
        ticker.stop()
    }

    @Test("a boundary re-reads the event, so an extension with no change signal is still picked up")
    func extendedWhileRunning() async {
        let clock = FakeClock(at(0))
        let probe = Probe()
        probe.event = meetEvent(start: 0, end: 600)        // live, 10 min left
        let ticker = make(clock, probe)
        ticker.start(); await settle()
        #expect(probe.texts.last == "Live \u{00B7} 10 min left")
        probe.event = meetEvent(start: 0, end: 1800)       // the calendar moved the end
        clock.advance(to: at(600)); await settle()          // the old end: a boundary
        #expect(probe.texts.last == "Live \u{00B7} 20 min left")
        #expect(probe.loads >= 2)
        ticker.stop()
    }

    @Test("a calendar change reloads at once")
    func calendarChange() async {
        let clock = FakeClock(at(0))
        let probe = Probe()
        probe.event = meetEvent()
        var signal: AsyncStream<Void>.Continuation!
        let stream = AsyncStream<Void> { signal = $0 }
        let ticker = make(clock, probe, changes: stream)
        ticker.start(); await settle()
        #expect(probe.texts.last == "Starts in 10 min")
        probe.event = meetEvent(start: 1200, end: 1800)
        signal.yield(); await settle()
        #expect(probe.texts.last == "Starts in 20 min")
        #expect(clock.pendingSleeps == 1)                   // the old timer was replaced, not added to
        ticker.stop()
    }

    @Test("an all-day or unlinked event arms no timer; stop cancels the one there is")
    func idleAndStop() async {
        let clock = FakeClock(at(0))
        let probe = Probe()
        probe.event = meetEvent(allDay: true)
        let allDay = make(clock, probe)
        allDay.start(); await settle()
        #expect(allDay.isIdle && clock.pendingSleeps == 0)
        allDay.stop()

        probe.event = nil
        let unlinked = make(clock, probe)
        unlinked.start(); await settle()
        #expect(unlinked.isIdle && clock.pendingSleeps == 0)
        unlinked.stop()

        probe.event = meetEvent()
        let running = make(clock, probe)
        running.start(); await settle()
        #expect(clock.pendingSleeps == 1)
        running.stop(); await settle()
        #expect(clock.pendingSleeps == 0 && running.isIdle)
    }
}
