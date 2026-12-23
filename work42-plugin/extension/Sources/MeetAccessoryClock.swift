// MeetAccessoryClock.swift — what the accessory says about a meeting, and when that next changes (WOR-1082).
//
// Everything here is a pure function of (now, start, end, allDay): no timers, no I/O. The accessory's driver
// (`MeetAccessoryTicker`) asks `nextChange` for the one date the shown text can change and sleeps until then, so a
// meeting counts down by itself (no 1 Hz tick, no poll) whether or not its session was ever opened. A moved or
// extended event is just a new (start, end): ask again.

import Foundation
import SwiftUI

/// A `TimelineView` schedule that has an entry only when the schedule text can change (`MeetAccessoryClock.nextTick`), instead of
/// one per second. Without a start and end it has the one entry it is asked from.
nonisolated struct MeetScheduleTimeline: TimelineSchedule {
    let start: Date?
    let end: Date?

    nonisolated struct Entries: Sequence, IteratorProtocol {
        let start: Date?
        let end: Date?
        var cursor: Date?

        mutating func next() -> Date? {
            guard let current = cursor else { return nil }
            if let start, let end, end > start {
                cursor = MeetAccessoryClock.nextTick(now: current, start: start, end: end)
            } else {
                cursor = nil
            }
            return current
        }
    }

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(start: start, end: end, cursor: startDate)
    }
}

/// What the accessory shows for an event at one moment.
nonisolated enum MeetAccessoryPhase: Equatable {
    /// Nothing to say: an all-day event, or more than an hour before the start.
    case hidden
    /// "Starts in N min", from `MeetAccessoryClock.upcomingWindow` before the start.
    case upcoming(minutes: Int)
    /// "Live · N min left".
    case inProgress(minutesLeft: Int)
    /// "Ended h:mm": terminal, nothing changes any more.
    case ended(at: Date)

    /// The phase without its minutes: a change of kind is a boundary (start of the window, start, end).
    var kind: Int {
        switch self {
        case .hidden: 0
        case .upcoming: 1
        case .inProgress: 2
        case .ended: 3
        }
    }
}

nonisolated enum MeetAccessoryClock {

    /// How long before the start "Starts in N min" appears.
    static let upcomingWindow: TimeInterval = 3600

    /// Whole minutes shown for `seconds`, rounded up and never below 1 (what the accessory has always said).
    static func minutes(_ seconds: TimeInterval) -> Int { max(1, Int((seconds / 60).rounded(.up))) }

    static func phase(now: Date, start: Date, end: Date, allDay: Bool) -> MeetAccessoryPhase {
        if allDay { return .hidden }
        let untilStart = start.timeIntervalSince(now)
        let untilEnd = end.timeIntervalSince(now)
        if untilEnd <= 0 { return .ended(at: end) }
        if untilStart <= 0 { return .inProgress(minutesLeft: minutes(untilEnd)) }
        if untilStart <= upcomingWindow { return .upcoming(minutes: minutes(untilStart)) }
        return .hidden
    }

    /// The first moment after `now` at which `phase` is not what it is now, or nil when it never changes again (an all-day or
    /// ended event). Strictly later than `now`, and at most a minute away while a count is showing.
    static func nextChange(now: Date, start: Date, end: Date, allDay: Bool) -> Date? {
        switch phase(now: now, start: start, end: end, allDay: allDay) {
        case .hidden:
            // Before the window opens the only change is the window itself; an all-day event never changes.
            return allDay ? nil : start.addingTimeInterval(-upcomingWindow)
        case .upcoming(let minutes):
            // "N min" becomes "N-1 min" once the time left drops to (N-1) minutes; at N == 1 that is the start.
            return start.addingTimeInterval(-TimeInterval(minutes - 1) * 60)
        case .inProgress(let minutesLeft):
            return end.addingTimeInterval(-TimeInterval(minutesLeft - 1) * 60)
        case .ended:
            return nil
        }
    }

    /// For a view that stays on after the end ("Over by N min", the recording pill): the next change, else the next whole
    /// minute of overtime. Never nil for a timed event.
    static func nextTick(now: Date, start: Date, end: Date) -> Date {
        if let next = nextChange(now: now, start: start, end: end, allDay: false) { return next }
        let over = max(0, now.timeIntervalSince(end))
        return end.addingTimeInterval((over / 60).rounded(.down) * 60 + 60)
    }
}
