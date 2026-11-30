// PermissionsModelTests.swift — the Grant button must come back, whatever Work42 does with the question.

import Foundation
import Testing
import Work42PluginKit
@testable import Meet42PluginWidgets

/// Work42's permissions service: `request` answers as scripted, or never.
private nonisolated final class ScriptedPermissions: WidgetPermissionService, @unchecked Sendable {
    enum Request { case returns(PluginPermissionStatus), hangs, throwsError }
    private let lock = NSLock()
    private var current: [PluginPermission: PluginPermissionStatus] = [:]
    private let behaviour: Request
    private var asked = 0
    var requestCount: Int { lock.withLock { asked } }

    init(_ behaviour: Request) { self.behaviour = behaviour }

    func status(_ permission: PluginPermission) async throws -> PluginPermissionStatus {
        lock.withLock { current[permission] ?? .notAsked }
    }

    func request(_ permission: PluginPermission) async throws -> PluginPermissionStatus {
        lock.withLock { asked += 1 }
        switch behaviour {
        case .returns(let status):
            lock.withLock { current[permission] = status }
            return status
        case .hangs:
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            return .notAsked
        case .throwsError:
            throw WidgetServiceError(message: "Work 42 could not ask.")
        }
    }
}

@Suite("PermissionsModel")
@MainActor
struct PermissionsModelTests {

    private func model(_ permissions: ScriptedPermissions, timeout: Duration = .milliseconds(150)) -> PermissionsModel {
        let model = PermissionsModel()
        model.permissionService = permissions
        model.requestTimeout = timeout
        return model
    }

    @Test("a permission macOS cannot grant here reads Not available, in amber, and opens Settings")
    func unsupportedStatus() {
        #expect(PermissionPresentation.pillText(.unsupported) == "Not available")
        #expect(PermissionPresentation.tone(.unsupported) == .warn)
        #expect(PermissionPresentation.action(.unsupported) == .openSettings)
    }

    @Test("a question nobody answers frees the Grant button after the bound, and says why")
    func hungRequestFreesTheButton() async {
        let permissions = ScriptedPermissions(.hangs)
        let model = model(permissions)
        await model.request(.speechRecognition)
        #expect(model.busy.isEmpty, "the Grant button is enabled again")
        #expect(model.notices[.speechRecognition]?.contains("not answered") == true)
        #expect(permissions.requestCount == 1)

        await model.request(.speechRecognition)
        #expect(permissions.requestCount == 2, "pressing Grant again asks again")
    }

    @Test("while a question is open the button stays off, so one press is one question")
    func busyWhileAsking() async throws {
        let model = model(ScriptedPermissions(.hangs), timeout: .seconds(5))
        let pressed = Task { await model.request(.speechRecognition) }
        for _ in 0..<200 where !model.busy.contains(.speechRecognition) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.busy.contains(.speechRecognition))
        pressed.cancel()
    }

    @Test("a grant clears the row's notice and refreshes the status")
    func grantRefreshes() async {
        let model = model(ScriptedPermissions(.returns(.granted)))
        model.notices[.speechRecognition] = "old"
        await model.request(.speechRecognition)
        #expect(model.busy.isEmpty && model.notices[.speechRecognition] == nil)
        guard case .ready(let rows) = model.phase else { Issue.record("not ready: \(model.phase)"); return }
        #expect(rows.first { $0.permission == .speechRecognition }?.status == .granted)
    }

    @Test("a question left unanswered (status still notAsked) says so, and a thrown error shows its message")
    func noticesForOtherOutcomes() async {
        let dismissed = model(ScriptedPermissions(.returns(.notAsked)))
        await dismissed.request(.microphone)
        #expect(dismissed.notices[.microphone]?.contains("not answered") == true)

        let failing = model(ScriptedPermissions(.throwsError))
        await failing.request(.microphone)
        #expect(failing.notices[.microphone]?.contains("Work 42 could not ask.") == true)
        #expect(failing.busy.isEmpty)
    }
}
