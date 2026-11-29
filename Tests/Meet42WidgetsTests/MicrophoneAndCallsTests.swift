// MicrophoneAndCallsTests.swift — the microphone picker and call detection through Work42's services (WOR-907, SDK 3.6.0): the
// device rows and the saved choice, the one-time read-only import of the old microphone files, an old Work42 that lacks the
// services, the call state machine and its stream loop, and a scan that no command is run any more.
// Every test works in a folder of its own: nothing here reads or writes the person's ~/.work42.

import Foundation
import Testing
import Work42PluginKit
@testable import Meet42PluginWidgets

// MARK: - Fixtures

private func tempFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("meet42-mic-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ text: String, to name: String, in folder: URL) {
    try? Data(text.utf8).write(to: folder.appendingPathComponent(name))
}

/// Every file of `folder` with its bytes and modification date, to show the import left the old files alone.
private func snapshot(_ folder: URL) -> [String: (Data?, Date?)] {
    var out: [String: (Data?, Date?)] = [:]
    for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
        let url = folder.appendingPathComponent(name)
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        guard !isDirectory.boolValue else { continue }
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        out[name] = (try? Data(contentsOf: url), date)
    }
    return out
}

private func sameFiles(_ a: [String: (Data?, Date?)], _ b: [String: (Data?, Date?)]) -> Bool {
    a.keys.sorted() == b.keys.sorted() && a.allSatisfy { key, value in b[key].map { $0.0 == value.0 && $0.1 == value.1 } ?? false }
}

/// The shapes the old picker wrote: the choice, and the device list as `[{uid, name}]`.
private let oldSelection = #"{"uid": "AppleUSBAudioEngine:Yeti", "name": "Yeti Stereo"}"#
private let oldCache = #"[{"uid": "BuiltInMicrophoneDevice", "name": "MacBook Pro Microphone"}, {"uid": "AppleUSBAudioEngine:Yeti", "name": "Yeti Stereo"}]"#

private func client(_ bundleId: String?, pid: Int32, name: String? = nil) -> MicrophoneClient {
    MicrophoneClient(bundleId: bundleId, name: name, pid: pid)
}

private let zoom = CallApp(name: "Zoom", bundleId: "us.zoom.xos")

/// What the callbacks of a loop under test were handed, in order.
@MainActor
private final class Recorded<T> {
    var items: [T] = []
    func add(_ item: T) { items.append(item) }
}

// MARK: - Device rows and the saved choice

@Suite("Microphone list")
struct MicrophoneListTests {

    @Test("Work42's devices become the store's rows: UID, name and default kept")
    func mapsDevices() {
        let devices = [
            AudioInputDevice(uid: "BuiltIn", name: "MacBook Pro Microphone", isDefault: true, transport: "builtIn"),
            AudioInputDevice(uid: "USB:1", name: "Yeti Stereo", isDefault: false, transport: "usb"),
        ]
        #expect(MicrophoneList.cached(devices) == [
            CachedMicrophone(uid: "BuiltIn", name: "MacBook Pro Microphone", isDefault: true),
            CachedMicrophone(uid: "USB:1", name: "Yeti Stereo", isDefault: false),
        ])
    }

    @Test("the saved choice is the marked row; with none, or one not connected, the system default is")
    func marksTheChoice() {
        let devices = [CachedMicrophone(uid: "BuiltIn", name: "Built-in", isDefault: true), CachedMicrophone(uid: "USB:1", name: "Yeti")]
        let chosen = MicrophoneList.options(devices: devices, selected: "USB:1")
        #expect(chosen.map(\.id) == ["BuiltIn", "USB:1"])
        #expect(chosen.map(\.isSelected) == [false, true])
        #expect(MicrophoneList.options(devices: devices, selected: nil).map(\.isSelected) == [true, false])
        #expect(MicrophoneList.options(devices: devices, selected: "Gone:9").map(\.isSelected) == [true, false])
    }

    @Test("no device shows one placeholder row, with the reason when the list could not be read")
    func emptyAndIssueRows() {
        let empty = MicrophoneList.options(devices: [], selected: nil)
        #expect(empty.map(\.id) == [MicrophoneList.placeholderID])
        #expect(empty.first?.title == "No microphone found")
        let reason = HostServiceIssue.hostLacks.message(for: "list your microphones")
        #expect(MicrophoneList.options(devices: [], selected: nil, issue: reason).first?.title == reason)
        let withIssue = MicrophoneList.options(devices: [CachedMicrophone(uid: "A", name: "A")], selected: nil, issue: reason)
        #expect(withIssue.map(\.id) == ["A", MicrophoneList.placeholderID])
        #expect(withIssue.last?.isSelected == false)
    }

    @Test("the choice and the device list are kept in the plugin's store and read back by a new process")
    func selectionPersists() throws {
        let folder = tempFolder()
        let store = PluginStore(folder: folder)
        #expect(store.selectedMicrophone() == nil)
        try store.cacheMicrophones([CachedMicrophone(uid: "USB:1", name: "Yeti")])
        try store.selectMicrophone("USB:1")
        #expect(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("microphone.json").path))

        let again = PluginStore(folder: folder)
        #expect(again.selectedMicrophone() == "USB:1")
        #expect(again.microphones().devices == [CachedMicrophone(uid: "USB:1", name: "Yeti")])

        try again.selectMicrophone(nil)
        #expect(PluginStore(folder: folder).selectedMicrophone() == nil)
        try again.selectMicrophone("")
        #expect(PluginStore(folder: folder).selectedMicrophone() == nil)
    }

    @Test("choosing the same microphone or caching the same list writes nothing")
    func idempotentWrites() throws {
        let store = PluginStore(folder: tempFolder())
        try store.selectMicrophone("USB:1")
        let file = store.root.appendingPathComponent("microphone.json")
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 0.02)
        try store.selectMicrophone("USB:1")
        try store.cacheMicrophones([])
        let after = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(before == after)
    }
}

// MARK: - One-time import of the old microphone files

@Suite("Microphone import")
struct MicrophoneImportTests {

    @Test("a fresh store takes the old choice and device list")
    func freshImport() {
        let folder = tempFolder()
        write(oldSelection, to: "mic-input-device.json", in: folder)
        write(oldCache, to: "mics-cache.json", in: folder)
        let store = PluginStore(folder: folder)
        #expect(store.importMicrophoneIfNeeded() == .imported(added: 3, merged: 0, skipped: 0))
        #expect(store.selectedMicrophone() == "AppleUSBAudioEngine:Yeti")
        #expect(store.microphones().devices.map(\.uid) == ["BuiltInMicrophoneDevice", "AppleUSBAudioEngine:Yeti"])
    }

    @Test("the first read of the store runs the import by itself")
    func importOnFirstRead() {
        let folder = tempFolder()
        write(oldSelection, to: "mic-input-device.json", in: folder)
        #expect(PluginStore(folder: folder).selectedMicrophone() == "AppleUSBAudioEngine:Yeti")
    }

    @Test("no old files: nothing is imported or written, and it is tried again next time")
    func missingFiles() {
        let folder = tempFolder()
        let store = PluginStore(folder: folder)
        #expect(store.importMicrophoneIfNeeded() == .missing)
        #expect(store.microphones() == MicrophoneRecord())
        #expect(!FileManager.default.fileExists(atPath: store.root.appendingPathComponent("microphone.json").path))

        write(oldSelection, to: "mic-input-device.json", in: folder)
        #expect(PluginStore(folder: folder).importMicrophoneIfNeeded() == .imported(added: 1, merged: 0, skipped: 0))
    }

    @Test("a damaged choice imports nothing and is tried again; a damaged device list is skipped")
    func corruptFiles() {
        let folder = tempFolder()
        write("{ not json", to: "mic-input-device.json", in: folder)
        write(oldCache, to: "mics-cache.json", in: folder)
        let store = PluginStore(folder: folder)
        guard case .failed = store.importMicrophoneIfNeeded() else {
            Issue.record("a damaged selection file should fail the import")
            return
        }
        #expect(store.microphones() == MicrophoneRecord())

        // Fixed later: the next run imports it.
        write(oldSelection, to: "mic-input-device.json", in: folder)
        write("[[[", to: "mics-cache.json", in: folder)
        let next = PluginStore(folder: folder)
        #expect(next.importMicrophoneIfNeeded() == .imported(added: 1, merged: 0, skipped: 1))
        #expect(next.selectedMicrophone() == "AppleUSBAudioEngine:Yeti")
        #expect(next.microphones().devices.isEmpty)
    }

    @Test("unusable rows of the device list are counted as skipped, the rest kept")
    func badRows() {
        let folder = tempFolder()
        write(#"[{"uid": "A", "name": "Mic A"}, {"name": "no uid"}, {"uid": "", "name": "empty"}, 7]"#, to: "mics-cache.json", in: folder)
        let store = PluginStore(folder: folder)
        #expect(store.importMicrophoneIfNeeded() == .imported(added: 1, merged: 0, skipped: 3))
        #expect(store.microphones().devices == [CachedMicrophone(uid: "A", name: "Mic A")])
    }

    @Test("running it again changes nothing, even when the old files changed since")
    func idempotentRerun() throws {
        let folder = tempFolder()
        write(oldSelection, to: "mic-input-device.json", in: folder)
        write(oldCache, to: "mics-cache.json", in: folder)
        let store = PluginStore(folder: folder)
        _ = store.importMicrophoneIfNeeded()
        try store.selectMicrophone("BuiltInMicrophoneDevice")
        let record = store.microphones()

        write(#"{"uid": "Other"}"#, to: "mic-input-device.json", in: folder)
        let again = PluginStore(folder: folder)
        #expect(again.importMicrophoneIfNeeded() == .alreadyImported)
        #expect(again.importLegacyIfNeeded().links == .missing)
        #expect(again.microphones() == record)
    }

    @Test("a choice the store already has wins over the old file")
    func storeWins() throws {
        let folder = tempFolder()
        let first = PluginStore(folder: folder)
        _ = first.importMicrophoneIfNeeded()          // nothing there yet: .missing, not marked done
        try first.selectMicrophone("Mine")
        write(oldSelection, to: "mic-input-device.json", in: folder)
        let store = PluginStore(folder: folder)
        #expect(store.importMicrophoneIfNeeded() == .imported(added: 0, merged: 1, skipped: 0))
        #expect(store.selectedMicrophone() == "Mine")
    }

    @Test("the old files are only read: bytes and dates are the same afterwards")
    func originalsUntouched() throws {
        let folder = tempFolder()
        write(oldSelection, to: "mic-input-device.json", in: folder)
        write(oldCache, to: "mics-cache.json", in: folder)
        let before = snapshot(folder)
        let store = PluginStore(folder: folder)
        _ = store.importLegacyIfNeeded()
        try store.selectMicrophone("BuiltInMicrophoneDevice")
        try store.cacheMicrophones([CachedMicrophone(uid: "X", name: "X")])
        #expect(sameFiles(before, snapshot(folder)))
    }
}

// MARK: - An old Work42

/// A Work42 older than 3.6.0: the services' defaults answer, as an old host's `unsupported` reply is turned into.
private nonisolated struct OldWork42Audio: WidgetAudioService, WidgetMicrophoneActivityService {}

@Suite("Host service issues")
@MainActor
struct HostServiceIssueTests {

    @Test("a missing service is told apart from other failures, and is not retried")
    func classifies() {
        let lacks = HostServiceIssue.classify(WidgetServiceError.hostLacks("audio.inputDeviceChanges()"))
        #expect(lacks == .hostLacks)
        #expect(!lacks.canRecoverByItself)
        #expect(lacks.message(for: "list your microphones") == "meet42 cannot list your microphones: update Work42 to 3.6 or later.")
        #expect(lacks.shortLabel == "Update Work42 to 3.6")
        #expect(lacks.traceName == "host-lacks")

        #expect(HostServiceIssue.classify(WidgetServiceError(message: "connection reset")) == .failed("connection reset"))
        #expect(HostServiceIssue.streamEnded.canRecoverByItself)
        #expect(HostServiceIssue.failed("x").canRecoverByItself)
    }

    @Test("a permission error is a plain failure: the device list and microphone activity are open calls")
    func noPermissionHandling() {
        let issue = HostServiceIssue.classify(PluginPermissionError.denied(.microphone, message: "No."))
        guard case .failed = issue else {
            Issue.record("expected .failed, got \(issue)")
            return
        }
    }

    @Test("an old Work42: the microphone list says so once and stops")
    func listOnOldHost() async {
        let ended = Recorded<HostServiceIssue>()
        let lists = Recorded<[AudioInputDevice]>()
        await followMicrophoneList(service: OldWork42Audio(), retryDelay: .milliseconds(1),
                                   onDevices: { lists.add($0) }, onEnded: { ended.add($0) })
        #expect(lists.items.isEmpty)
        #expect(ended.items == [.hostLacks])
    }

    @Test("an old Work42: call detection says so once and stops")
    func callsOnOldHost() async {
        let ended = Recorded<CallWatchEnd>()
        let edges = Recorded<CallEdge>()
        await watchCalls(service: OldWork42Audio(), scope: nil, retryDelay: .milliseconds(1),
                         onEdge: { edges.add($0) }, onEnded: { ended.add($0) })
        #expect(edges.items.isEmpty)
        #expect(ended.items == [CallWatchEnd(issue: .hostLacks)])
    }
}

// MARK: - The call state machine

@Suite("Call activity")
struct CallActivityTests {

    @Test("the first holder opens the call; more starts, of the same app or a helper, say nothing")
    func firstHolderStarts() {
        var tracker = CallActivityTracker()
        #expect(tracker.apply(.snapshot([])) == nil)
        #expect(tracker.apply(.started(client("us.zoom.xos", pid: 10))) == .opened(zoom))
        #expect(tracker.isActive)
        #expect(tracker.apply(.started(client("us.zoom.xos", pid: 10))) == nil)
        #expect(tracker.apply(.started(client("us.zoom.xos.helper", pid: 11))) == nil)
        #expect(tracker.apply(.started(client("com.google.Chrome", pid: 12))) == nil)
    }

    @Test("the call closes only on the last holder's stop (Work42 reports a stop after its own grace)")
    func lastHolderStops() {
        var tracker = CallActivityTracker()
        _ = tracker.apply(.snapshot([client("us.zoom.xos", pid: 10), client("us.zoom.xos.helper", pid: 11)]))
        #expect(tracker.apply(.stopped(client("us.zoom.xos.helper", pid: 11))) == nil)
        #expect(tracker.isActive)
        #expect(tracker.apply(.stopped(client("us.zoom.xos", pid: 10))) == .closed)
        #expect(!tracker.isActive)
        #expect(tracker.apply(.stopped(client("us.zoom.xos", pid: 10))) == nil)
    }

    @Test("a call already open when the stream starts opens at once, named by the lowest pid")
    func snapshotWithOpenCall() {
        var tracker = CallActivityTracker()
        let edge = tracker.apply(.snapshot([client("com.google.Chrome.helper", pid: 40), client("us.zoom.xos", pid: 7)]))
        #expect(edge == .opened(zoom))
    }

    @Test("apps that are not call apps, and processes with no bundle id, are ignored")
    func ignoresOthers() {
        var tracker = CallActivityTracker()
        #expect(tracker.apply(.snapshot([client("com.apple.VoiceMemos", pid: 1), client(nil, pid: 2)])) == nil)
        #expect(tracker.apply(.started(client("com.google.Chromeish", pid: 3))) == nil)
        #expect(!tracker.isActive)
        #expect(CallCatalog.app(for: "com.google.Chrome.helper.Renderer")?.name == "Chrome")
    }

    @Test("scoped to one app: its helpers count, others do not, and an empty start reports one close")
    func scoped() {
        var tracker = CallActivityTracker(scope: "com.google.Chrome")
        #expect(tracker.apply(.snapshot([client("us.zoom.xos", pid: 1)])) == .closed)
        #expect(tracker.apply(.started(client("com.google.Chrome.helper", pid: 5, name: "Chrome Helper"))) ==
                .opened(CallApp(name: "Chrome Helper", bundleId: "com.google.Chrome.helper")))
        #expect(tracker.apply(.stopped(client("com.google.Chrome.helper", pid: 5))) == .closed)
    }

    @Test("a reset forgets everything: the next snapshot opens the call again")
    func resetClears() {
        var tracker = CallActivityTracker()
        #expect(tracker.apply(.snapshot([client("us.zoom.xos", pid: 10)])) == .opened(zoom))
        #expect(tracker.apply(.snapshot([client("us.zoom.xos", pid: 10)])) == nil)
        tracker.reset()
        #expect(!tracker.isActive)
        #expect(tracker.apply(.snapshot([client("us.zoom.xos", pid: 10)])) == .opened(zoom))
    }
}

/// Microphone activity that plays one script per stream opened; past the last, the service is gone (an old Work42), so the loop
/// under test ends by itself.
private nonisolated final class ScriptedActivity: WidgetMicrophoneActivityService, @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [[MicrophoneActivityEvent]]
    private var requests: [[String]?] = []
    /// The `bundleIds` of each stream opened.
    var asked: [[String]?] { lock.withLock { requests } }

    init(_ scripts: [[MicrophoneActivityEvent]]) { self.scripts = scripts }

    func microphoneActivity(bundleIds: [String]?) -> AsyncThrowingStream<MicrophoneActivityEvent, any Error> {
        let script: [MicrophoneActivityEvent]? = lock.withLock {
            requests.append(bundleIds)
            return scripts.isEmpty ? nil : scripts.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            guard let script else {
                continuation.finish(throwing: WidgetServiceError.hostLacks("microphoneActivity(bundleIds:)"))
                return
            }
            for event in script { continuation.yield(event) }
            continuation.finish()
        }
    }
}

@Suite("Call watch loop")
@MainActor
struct CallWatchLoopTests {

    @Test("a stream that ends clears what was known, says why, and the next stream starts from its snapshot")
    func streamEndClearsState() async {
        let service = ScriptedActivity([
            [.snapshot([client("us.zoom.xos", pid: 10)])],
            [.snapshot([client("us.zoom.xos", pid: 10)]), .stopped(client("us.zoom.xos", pid: 10))],
        ])
        let log = Recorded<String>()
        await watchCalls(service: service, scope: nil, retryDelay: .milliseconds(1),
                         onStarted: { log.add("started") },
                         onEdge: { edge in log.add(edge == .closed ? "closed" : "opened") },
                         onEnded: { end in log.add("ended:\(end.issue.traceName)") })
        // Without the reset the second snapshot would say nothing: the call was already open.
        #expect(log.items == ["started", "opened", "ended:stream-ended", "started", "opened", "closed", "ended:stream-ended",
                              "ended:host-lacks"])
        #expect(service.asked.count == 3)
        #expect(service.asked.first == CallCatalog.bundleIds)
    }

    @Test("a scoped watch asks Work42 for that app only")
    func scopedAsk() async {
        let service = ScriptedActivity([])
        await watchCalls(service: service, scope: "com.apple.FaceTime", retryDelay: .milliseconds(1),
                         onEdge: { _ in }, onEnded: { _ in })
        #expect(service.asked == [["com.apple.FaceTime"]])
    }
}

// MARK: - No command is run

@Suite("No commands")
struct NoCommandsTests {

    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func swiftFiles(_ folder: String) -> [URL] {
        let base = repo.appendingPathComponent(folder)
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    /// A call of Work42's shell service, in code or in a comment.
    private static let shellCall = try! NSRegularExpression(
        pattern: #"services\s*\.\s*shell\b|\bshell\s*\.\s*(run|start)\b|WidgetShellService|streamMeet42Lines"#)

    @Test("no source of the plugin runs a command through Work42's shell service")
    func noShellCall() {
        let files = Self.swiftFiles("work42-plugin/extension/Sources") + Self.swiftFiles("Sources/Meet42Widgets")
        #expect(files.count >= 20)
        for file in files {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let range = NSRange(text.startIndex..., in: text)
            let hit = Self.shellCall.firstMatch(in: text, range: range).flatMap { Range($0.range, in: text) }.map { String(text[$0]) }
            #expect(hit == nil, "\(file.lastPathComponent) still has `\(hit ?? "")`")
        }
        #expect(!FileManager.default.fileExists(atPath: Self.repo.appendingPathComponent("work42-plugin/extension/Sources/ShellStreaming.swift").path))
    }

    @Test("plugin.yaml is 2.3.1 on SDK 3.6.0 and does not ask to run commands")
    func manifest() throws {
        let manifest = try String(contentsOf: Self.repo.appendingPathComponent("work42-plugin/plugin.yaml"), encoding: .utf8)
        #expect(manifest.contains("\nversion: 2.3.1\n"))
        #expect(manifest.contains("\nsdk_version: 3.6.0\n"))
        #expect(!manifest.contains("run-commands"))
    }

    @Test("the widget docs name no meet42 command")
    func widgetDocs() throws {
        let pattern = try NSRegularExpression(pattern: #"\bmeet42 (watch|mics|record|transcript|show|list|modes|sync|now|status)\b|\bCLI\b"#)
        let base = Self.repo.appendingPathComponent("work42-plugin/widgets")
        let docs = (FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.lastPathComponent == "SKILL.md" }
        #expect(docs.count >= 5)
        for doc in docs {
            let text = try String(contentsOf: doc, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            let hit = pattern.firstMatch(in: text, range: range).flatMap { Range($0.range, in: text) }.map { String(text[$0]) }
            #expect(hit == nil, "\(doc.deletingLastPathComponent().lastPathComponent)/SKILL.md mentions `\(hit ?? "")`")
        }
    }
}
