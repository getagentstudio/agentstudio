import AgentStudioPrimitives
import AgentStudioProgrammaticControl
import AgentStudioTestHarness
import Foundation
import Testing

@testable import AgentStudioIPCClientCore

@Suite("AGY package and provider hooks")
struct AgyProviderHookTests {
    @Test("AGY install and remove leave other named packs and their opaque values intact")
    func installationPreservesSiblingPacks() throws {
        let fixture = try CodexHomeFixture()
        defer { fixture.tearDown() }
        let layout = ProviderIntegrationLayout(provider: .agy, home: fixture.codexHome)
        let resource = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/AgentStudio/Resources/AgentPackage")
        let original = try ProviderHookJSONValue.parse(
            Data(
                #"{"orca-status":{"Stop":[{"type":"command","command":"orca","timeout":9}]},"owner-pack":{"extra":9007199254740993}}"#
                    .utf8))
        try Data(original.serialized.utf8).write(to: layout.hookFileURL)

        _ = try ProviderIntegrationInstaller.install(.init(layout: layout, locator: .init(packageRoot: resource)))

        let installed = try ProviderHookJSONValue.parse(Data(contentsOf: layout.hookFileURL))
        #expect(installed["orca-status"] == original["orca-status"])
        #expect(installed["owner-pack"] == original["owner-pack"])
        let pack = try #require(installed["agentstudio"])
        #expect(pack.members?.map(\.name) == AgyHookEventName.allCases.map(\.rawValue))
        for event in AgyHookEventName.allCases {
            let group = try #require(pack[event.rawValue]?.elements?.first)
            let grouped = event == .preToolUse || event == .postToolUse
            #expect(group["matcher"]?.stringValue == (grouped ? "*" : nil))
            let command = grouped ? group["hooks"]?.elements?.first : group
            #expect(command?["type"]?.stringValue == "command")
            #expect(command?["timeout"]?.numberValue == 10)
            #expect(command?["command"]?.stringValue?.hasSuffix(" \(event.rawValue)") == true)
        }
        let inspected = ProviderIntegrationInspector.inspect(.init(layout: layout, environment: [:]))
        #expect(inspected.problems.isEmpty)
        #expect(FileManager.default.fileExists(atPath: layout.home.appending(path: "skills/agentstudio/SKILL.md").path))
        _ = try ProviderIntegrationUninstaller.uninstall(layout: layout)
        let removed = try ProviderHookJSONValue.parse(Data(contentsOf: layout.hookFileURL))
        #expect(removed == original)
    }

    @Test(arguments: AgyHookEventName.allCases)
    func projectsProtoJSON(event: AgyHookEventName) throws {
        let payload = try JSONDecoder().decode(
            AgyHookPayload.self,
            from: Data(
                #"{"conversationId":"session","hookEventName":"\#(event.rawValue)","cwd":"/tmp","modelName":"test","invocationNum":"17","toolCall":{"id":"tool-1","name":"read_file"},"fullyIdle":true}"#
                    .utf8))
        let projected = AgyHookProjection.project(eventName: event, payload: payload, occurrenceId: UUIDv7.generate())
        let expected: IPCSessionEventName? =
            switch event {
            case .sessionStart: .sessionStart
            case .preInvocation: .turnStart
            case .postInvocation: nil
            case .preToolUse: .toolActivity
            case .postToolUse: .toolCompleted
            case .stop: .turnDone
            }
        #expect(projected?.event.name == expected)
        if let projected {
            #expect(projected.provider.identifier == "agy")
            #expect(projected.provider.mode == "cli")
            #expect(projected.event.turnId == (event == .sessionStart ? nil : "17"))
        }
        if event == .preToolUse || event == .postToolUse {
            #expect(projected?.event.toolId == "tool-1")
            #expect(projected?.event.toolName == "read_file")
        }
    }

    @Test(arguments: ["USER_CANCELED", "ERROR", "COMPLETED"])
    func projectsStopReasons(reason: String) throws {
        let payload = try JSONDecoder().decode(
            AgyHookPayload.self,
            from: Data(
                #"{"conversationId":"session","terminationReason":"\#(reason)","error":"failure","invocationNum":2}"#
                    .utf8))
        let event = try #require(
            AgyHookProjection.project(
                eventName: .stop, payload: payload, occurrenceId: UUIDv7.generate())?.event)
        #expect(event.name == (reason == "USER_CANCELED" ? .turnAbort : .turnFailed))
        #expect(event.turnId == "2")
    }

    @Test("AGY tool hooks fall back to stepIdx when toolCall.id is omitted")
    func toolHookFallsBackToStepIdx() throws {
        let payload = try JSONDecoder().decode(
            AgyHookPayload.self,
            from: Data(#"{"conversationId":"session","stepIdx":4,"toolCall":{"name":"run_command"}}"#.utf8))
        let pre = try #require(
            AgyHookProjection.project(eventName: .preToolUse, payload: payload, occurrenceId: UUIDv7.generate()))
        #expect(pre.event.name == .toolActivity)
        #expect(pre.event.toolId == "step-4")
        #expect(pre.event.toolName == "run_command")
        let bogus = try JSONDecoder().decode(
            AgyHookPayload.self,
            from: Data(#"{"conversationId":"session","stepIdx":"bogus","toolCall":{"name":"run_command"}}"#.utf8))
        #expect(
            AgyHookProjection.project(eventName: .preToolUse, payload: bogus, occurrenceId: UUIDv7.generate()) == nil)
    }

    @Test("AGY Stop suppresses turnDone when fullyIdle is false and normalizes lowercase termination reasons")
    func stopRespectsFullyIdleAndCaseInsensitiveReasons() throws {
        let notIdle = try JSONDecoder().decode(
            AgyHookPayload.self,
            from: Data(#"{"conversationId":"session","fullyIdle":false}"#.utf8))
        #expect(AgyHookProjection.project(eventName: .stop, payload: notIdle, occurrenceId: UUIDv7.generate()) == nil)

        let lowerError = try JSONDecoder().decode(
            AgyHookPayload.self,
            from: Data(#"{"conversationId":"session","terminationReason":"error"}"#.utf8))
        let errorEvent = try #require(
            AgyHookProjection.project(eventName: .stop, payload: lowerError, occurrenceId: UUIDv7.generate())?.event)
        #expect(errorEvent.name == .turnFailed)

        let lowerCanceled = try JSONDecoder().decode(
            AgyHookPayload.self,
            from: Data(#"{"conversationId":"session","terminationReason":"canceled"}"#.utf8))
        let cancelEvent = try #require(
            AgyHookProjection.project(eventName: .stop, payload: lowerCanceled, occurrenceId: UUIDv7.generate())?.event)
        #expect(cancelEvent.name == .turnAbort)

        let terminationAlias = try JSONDecoder().decode(
            AgyHookPayload.self,
            from: Data(#"{"conversationId":"session","termination":"error","fullyIdle":true}"#.utf8))
        let aliasEvent = try #require(
            AgyHookProjection.project(eventName: .stop, payload: terminationAlias, occurrenceId: UUIDv7.generate())?
                .event)
        #expect(aliasEvent.name == .turnFailed)
    }

    @Test("AGY pack-level enabled flag is preserved across install merge")
    func preservesPackEnabledFlag() throws {
        let fixture = try CodexHomeFixture()
        defer { fixture.tearDown() }
        let layout = ProviderIntegrationLayout(provider: .agy, home: fixture.codexHome)
        let resource = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/AgentStudio/Resources/AgentPackage")
        try Data(#"{"agentstudio":{"enabled":false}}"#.utf8).write(to: layout.hookFileURL)
        _ = try ProviderIntegrationInstaller.install(.init(layout: layout, locator: .init(packageRoot: resource)))
        let installed = try ProviderHookJSONValue.parse(Data(contentsOf: layout.hookFileURL))
        #expect(installed["agentstudio"]?["enabled"] == .scalar("false"))
        let status = ProviderIntegrationInspector.inspect(.init(layout: layout, environment: [:]))
        #expect(status.verdict != .current)
        #expect(status.problems.contains(.packDisabled(path: layout.hookFileURL.path)))
        let presentation = ProviderIntegrationProblem.packDisabled(path: layout.hookFileURL.path)
            .presentation(provider: .agy)
        #expect(!presentation.recovery.contains("package install"))
        try Data("1\n".utf8).write(to: layout.versionURL)
        let outdated = ProviderIntegrationInspector.inspect(.init(layout: layout, environment: [:]))
        #expect(outdated.problems.contains(.scriptOutdated(path: layout.scriptURL.path, installed: 1, expected: 3)))
    }

    @Test("AGY tool failures carry an ID and a normalized failure category")
    func postToolFailure() throws {
        let payload = try JSONDecoder().decode(
            AgyHookPayload.self,
            from: Data(
                #"{"conversationId":"session","error":"private provider failure","toolCall":{"id":"tool-7","name":"terminal"}}"#
                    .utf8))
        let projected = try #require(
            AgyHookProjection.project(
                eventName: .postToolUse, payload: payload, occurrenceId: UUIDv7.generate()))
        #expect(projected.event.name == .toolFailed)
        #expect(projected.event.toolId == "tool-7")
        #expect(projected.event.failureSummary == "providerError")
    }

    @Test(arguments: ["SessionStart", "PreInvocation", "PostInvocation", "PreToolUse", "PostToolUse", "Stop", "cursor"])
    func wrappersEmitProviderResponseBeforeTelemetry(event: String) async throws {
        let provider: AgentPackageProvider = event == "cursor" ? .cursor : .agy
        let hookEvent = provider == .cursor ? "stop" : event
        let expected =
            switch event {
            case "PreToolUse": "{\"decision\":\"allow\"}\n"
            case "Stop": "{\"decision\":\"\"}\n"
            default: "{}\n"
            }
        let fixture = try CodexHomeFixture()
        defer { fixture.tearDown() }
        let runner = fixture.root.appending(path: "hook.sh")
        let cli = fixture.root.appending(path: "fixture-cli")
        let stdout = fixture.root.appending(path: "stdout")
        let stdin = fixture.root.appending(path: "stdin")
        try Data(
            ProviderHookScript.body(provider: provider, version: ProviderIntegrationVersion.current(for: provider)).utf8
        )
        .write(to: runner)
        let body = """
            #!/bin/sh
            test "$(cat "$RESPONSE")" = "$EXPECTED" && test "$(cat)" = '{"test":true}' && printf ok > "$RESULT"
            printf 'noise'; printf 'noise' >&2
            exit 1
            """
        try Data(body.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        try Data().write(to: stdout)
        try Data(#"{"test":true}"#.utf8).write(to: stdin)
        let output = try FileHandle(forWritingTo: stdout)
        let input = try FileHandle(forReadingFrom: stdin)
        defer {
            try? input.close()
            try? output.close()
        }
        let result = fixture.root.appending(path: "result")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [runner.path, hookEvent]
        process.environment = [
            "AGENTSTUDIO_CLI": cli.path, "RESPONSE": stdout.path,
            "EXPECTED": expected.trimmingCharacters(in: .newlines),
            "RESULT": result.path, "PATH": "/usr/bin:/bin",
        ]
        process.standardInput = input
        process.standardOutput = output
        let status = try await awaitProcessExit(process)
        #expect(status == 0)
        #expect(try String(contentsOf: stdout, encoding: .utf8) == expected)
        #expect(try String(contentsOf: result, encoding: .utf8) == "ok")
    }
}
