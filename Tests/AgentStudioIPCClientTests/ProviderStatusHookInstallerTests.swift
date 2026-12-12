import AgentStudioIPCTransport
import AgentStudioPrimitives
import Foundation
import Testing

@testable import AgentStudioIPCClientCore

@Suite("Provider status hook installer")
struct ProviderStatusHookInstallerTests {
    @Test("installation wires Claude events: async routine facts, synchronous native PermissionRequest callback")
    func installedEventsDecodeTheirRecordedPayloads() throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "agentstudio-status-install-\(UUIDv7.generate())")
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appending(path: "config")
        let packageRoot = root.appending(path: "AgentPackage")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        try FileManager.default.copyItem(
            at: repoRoot.appending(path: "Sources/AgentStudio/Resources/AgentPackage"), to: packageRoot)
        try ClaudeCodePackageInstallation(
            configurationDirectory: config, packageRoot: packageRoot, providerVersion: "2.1.286"
        ).install(notice: { _ in })
        let layout = ProviderIntegrationLayout(provider: .claude, home: config)
        let settings = try JSONDecoder().decode(
            JSONValue.self, from: Data(contentsOf: config.appending(path: "settings.json")))
        guard case .object(let fields) = settings, case .object(let hooks)? = fields["hooks"] else {
            Issue.record("Installed settings have no hooks")
            return
        }
        let fixtures = [
            "SessionStart", "SessionEnd", "UserPromptSubmit", "Stop", "PermissionRequest", "PreToolUse", "PostToolUse",
            "PostToolUseFailure", "StopFailure", "Elicitation", "ElicitationResult",
        ]
        // Routine facts are asynchronous reports bounded at 10 s. PermissionRequest
        // is the one synchronous handler: 2 s report + 60 s human answer + 2 s ask
        // transport + 3 s wrapper = 67 s before Claude kills it with no decision.
        let reportHandling: (isAsync: Bool, timeout: Double) = (true, 10)
        let expectedHandling: [String: (isAsync: Bool, timeout: Double)] = [
            "SessionStart": reportHandling, "SessionEnd": reportHandling, "UserPromptSubmit": reportHandling,
            "Stop": reportHandling, "PermissionRequest": (false, 67), "PreToolUse": reportHandling,
            "PostToolUse": reportHandling, "PostToolUseFailure": reportHandling, "StopFailure": reportHandling,
            "Elicitation": reportHandling, "ElicitationResult": reportHandling,
        ]
        for fixture in fixtures {
            let payload = try RecordedClaudeStatusTrace.payload(fixture)
            let projected = try RecordedClaudeStatusTrace.project(fixture)
            #expect(projected.event.conversationId == payload.sessionId)
            let event = payload.hookEventName
            guard case .array(let groups)? = hooks[event], case .object(let group)? = groups.first,
                case .array(let entries)? = group["hooks"], case .object(let entry)? = entries.first,
                case .string(let command)? = entry["command"]
            else {
                Issue.record("Captured status event \(event) is not installed")
                continue
            }
            let expectedCommand = "\"\(ProviderExpectedEntries.shellQuotedPath(layout.scriptURL.path))\" \(event)"
            #expect(command == expectedCommand)
            #expect(!command.contains("ask --wait"))
            guard let handling = expectedHandling[event] else {
                Issue.record("Captured status event \(event) has no expected handler bounds")
                continue
            }
            #expect(entry["async"] == .bool(handling.isAsync))
            #expect(entry["timeout"] == .number(handling.timeout))
        }
        #expect(hooks["Notification"] == nil)
        // Routine facts stay session.event reports; PermissionRequest waits on the
        // native callback ask, never the legacy pane.message.ask --wait path.
        let script = try String(contentsOf: layout.scriptURL, encoding: .utf8)
        #expect(script.contains("hook claude"))
        #expect(!script.contains("pane.message.ask"))
        #expect(!script.contains("--wait"))
    }

    @Test("Codex retains its installed vocabulary; no unreported failure or question capability is invented")
    func codexKeepsQualifiedVocabulary() throws {
        let expected: Set<String> = [
            "SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest",
            "SubagentStart", "SubagentStop", "Stop", "Interrupt",
        ]
        #expect(Set(CodexHookEventName.installedEvents.map(\.rawValue)) == expected)
        for event in CodexHookEventName.installedEvents {
            let projected = try #require(
                CodexHookProjection.project(
                    eventName: event,
                    payload: CodexFixtures.payload(for: event)))
            #expect(projected.event.name.rawValue != "turnFailed")
            #expect(projected.event.name.rawValue != "question")
            #expect(projected.event.name.rawValue != "elicitation")
        }
    }
}
