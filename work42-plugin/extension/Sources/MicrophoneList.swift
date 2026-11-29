// MicrophoneList.swift — the microphone picker's data: Work42's input device list (`services.audio.inputDevices()` /
// `inputDeviceChanges()`, SDK 3.6.0) shown as menu rows, with the choice kept in the plugin's own store.
//
// The host draws the action-area menu once and reads its options at that moment, so the rows come from `PluginStore` (the devices
// last listed and the saved choice), which the live list keeps current; a list that arrives a moment later still shows the next
// time the menu opens.

import Foundation
import Work42PluginKit

nonisolated enum MicrophoneList {

    /// Id of the placeholder row (selecting it does nothing): no device, or why there is no list.
    static let placeholderID = "meet42.no-microphone"

    /// The devices as the store remembers them.
    static func cached(_ devices: [AudioInputDevice]) -> [CachedMicrophone] {
        devices.map { CachedMicrophone(uid: $0.uid, name: $0.name, isDefault: $0.isDefault) }
    }

    /// Menu rows for `devices`. The saved choice is marked; with none saved (or one that is not connected) recording uses the
    /// system default input, so that is the one marked. `issue` is shown instead of an empty list when the list could not be read.
    static func options(devices: [CachedMicrophone], selected: String?, issue: String? = nil) -> [WidgetIntentMenuOption] {
        if devices.isEmpty {
            return [WidgetIntentMenuOption(id: placeholderID, title: issue ?? "No microphone found", icon: "mic.slash", isSelected: false)]
        }
        let chosen = devices.contains { $0.uid == selected } ? selected : devices.first(where: \.isDefault)?.uid
        var rows = devices.map { WidgetIntentMenuOption(id: $0.uid, title: $0.name, icon: "mic", isSelected: $0.uid == chosen) }
        if let issue { rows.append(WidgetIntentMenuOption(id: placeholderID, title: issue, icon: "exclamationmark.triangle", isSelected: false)) }
        return rows
    }
}

/// Follows the input device list until the task is cancelled, handing each list to `onDevices`. When the stream ends (an error, or
/// Work42 closing it) `onEnded` says why and the list is opened again as `HostServiceIssue.waitToRetry` allows.
@MainActor
func followMicrophoneList(
    service: any WidgetAudioService,
    retryDelay: Duration = .seconds(30),
    permissionRecheck: Duration = .seconds(15),
    permissionGranted: @escaping @MainActor () async -> Bool,
    onDevices: @escaping @MainActor ([AudioInputDevice]) -> Void,
    onEnded: @escaping @MainActor (HostServiceIssue) -> Void
) async {
    while !Task.isCancelled {
        var issue = HostServiceIssue.streamEnded
        do {
            for try await devices in service.inputDeviceChanges() {
                if Task.isCancelled { return }
                onDevices(devices)
            }
        } catch {
            if Task.isCancelled { return }
            issue = HostServiceIssue.classify(error)
        }
        if Task.isCancelled { return }
        onEnded(issue)
        guard await issue.waitToRetry(retryDelay: retryDelay, permissionRecheck: permissionRecheck,
                                      permissionGranted: permissionGranted) else { return }
    }
}
