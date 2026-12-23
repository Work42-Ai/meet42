// MeetAccessoryTicker.swift — keeps the accessory's time text true with no one looking (WOR-1082).
//
// The old label agent re-read the calendar and recomputed every 30 s for as long as it lived. This one is driven by the
// event's own times instead: it loads the event once, again whenever the calendar service says the calendars changed (so a
// moved or extended meeting is picked up), and again at each boundary (the hour before the start, the start, the end). In
// between it holds ONE timer, set for the next moment `MeetAccessoryClock.nextChange` says the text changes: a minute away at
// most while a count shows, and none at all for an all-day, ended or unlinked event. `stop()` cancels everything.

import Foundation

@MainActor
final class MeetAccessoryTicker {

    typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    private let now: @Sendable () -> Date
    private let sleep: Sleep
    private let load: () async -> MeetEvent?
    private let changes: () -> AsyncStream<Void>
    private let update: (MeetEvent?, Date) -> Void

    private var event: MeetEvent?
    private var shownKind: Int?
    private var changeTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?

    /// Never wake sooner than this for a fire date, so a date that rounds to "now" cannot spin.
    static let minimumDelay: TimeInterval = 1

    /// The sleep a real run uses: the timer may slip a little (it is a label, not an alarm) so the system can coalesce wakeups.
    static let systemSleep: Sleep = { seconds in
        try await Task.sleep(for: .seconds(seconds), tolerance: .seconds(min(5, max(1, seconds * 0.05))))
    }

    init(
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping Sleep = MeetAccessoryTicker.systemSleep,
        load: @escaping () async -> MeetEvent?,
        changes: @escaping () -> AsyncStream<Void>,
        update: @escaping (MeetEvent?, Date) -> Void
    ) {
        self.now = now
        self.sleep = sleep
        self.load = load
        self.changes = changes
        self.update = update
    }

    var isIdle: Bool { timerTask == nil }

    func start() {
        stop()
        changeTask = Task { [weak self] in
            guard let self else { return }
            await self.reload()
            let stream = self.changes()
            for await _ in stream {
                if Task.isCancelled { return }
                await self.reload()
            }
        }
    }

    func stop() {
        changeTask?.cancel(); changeTask = nil
        timerTask?.cancel(); timerTask = nil
        event = nil
        shownKind = nil
    }

    private func reload() async {
        let loaded = await load()
        guard !Task.isCancelled else { return }
        event = loaded
        shownKind = nil
        apply()
    }

    /// Publish the text for now and arm the one timer for the next change.
    private func apply() {
        timerTask?.cancel(); timerTask = nil
        let moment = now()
        update(event, moment)
        guard let event, !event.allDay else { return }
        shownKind = MeetAccessoryClock.phase(now: moment, start: event.startsAt, end: event.endsAt, allDay: false).kind
        guard let fire = MeetAccessoryClock.nextChange(now: moment, start: event.startsAt, end: event.endsAt, allDay: false) else { return }
        let delay = max(Self.minimumDelay, fire.timeIntervalSince(moment))
        let sleep = self.sleep
        timerTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.fired()
        }
    }

    private func fired() async {
        guard let event else { return }
        let kind = MeetAccessoryClock.phase(now: now(), start: event.startsAt, end: event.endsAt, allDay: false).kind
        // A boundary re-reads the event (it may have moved with no change signal); a plain minute tick only recomputes.
        if kind != shownKind { await reload() } else { apply() }
    }
}
