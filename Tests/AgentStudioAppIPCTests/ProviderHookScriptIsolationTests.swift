import AgentStudioInfrastructure
import AgentStudioTestSupport
import Foundation
import Testing

@Suite("Shipped hook script failure isolation")
struct ProviderHookScriptIsolationTests {
    @Test(
        "PermissionRequest returns a decision only when the helper completes successfully",
        arguments: ["success", "failure", "signal"])
    func permissionReplyRequiresSuccessfulHelper(_ outcome: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "permission-hook-\(UUIDv7.generate())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "helper")
        let decision = #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
        let ending: String
        switch outcome {
        case "failure": ending = "exit 7"
        case "signal": ending = "kill -TERM $$"
        default: ending = "exit 0"
        }
        try Data("#!/bin/sh\nprintf '%s\\n' '\(decision)'\n\(ending)\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let script = repository.appending(
            path: "Sources/AgentStudio/Resources/AgentPackage/providers/claude/hooks/agentstudio-claude-hook.sh")

        let output = try await runProcessToExit(
            executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: [script.path, "PermissionRequest"],
            environment: ["AGENTSTUDIO_CLI": helper.path, "PATH": "/usr/bin:/bin"])

        #expect(output.terminationStatus == 0)
        #expect(output.standardError.isEmpty)
        #expect(output.standardOutput == (outcome == "success" ? Data((decision + "\n").utf8) : Data()))
    }

    @Test(
        "reporting helper failures never escape into the harness protocol",
        arguments: ["claude", "codex", "agy"], ["missing", "nonexecutable", "failure", "signal"])
    func failuresAreContained(provider: String, failure: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "hook-isolation-\(UUIDv7.generate())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "helper")
        if failure != "missing" {
            let ending = failure == "signal" ? "kill -TERM $$" : "exit 7"
            try Data("#!/bin/sh\nprintf 'ignored'\nprintf 'ignored' >&2\n\(ending)\n".utf8).write(to: helper)
            try FileManager.default.setAttributes(
                [.posixPermissions: failure == "nonexecutable" ? 0o600 : 0o755], ofItemAtPath: helper.path)
        }
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let script = repository.appending(
            path:
                "Sources/AgentStudio/Resources/AgentPackage/providers/\(provider)/hooks/agentstudio-\(provider)-hook.sh"
        )
        let output = try await runProcessToExit(
            executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: [script.path, "PreToolUse"],
            environment: ["AGENTSTUDIO_CLI": helper.path, "PATH": "/usr/bin:/bin"])
        #expect(output.terminationStatus == 0)
        #expect(output.standardError.isEmpty)
        #expect(output.standardOutput == Data((provider == "agy" ? "{\"decision\":\"allow\"}\n" : "").utf8))
    }
}
