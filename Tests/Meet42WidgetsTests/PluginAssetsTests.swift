// PluginAssetsTests.swift — the plugin's manifest and agent-facing prompts carry no CLI dependency (WOR-901 slice 1).
//
// Source-level: these read the files under work42-plugin/ straight from the checkout.

import Foundation
import Testing

private enum PluginAssets {
    static let root: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("work42-plugin")

    static func files(under folder: String, extensions: Set<String>) -> [URL] {
        let base = root.appendingPathComponent(folder)
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { extensions.contains($0.pathExtension) }
    }

    static func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
}

@Suite("Plugin assets")
struct PluginAssetsTests {

    @Test func manifestHasNoGlobalSkills() {
        let manifest = PluginAssets.text(PluginAssets.root.appendingPathComponent("plugin.yaml"))
        #expect(!manifest.isEmpty)
        #expect(!manifest.contains("global_skills"))
    }

    @Test func setupSkillIsGone() {
        #expect(!FileManager.default.fileExists(atPath: PluginAssets.root.appendingPathComponent("skills/meet42-setup").path))
    }

    /// A `meet42 <verb>` command, `command -v meet42`, or a pointer at the removed setup skill.
    private static let cliCommand = try! NSRegularExpression(
        pattern: #"command -v meet42|meet42-setup|\bmeet42 (show|list|modes|record|watch|mics|sync|now|status|transcript|link-session|--version)\b"#)

    @Test func agentPromptsNameNoCLICommand() {
        // Workflow stage prompts, session types, intents and every skill: what an agent is told to run.
        let files = ["workflows", "session-types", "intents", "skills"].flatMap {
            PluginAssets.files(under: $0, extensions: ["json", "md"])
        }
        #expect(files.count >= 6)
        for file in files {
            let text = PluginAssets.text(file)
            let range = NSRange(text.startIndex..., in: text)
            let hit = Self.cliCommand.firstMatch(in: text, range: range)
                .flatMap { Range($0.range, in: text) }.map { String(text[$0]) }
            #expect(hit == nil, "\(file.lastPathComponent) tells an agent to run `\(hit ?? "")`")
        }
    }

    @Test func widgetDocsDoNotSendTheAgentToTheSetupSkill() {
        for file in PluginAssets.files(under: "widgets", extensions: ["md"]) {
            let text = PluginAssets.text(file)
            #expect(!text.contains("meet42-setup"), "\(file.deletingLastPathComponent().lastPathComponent) mentions meet42-setup")
            #expect(!text.contains("command -v meet42"), "\(file.deletingLastPathComponent().lastPathComponent) checks for the CLI")
        }
    }

    @Test func meetingWorkflowPromptsUseTheMCPTools() {
        let workflow = PluginAssets.text(PluginAssets.root.appendingPathComponent("workflows/meeting.json"))
        #expect(workflow.contains("get_event"))
        #expect(workflow.contains("recording_status"))
        #expect(workflow.contains("read_transcript"))
    }

    @Test func meetingWorkflowStageRulesCarryNoInstaller() {
        let workflow = PluginAssets.text(PluginAssets.root.appendingPathComponent("workflows/meeting.json"))
        for fragment in ["curl -fsSLO", "ditto -x -k", "codesign", "~/.work42/bin"] {
            #expect(!workflow.contains(fragment), "stage rules still allow `\(fragment)`")
        }
    }
}
