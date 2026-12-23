// PluginStore.swift — the plugin's own record of things meet42 used to keep in files of its own (WOR-901 slices 2 and 3): which
// Work42 session belongs to which calendar event, and the assist modes (and session types) picked for
// calendars and events.
//
// `services.storage` is scoped to one session (and `set` writes into the calling widget's namespace of that session), so it cannot
// answer "which session did this event get?" for the Calendar widget, which lives in Home, or for the hook, which runs in the new
// event session. The plugin therefore keeps one small JSON file per concern in `~/.work42/meet42/plugin-store/`, inside the folder
// plugin.yaml declares read-write:
//
//   links.json   { "version": 1, "links": { "<event id>": { "sessionId", "sessionDir", "prepFiredAt" } } }
//   assist.json  { "version": 1, "calendars", "events", "calendarTypes", "eventTypes" }   (the shape modes.json always had)
//   import.json  which legacy files were already imported, and when
//
// Event ids are the composite ids meet42 has always used (`<host event id>:<occurrence start>`, see `MeetEventKey`), so a link or a
// mode filed before this store existed keeps meaning the same event.
//
// The first access of a process imports what the old files hold, once: `calendar.db` (session links) and `modes.json`. The import
// never writes to them (it reads a private copy of the database), never overwrites what this store already has, tolerates a missing
// or damaged file, and records each source as done only when it was read completely, so running it again changes nothing.

import Foundation
import SQLite3
import Work42PluginKit

// MARK: - Event ids

/// The id meet42 files an occurrence under, and how it is rebuilt from what `services.calendar` reports.
nonisolated enum MeetEventKey {

    /// `<host event id>:<occurrence start as fractional-seconds ISO 8601>`, the id meet42 has always filed under (an id is the same for every
    /// occurrence of a recurring event, which is why the start is part of it).
    static func composite(hostID: String, start: Date) -> String {
        "\(hostID):\(iso(start))"
    }

    static func composite(for event: CalendarEvent) -> String {
        composite(hostID: event.id, start: event.start)
    }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    /// The occurrence start inside a composite id, or nil when the id has none (the host id may itself contain `:`).
    static func start(fromComposite id: String) -> Date? {
        guard let range = id.range(of: #"\d{4}-\d{2}-\d{2}T[^ ]*$"#, options: .regularExpression) else { return nil }
        let text = String(id[range])
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// `<title> · yyyy-MM-dd HH:mm` in the user's local time. The session id is a hash of the title, so the
    /// occurrence start in the title gives each occurrence of a repeated event its own session. A title that
    /// already ends with that stamp is returned as it is, so a retry never stacks a second one.
    static func sessionTitle(_ title: String, start: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let suffix = " · " + formatter.string(from: start)
        return title.hasSuffix(suffix) ? title : title + suffix
    }
}

// MARK: - Records

nonisolated struct SessionLink: Codable, Equatable, Sendable {
    var sessionId: String?
    var sessionDir: String?
    /// ISO 8601, when preparation for the event was started.
    var prepFiredAt: String?
    /// ISO 8601, when a session for the event was last asked for and has not been linked yet (see `PluginStore.claimCreate`).
    /// A file written before this field existed decodes it as nil.
    var createRequestedAt: String?

    var isEmpty: Bool {
        (sessionId ?? "").isEmpty && (sessionDir ?? "").isEmpty && (prepFiredAt ?? "").isEmpty && (createRequestedAt ?? "").isEmpty
    }
}

/// The answer to asking for the right to create an event's session.
nonisolated enum CreateClaim: Equatable, Sendable {
    /// Nobody has asked yet (or the last ask went stale): the caller creates the session.
    case claimed
    /// Someone asked a moment ago and the session is not linked yet: the caller does not create a second one.
    case inFlight
    /// The event already has this session.
    case linked(sessionId: String)
}

/// An input device as the picker remembers it between launches.
nonisolated struct CachedMicrophone: Codable, Equatable, Sendable {
    var uid: String
    var name: String
    var isDefault: Bool = false

    init(uid: String, name: String, isDefault: Bool = false) {
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        uid = try c.decode(String.self, forKey: .uid)
        name = try c.decode(String.self, forKey: .name)
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
    }

    private enum Keys: String, CodingKey { case uid, name, isDefault }
}

/// The plugin's microphone settings: the uid the person chose (nil: system default) and the devices last listed.
nonisolated struct MicrophoneRecord: Codable, Equatable, Sendable {
    var selected: String?
    var devices: [CachedMicrophone] = []

    init(selected: String? = nil, devices: [CachedMicrophone] = []) {
        self.selected = selected
        self.devices = devices
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        selected = try c.decodeIfPresent(String.self, forKey: .selected)
        devices = try c.decodeIfPresent([CachedMicrophone].self, forKey: .devices) ?? []
    }

    private enum Keys: String, CodingKey { case selected, devices }
}

nonisolated struct AssistModes: Codable, Equatable, Sendable {
    var calendars: [String: CalMode] = [:]
    var events: [String: CalMode] = [:]
    /// The session type a calendar's events start (a `session_types` id); no entry means `event`.
    var calendarTypes: [String: String] = [:]
    /// The session type one event starts, overriding its calendar's.
    var eventTypes: [String: String] = [:]

    init(calendars: [String: CalMode] = [:], events: [String: CalMode] = [:],
         calendarTypes: [String: String] = [:], eventTypes: [String: String] = [:]) {
        self.calendars = calendars
        self.events = events
        self.calendarTypes = calendarTypes
        self.eventTypes = eventTypes
    }

    // Tolerant like the old `modes.json`: a map that is missing decodes as empty.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        calendars = try c.decodeIfPresent([String: CalMode].self, forKey: .calendars) ?? [:]
        events = try c.decodeIfPresent([String: CalMode].self, forKey: .events) ?? [:]
        calendarTypes = try c.decodeIfPresent([String: String].self, forKey: .calendarTypes) ?? [:]
        eventTypes = try c.decodeIfPresent([String: String].self, forKey: .eventTypes) ?? [:]
    }

    private enum Keys: String, CodingKey { case calendars, events, calendarTypes, eventTypes }

    /// Event override, then its calendar's choice, then view only.
    func effectiveMode(eventId: String, calendarId: String) -> CalMode {
        events[eventId] ?? calendars[calendarId] ?? .viewOnly
    }

    /// The session type an event starts: its override, else its calendar's default, else `event`.
    func effectiveType(eventId: String, calendarId: String) -> String {
        eventTypes[eventId] ?? calendarTypes[calendarId] ?? "event"
    }
}

/// What one run of the legacy import did, by source.
nonisolated struct LegacyImportReport: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        /// Read completely: `added` entries are new, `merged` filled gaps in entries the store had, `skipped` rows were unusable.
        case imported(added: Int, merged: Int, skipped: Int)
        /// An earlier run already imported this source.
        case alreadyImported
        /// The old file is not there (nothing to import; tried again next time).
        case missing
        /// The old file could not be read; nothing was imported from it (tried again next time).
        case failed(String)
    }

    var links: Outcome
    var modes: Outcome
}

// MARK: - Store

nonisolated final class PluginStore: @unchecked Sendable {

    /// The store every widget and the hook share, in the person's real `~/.work42/meet42`.
    static let shared = PluginStore(folder: RealHome.meet42Folder)

    /// `<folder>/plugin-store`, where this store's files live.
    let root: URL
    /// Where the old `calendar.db` and `modes.json` are read from.
    let legacyFolder: URL

    private let lock = NSLock()
    private var imported = false

    init(folder: URL, legacyFolder: URL? = nil) {
        root = folder.appendingPathComponent("plugin-store", isDirectory: true)
        self.legacyFolder = legacyFolder ?? folder
    }

    private var linksURL: URL { root.appendingPathComponent("links.json") }
    private var assistURL: URL { root.appendingPathComponent("assist.json") }
    private var importURL: URL { root.appendingPathComponent("import.json") }
    private var microphoneURL: URL { root.appendingPathComponent("microphone.json") }

    /// The files whose size and modification time say the store changed (the Calendar polls them cheaply).
    var watchedPaths: [String] { [linksURL.path, assistURL.path] }

    // MARK: Microphone

    /// The microphone the person chose and the input devices last seen (what the picker draws before the live list arrives).
    func microphones() -> MicrophoneRecord {
        locked { microphoneLocked() }
    }

    /// The microphone to record from, as `AudioRecordingRequest.microphoneDevice` takes it; nil when none was chosen (the system
    /// default input records).
    func selectedMicrophone() -> String? {
        let uid = microphones().selected
        return (uid ?? "").isEmpty ? nil : uid
    }

    /// Stores the person's choice (nil goes back to the system default). Calling it again with the same value changes nothing.
    func selectMicrophone(_ uid: String?) throws {
        try lockedThrowing {
            var record = microphoneLocked()
            let value = (uid ?? "").isEmpty ? nil : uid
            guard record.selected != value else { return }
            record.selected = value
            try writeMicrophoneLocked(record)
        }
    }

    /// Remembers the devices of the live list. Writes only when the list changed.
    func cacheMicrophones(_ devices: [CachedMicrophone]) throws {
        try lockedThrowing {
            var record = microphoneLocked()
            guard record.devices != devices else { return }
            record.devices = devices
            try writeMicrophoneLocked(record)
        }
    }

    // MARK: Links

    func link(for eventId: String) -> SessionLink? {
        locked { allLinksLocked()[eventId] }
    }

    func allLinks() -> [String: SessionLink] {
        locked { allLinksLocked() }
    }

    /// Records the session minted for an event. Calling it again with the same values changes nothing; a `sessionDir` of nil keeps the
    /// one already known.
    func linkSession(eventId: String, sessionId: String, sessionDir: String? = nil) throws {
        guard !eventId.isEmpty, !sessionId.isEmpty else { throw PluginStoreError.emptyID }
        try lockedThrowing {
            var links = allLinksLocked()
            var link = links[eventId] ?? SessionLink()
            link.sessionId = sessionId
            if let sessionDir, !sessionDir.isEmpty { link.sessionDir = sessionDir }
            links[eventId] = link
            try writeLinksLocked(links)
        }
    }

    /// How long an ask for a session holds the event before another path may ask again: long enough for a slow mint (worktrees),
    /// short enough that a mint that failed is retried.
    static let createClaimTTL: TimeInterval = 180

    /// The one gate in front of every way a session for `eventId` (the composite id: host event id and occurrence start) gets created.
    /// It is decided and written under the store's lock BEFORE the create is requested, so two paths asking at once get one
    /// `.claimed`, and because it is in `links.json` it holds across a restart of the plugin or Work42. The hook's `linkSession`
    /// ends it (`.linked`); `releaseCreate` ends it early when the create failed.
    func claimCreate(eventId: String, now: Date = Date()) throws -> CreateClaim {
        guard !eventId.isEmpty else { throw PluginStoreError.emptyID }
        return try lockedThrowing {
            var links = allLinksLocked()
            var link = links[eventId] ?? SessionLink()
            if let sessionId = link.sessionId, !sessionId.isEmpty { return .linked(sessionId: sessionId) }
            if let requested = link.createRequestedAt.flatMap(Self.parseISO),
               now.timeIntervalSince(requested) < Self.createClaimTTL, requested <= now.addingTimeInterval(60) {
                return .inFlight
            }
            link.createRequestedAt = MeetEventKey.iso(now)
            links[eventId] = link
            try writeLinksLocked(links)
            return .claimed
        }
    }

    /// Gives the event's claim back after a create that failed, so the next ask is not held for the whole TTL.
    func releaseCreate(eventId: String) throws {
        try lockedThrowing {
            var links = allLinksLocked()
            guard var link = links[eventId], link.createRequestedAt != nil else { return }
            link.createRequestedAt = nil
            if link.isEmpty { links.removeValue(forKey: eventId) } else { links[eventId] = link }
            try writeLinksLocked(links)
        }
    }

    private static func parseISO(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// Notes that preparation for the event started (the time defaults to now).
    func markPrepFired(eventId: String, at date: Date = Date()) throws {
        guard !eventId.isEmpty else { throw PluginStoreError.emptyID }
        try lockedThrowing {
            var links = allLinksLocked()
            var link = links[eventId] ?? SessionLink()
            link.prepFiredAt = MeetEventKey.iso(date)
            links[eventId] = link
            try writeLinksLocked(links)
        }
    }

    // MARK: Modes

    func modes() -> AssistModes {
        locked { modesLocked() }
    }

    func setCalendarMode(_ mode: CalMode?, for calendarId: String) throws {
        try updateModes { $0.calendars[calendarId] = mode }
    }

    func setEventMode(_ mode: CalMode?, for eventId: String) throws {
        try updateModes { $0.events[eventId] = mode }
    }

    func setCalendarType(_ typeId: String?, for calendarId: String) throws {
        try updateModes { $0.calendarTypes[calendarId] = typeId }
    }

    func setEventType(_ typeId: String?, for eventId: String) throws {
        try updateModes { $0.eventTypes[eventId] = typeId }
    }

    private func updateModes(_ change: (inout AssistModes) -> Void) throws {
        try lockedThrowing {
            var modes = modesLocked()
            change(&modes)
            try writeModesLocked(modes)
        }
    }

    // MARK: Import

    /// Runs the legacy import if this process has not yet. Cheap when there is nothing to do; every read goes through it.
    @discardableResult
    func importLegacyIfNeeded() -> LegacyImportReport {
        lock.lock()
        defer { lock.unlock() }
        imported = true   // an explicit call is the import; every later read skips its own
        return importLocked()
    }

    /// Runs only the microphone part of the legacy import if this process has not yet (`importLegacyIfNeeded` runs it too).
    @discardableResult
    func importMicrophoneIfNeeded() -> LegacyImportReport.Outcome {
        lock.lock()
        defer { lock.unlock() }
        imported = true
        var state = readOwnFile(importURL, ImportState.self) ?? ImportState()
        return importMicrophoneLocked(state: &state)
    }

    // MARK: Locked internals

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        ensureImportedLocked()
        return body()
    }

    private func lockedThrowing<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        ensureImportedLocked()
        return try body()
    }

    private func ensureImportedLocked() {
        guard !imported else { return }
        imported = true
        _ = importLocked()
    }

    private func allLinksLocked() -> [String: SessionLink] {
        struct File: Decodable { var links: [String: SessionLink]? }
        return readOwnFile(linksURL, File.self)?.links ?? [:]
    }

    private func writeLinksLocked(_ links: [String: SessionLink]) throws {
        struct File: Encodable { var version = 1; var links: [String: SessionLink] }
        try write(File(links: links), to: linksURL)
    }

    private func modesLocked() -> AssistModes {
        readOwnFile(assistURL, AssistModes.self) ?? AssistModes()
    }

    private func writeModesLocked(_ modes: AssistModes) throws {
        struct File: Encodable {
            var version = 1
            var calendars: [String: CalMode], events: [String: CalMode]
            var calendarTypes: [String: String], eventTypes: [String: String]
        }
        try write(File(calendars: modes.calendars, events: modes.events, calendarTypes: modes.calendarTypes,
                       eventTypes: modes.eventTypes), to: assistURL)
    }

    /// A file of this store, or nil when it is not there. A file that cannot be decoded is set aside (`.corrupt-<time>`) so the next
    /// write starts clean instead of replacing something a person might still want to look at.
    private func readOwnFile<T: Decodable>(_ url: URL, _ type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        if let value = try? JSONDecoder().decode(type, from: data) { return value }
        let aside = url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
        try? FileManager.default.moveItem(at: url, to: aside)
        return nil
    }

    private func microphoneLocked() -> MicrophoneRecord {
        readOwnFile(microphoneURL, MicrophoneRecord.self) ?? MicrophoneRecord()
    }

    private func writeMicrophoneLocked(_ record: MicrophoneRecord) throws {
        try write(MicrophoneFile(record: record), to: microphoneURL)
    }

    /// `microphone.json` on disk: the record under a version.
    private struct MicrophoneFile: Encodable {
        var version = 1
        var selected: String?
        var devices: [CachedMicrophone]

        init(record: MicrophoneRecord) {
            selected = record.selected
            devices = record.devices
        }
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    // MARK: Legacy import

    private struct ImportMarker: Codable {
        var at: String
        var added: Int
        var merged: Int
        var skipped: Int
    }

    private struct ImportState: Codable {
        var version = 1
        var links: ImportMarker?
        var modes: ImportMarker?
        var microphone: ImportMarker?
    }

    private func importLocked() -> LegacyImportReport {
        var state = readOwnFile(importURL, ImportState.self) ?? ImportState()
        let links = importLinksLocked(state: &state)
        let modes = importModesLocked(state: &state)
        _ = importMicrophoneLocked(state: &state)
        return LegacyImportReport(links: links, modes: modes)
    }

    /// The chosen microphone (`mic-input-device.json`) and the device list the old picker cached (`mics-cache.json`). A damaged selection
    /// file imports nothing and is tried again; a damaged cache is only a cache and is skipped. The choice already in this store wins.
    private func importMicrophoneLocked(state: inout ImportState) -> LegacyImportReport.Outcome {
        if state.microphone != nil { return .alreadyImported }
        let selectionFile = legacyFolder.appendingPathComponent("mic-input-device.json")
        let cacheFile = legacyFolder.appendingPathComponent("mics-cache.json")
        let fileManager = FileManager.default
        let hasSelection = fileManager.fileExists(atPath: selectionFile.path)
        let hasCache = fileManager.fileExists(atPath: cacheFile.path)
        guard hasSelection || hasCache else { return .missing }

        var skipped = 0
        var selected: String?
        if hasSelection {
            do {
                let data = try Data(contentsOf: selectionFile)
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw LegacyImportError.cannotRead("mic-input-device.json is not a JSON object")
                }
                if let uid = object["uid"] as? String, !uid.isEmpty { selected = uid } else { skipped += 1 }
            } catch {
                return .failed(String(describing: error))
            }
        }
        var devices: [CachedMicrophone] = []
        if hasCache {
            if let data = try? Data(contentsOf: cacheFile), let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] {
                for row in rows {
                    if let row = row as? [String: Any], let uid = row["uid"] as? String, !uid.isEmpty, let name = row["name"] as? String {
                        devices.append(CachedMicrophone(uid: uid, name: name))
                    } else {
                        skipped += 1
                    }
                }
            } else {
                skipped += 1
            }
        }

        var record = microphoneLocked()
        var added = 0, merged = 0
        if let selected {
            if (record.selected ?? "").isEmpty { record.selected = selected; added += 1 } else { merged += 1 }
        }
        if record.devices.isEmpty, !devices.isEmpty { record.devices = devices; added += devices.count }
        do {
            if added > 0 { try writeMicrophoneLocked(record) }
            state.microphone = marker(added: added, merged: merged, skipped: skipped)
            try write(state, to: importURL)
        } catch {
            return .failed(String(describing: error))
        }
        return .imported(added: added, merged: merged, skipped: skipped)
    }

    private func marker(added: Int, merged: Int, skipped: Int) -> ImportMarker {
        ImportMarker(at: MeetEventKey.iso(Date()), added: added, merged: merged, skipped: skipped)
    }

    private func importLinksLocked(state: inout ImportState) -> LegacyImportReport.Outcome {
        if state.links != nil { return .alreadyImported }
        let database = legacyFolder.appendingPathComponent("calendar.db")
        guard FileManager.default.fileExists(atPath: database.path) else { return .missing }
        let rows: LegacyLinkRows
        do {
            rows = try LegacyCalendarDatabase.readLinks(from: database)
        } catch {
            return .failed(String(describing: error))
        }
        var links = allLinksLocked()
        var added = 0, merged = 0
        for (eventId, legacy) in rows.links {
            if var existing = links[eventId] {
                // What this store already knows wins; the old file only fills what is empty.
                var changed = false
                if (existing.sessionId ?? "").isEmpty, let value = legacy.sessionId { existing.sessionId = value; changed = true }
                if (existing.sessionDir ?? "").isEmpty, let value = legacy.sessionDir { existing.sessionDir = value; changed = true }
                if (existing.prepFiredAt ?? "").isEmpty, let value = legacy.prepFiredAt { existing.prepFiredAt = value; changed = true }
                if changed { links[eventId] = existing; merged += 1 }
            } else {
                links[eventId] = legacy
                added += 1
            }
        }
        do {
            if added + merged > 0 { try writeLinksLocked(links) }
            state.links = marker(added: added, merged: merged, skipped: rows.skipped)
            try write(state, to: importURL)
        } catch {
            return .failed(String(describing: error))
        }
        return .imported(added: added, merged: merged, skipped: rows.skipped)
    }

    private func importModesLocked(state: inout ImportState) -> LegacyImportReport.Outcome {
        if state.modes != nil { return .alreadyImported }
        let file = legacyFolder.appendingPathComponent("modes.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
        let legacy: LegacyModes
        do {
            legacy = try LegacyModes.read(from: file)
        } catch {
            return .failed(String(describing: error))
        }
        var modes = modesLocked()
        var added = 0, merged = 0
        func fold<V: Equatable>(_ old: [String: V], into target: inout [String: V]) {
            for (key, value) in old {
                if target[key] == nil { target[key] = value; added += 1 }
            }
        }
        fold(legacy.modes.calendars, into: &modes.calendars)
        fold(legacy.modes.events, into: &modes.events)
        fold(legacy.modes.calendarTypes, into: &modes.calendarTypes)
        fold(legacy.modes.eventTypes, into: &modes.eventTypes)
        // Entries this store already has differ from the file's by design (a later choice): counted as merged, never overwritten.
        merged = legacy.entryCount - added - legacy.skipped
        do {
            if added > 0 { try writeModesLocked(modes) }
            state.modes = marker(added: added, merged: max(merged, 0), skipped: legacy.skipped)
            try write(state, to: importURL)
        } catch {
            return .failed(String(describing: error))
        }
        return .imported(added: added, merged: max(merged, 0), skipped: legacy.skipped)
    }
}

nonisolated enum PluginStoreError: Error, LocalizedError, Equatable {
    case emptyID

    var errorDescription: String? {
        switch self {
        case .emptyID: return "meet42 plugin store: an event id and a session id are required"
        }
    }
}

// MARK: - Reading the old files

nonisolated struct LegacyLinkRows {
    var links: [String: SessionLink] = [:]
    var skipped = 0
}

nonisolated enum LegacyImportError: Error, CustomStringConvertible {
    case cannotRead(String)
    case notADatabase(String)
    case noTable

    var description: String {
        switch self {
        case .cannotRead(let detail): return "could not read the old file: \(detail)"
        case .notADatabase(let detail): return "calendar.db is not a readable database: \(detail)"
        case .noTable: return "calendar.db has no calendar_events table"
        }
    }
}

/// Reads the session links out of meet42's `calendar.db` without touching it: the database (and its write-ahead log, which holds the
/// newest rows while another process has it open) is copied to a private folder and opened there read-only.
nonisolated enum LegacyCalendarDatabase {

    static func readLinks(from database: URL) throws -> LegacyLinkRows {
        let fileManager = FileManager.default
        let scratch = fileManager.temporaryDirectory.appendingPathComponent("meet42-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: scratch) }
        do {
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
            // No `-shm` (the log's index): without it SQLite rebuilds the index from the log itself, which cannot go stale.
            for suffix in ["", "-wal"] {
                let source = URL(fileURLWithPath: database.path + suffix)
                if fileManager.fileExists(atPath: source.path) {
                    try fileManager.copyItem(at: source, to: scratch.appendingPathComponent("calendar.db" + suffix))
                }
            }
        } catch {
            throw LegacyImportError.cannotRead(String(describing: error))
        }
        return try query(scratch.appendingPathComponent("calendar.db").path)
    }

    private static func query(_ path: String) throws -> LegacyLinkRows {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close(handle)
            throw LegacyImportError.notADatabase(message)
        }
        defer { sqlite3_close(db) }

        // Older databases may lack a column: select NULL for it rather than fail.
        let columns = try columnNames(of: "calendar_events", in: db)
        guard columns.contains("event_id") else { throw LegacyImportError.noTable }
        func column(_ name: String) -> String { columns.contains(name) ? name : "NULL" }
        let sql = "SELECT event_id, \(column("session_id")), \(column("session_dir")), \(column("prep_fired_at")) FROM calendar_events"

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw LegacyImportError.notADatabase(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        var result = LegacyLinkRows()
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw LegacyImportError.notADatabase(String(cString: sqlite3_errmsg(db))) }
            let link = SessionLink(sessionId: text(stmt, 1), sessionDir: text(stmt, 2), prepFiredAt: text(stmt, 3))
            if link.isEmpty { continue }   // an event with no session and no prep: nothing to keep (the bulk of the rows)
            guard let eventId = text(stmt, 0) else {
                result.skipped += 1          // a link with no event to attach to
                continue
            }
            // A session directory or prep time without a session is still kept; a row naming neither is dropped above.
            result.links[eventId] = link
        }
        return result
    }

    private static func columnNames(of table: String, in db: OpaquePointer) throws -> Set<String> {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw LegacyImportError.notADatabase(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        var names: Set<String> = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw LegacyImportError.notADatabase(String(cString: sqlite3_errmsg(db))) }
            if let name = sqlite3_column_text(stmt, 1) { names.insert(String(cString: name)) }
        }
        return names
    }

    /// A column as text; nil for NULL or an empty / blank value.
    private static func text(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL, let raw = sqlite3_column_text(stmt, index) else { return nil }
        let value = String(cString: raw)
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
    }
}

/// `modes.json`, read entry by entry so one bad value does not discard the rest.
nonisolated struct LegacyModes {
    var modes = AssistModes()
    /// Entries that were not usable (a mode that is not one of the three, a value that is not a string).
    var skipped = 0
    /// Every entry the file held, usable or not.
    var entryCount = 0

    static func read(from url: URL) throws -> LegacyModes {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw LegacyImportError.cannotRead(String(describing: error)) }
        // An empty file has always meant an empty store.
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return LegacyModes() }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw LegacyImportError.cannotRead("modes.json is not a JSON object")
        }
        var result = LegacyModes()
        func entries(_ key: String) -> [String: Any] { root[key] as? [String: Any] ?? [:] }
        func modeMap(_ key: String) -> [String: CalMode] {
            var out: [String: CalMode] = [:]
            for (id, value) in entries(key) {
                result.entryCount += 1
                if let raw = value as? String, !id.isEmpty, let mode = CalMode(rawValue: raw) { out[id] = mode } else { result.skipped += 1 }
            }
            return out
        }
        func typeMap(_ key: String) -> [String: String] {
            var out: [String: String] = [:]
            for (id, value) in entries(key) {
                result.entryCount += 1
                if let raw = value as? String, !id.isEmpty, !raw.isEmpty { out[id] = raw } else { result.skipped += 1 }
            }
            return out
        }
        result.modes = AssistModes(calendars: modeMap("calendars"), events: modeMap("events"),
                                   calendarTypes: typeMap("calendarTypes"), eventTypes: typeMap("eventTypes"))
        return result
    }
}
