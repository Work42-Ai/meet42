import Foundation
import Observation
import SwiftUI
import Work42PluginKit

/// One attempt per operation. Reads may be polled; mutations are never queued or retried.
nonisolated struct MeetPluginToolsTransport: Sendable {
    let tools: any WidgetPluginToolService

    func call<T: Decodable & Sendable>(_ type: T.Type, mcp: String, tool: String,
                                      arguments: [String: WidgetJSONValue] = [:], changing: Bool = false) async throws -> T {
        try Task.checkCancellation()
        do {
            let result = try await tools.call(mcp: mcp, tool: tool, arguments: arguments, requestId: UUID())
            guard let value = result.structured else {
                throw PluginToolFailure(code: "bad_output", message: "The Mac returned no structured answer.")
            }
            return try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
        } catch {
            throw Self.failure(error, changing: changing)
        }
    }

    static func failure(_ error: any Error, changing: Bool) -> any Error {
        if let failure = error as? PluginToolFailure {
            if failure.code == PluginRemoteFailure.notPermitted { return failure }
            if failure.code == PluginRemoteFailure.outcomeUnknown ||
                (changing && ["cancelled", "timeout", "plugin_unavailable", "bad_output", "bad_reply"].contains(failure.code)) {
                return unknown
            }
            if failure.code == PluginRemoteFailure.macUnreachable {
                // A timed-out mutation may already have reached the Mac. Never offer an automatic retry.
                if changing && ["time", "answer"].contains(where: { failure.message.lowercased().contains($0) }) { return unknown }
                return PluginToolFailure(code: failure.code, message: "Mac asleep or unreachable. Wake your Mac and reconnect.", suggestion: failure.message)
            }
            return failure
        }
        if changing { return unknown }
        return error
    }

    static var unknown: PluginToolFailure {
        PluginToolFailure(code: PluginRemoteFailure.outcomeUnknown,
                          message: "The action may have happened. Check the current state on your Mac before doing it again. It was not retried.")
    }

    static func message(_ error: any Error) -> String {
        if let failure = error as? PluginToolFailure {
            return ([failure.message, failure.suggestion].compactMap { $0 }).joined(separator: " ")
        }
        return error.localizedDescription
    }

    func status() async throws -> MeetRecordingStatus {
        try await call(MeetRecordingStatus.self, mcp: "recordings", tool: "recording_status")
    }
    func transcript() async throws -> MeetTranscriptAnswer {
        try await call(MeetTranscriptAnswer.self, mcp: "recordings", tool: "read_transcript", arguments: ["limit": .number(500)])
    }
    func recording(start: Bool) async throws -> MeetRecordingStatus {
        try await call(MeetRecordingStatus.self, mcp: "recordings", tool: start ? "start_recording" : "stop_recording", changing: true)
    }
    func events(from: Date, to: Date) async throws -> MeetEventList {
        try await call(MeetEventList.self, mcp: "calendar", tool: "list_events", arguments: [
            "from": .string(MeetEventSummary.iso(from)), "to": .string(MeetEventSummary.iso(to))])
    }
    func event(id: String) async throws -> MeetEventSummary {
        try await call(MeetEventSummary.self, mcp: "calendar", tool: "get_event", arguments: ["id": .string(id)])
    }
}

/// Shared with the macOS test target. A reconnect only refreshes status/transcript, never the last action.
@MainActor @Observable
final class RemoteRecordingModel {
    var status: MeetRecordingStatus?
    var transcript: MeetTranscriptAnswer?
    var waiting = false
    var changing = false
    var problem: String?
    var actionProblem: String?
    private let transport: MeetPluginToolsTransport

    init(tools: any WidgetPluginToolService) { transport = MeetPluginToolsTransport(tools: tools) }

    func refresh() async {
        guard !waiting, !changing else { return }
        waiting = true
        defer { waiting = false }
        do {
            status = try await transport.status()
            do { transcript = try await transport.transcript() }
            catch let failure as PluginToolFailure where failure.code == "no_recording" { transcript = nil }
            problem = nil
        } catch is CancellationError { }
        catch { problem = MeetPluginToolsTransport.message(error) }
    }

    func record(start: Bool) async {
        guard !changing, !waiting else { return }
        changing = true
        actionProblem = nil
        defer { changing = false }
        do { status = try await transport.recording(start: start) }
        catch { actionProblem = MeetPluginToolsTransport.message(error) }
    }

    func poll(interval: Duration = .seconds(3)) async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }
}

struct RemoteRecordingView: View {
    @State private var model: RemoteRecordingModel
    init(services: SessionServices) { _model = State(initialValue: RemoteRecordingModel(tools: services.pluginTools)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.waiting || model.changing { ProgressView("Waiting for the Mac…") }
            if let problem = model.problem { Label(problem, systemImage: "wifi.slash") }
            if let problem = model.actionProblem { Label(problem, systemImage: "exclamationmark.triangle") }
            if let status = model.status {
                Text(status.thisSession ? "Recording on your Mac" : status.recording ? "Another session is recording on your Mac" : "Not recording")
                Button(status.thisSession ? "Stop recording" : "Record on Mac") {
                    Task { await model.record(start: !status.thisSession) }
                }
                .disabled(model.waiting || model.changing || model.problem != nil || (status.recording && !status.thisSession))
            }
            if let transcript = model.transcript {
                if transcript.total > transcript.lines.count { Text("Showing the latest \(transcript.lines.count) transcript lines.").font(.caption) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(transcript.lines.enumerated()), id: \.offset) { _, line in
                            Text("\(line.speaker): \(line.text)").textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await model.poll() }
    }
}
