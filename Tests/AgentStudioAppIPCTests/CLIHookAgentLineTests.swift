import AgentStudioCore
import AgentStudioDeadlineTestSupport
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestHarness
import AgentStudioTestSupport
import Foundation
import Synchronization
import Testing

@testable import AgentStudioIPCClientCore

@Suite("Hook progress through the existing Agent Line", .serialized)
struct CLIHookAgentLineTests {
    @Test("a bound tool hook replaces one Agent Line without creating a message", arguments: ["claude-code", "codex"])
    func toolHookUsesExistingLine(provider: String) async throws {
        try await withS5PaneCLIContext(provider: provider) { context in
            let reported = try await runHook(try hookCall("PreToolUse", in: context), in: context)
            #expect(reported.exitCode == 0)
            #expect(reported.standardOutput.isEmpty)
            #expect(reported.standardError.isEmpty)
            let detail = try await readPane(context)
            #expect(detail.agentLine?.summary == "Reading files")
            #expect(detail.messages.isEmpty)
            #expect(context.port.wire.methods.contains("pane.line.set"))
            #expect(!context.port.wire.methods.contains("pane.message.send"))
            #expect(!context.port.wire.methods.contains("pane.message.ask"))
            _ = try await runHook(
                try hookCall("PreToolUse", in: context, fields: ["tool_name": .string("Edit")]), in: context)
            #expect(try await readPane(context).agentLine?.summary == "Editing files")
            _ = try await runHook(try hookCall("Stop", in: context), in: context)
            #expect(try await readPane(context).agentLine == nil)
            #expect(try await readPane(context).messages.isEmpty)
        }
    }

    @Test("Claude's permission-stage question keeps question wording", arguments: ["AskUserQuestion", "Bash"])
    func permissionPromptCaptionMatchesItsKind(tool: String) async throws {
        try await withS5PaneCLIContext { context in
            let reported = try await runHook(
                try hookCall("PermissionRequest", in: context, fields: ["tool_name": .string(tool)]), in: context)
            #expect(reported.exitCode == 0)
            #expect(reported.standardOutput.isEmpty)
            #expect(reported.standardError.isEmpty)
            let summary = try await context.domain.ingestion.sessionSummary(paneId: context.domain.paneId)
            let detail = try await readPane(context)
            if tool == "AskUserQuestion" {
                #expect(summary?.status == .needsYou(.question))
                #expect(detail.agentLine?.summary == "Waiting for your answer in the terminal")
            } else {
                #expect(summary?.status == .needsYou(.approval))
                #expect(detail.agentLine?.summary == "Waiting for approval in the terminal")
            }
        }
    }

    @Test("Agy's native question drives Needs you and its own completion clears it")
    func agyQuestionUsesExistingAttention() async throws {
        try await withS5PaneCLIContext(provider: "agy") { context in
            let tool: JSONValue = .object(["id": .string("question-1"), "name": .string("ask_question")])
            let waiting = try await runHook(
                try hookCall("PreToolUse", in: context, fields: ["toolCall": tool]), in: context)
            #expect(waiting.exitCode == 0)
            #expect(
                try await context.domain.ingestion.sessionSummary(paneId: context.domain.paneId)?.status
                    == .needsYou(.question))
            #expect(try await readPane(context).agentLine?.summary == "Waiting for your answer in the terminal")
            #expect(try await readPane(context).messages.isEmpty)
            _ = try await runHook(try hookCall("PostToolUse", in: context, fields: ["toolCall": tool]), in: context)
            #expect(
                try await context.domain.ingestion.sessionSummary(paneId: context.domain.paneId)?.status
                    == .working(.active))
            #expect(try await readPane(context).agentLine?.summary == "Working")
        }
    }

    @Test("a subagent tool report cannot overwrite its parent's message")
    func subagentDoesNotWriteParentLine() async throws {
        try await withS5PaneCLIContext { context in
            _ = await context.runWithWallClock(["line", "Main task"], now: context.domain.time.now)
            let call = try hookCall("PreToolUse", in: context, fields: ["agent_id": .string("child-agent")])
            let reported = try await runHook(call, in: context)
            #expect(reported.exitCode == 0)
            #expect(try await readPane(context).agentLine?.summary == "Main task")
        }
    }

    @Test("an unknown provider writer never receives the manual pane-writer fallback")
    func unknownWriterHasNoFallback() async throws {
        try await withS5PaneCLIContext { context in
            _ = await context.runWithWallClock(["line", "Main task"], now: context.domain.time.now)
            let environment = context.callEnvironment(store: nil, useStore: true)
            let driver = ControlledDeadlineDriver()
            defer { driver.close() }
            let params = IPCSessionEventParams(
                handle: "self", provider: .init(identifier: "claude-code", version: "fixture", mode: "cli"),
                event: .init(
                    name: .toolActivity, conversationId: "not-bound", turnId: "turn", requestId: nil,
                    toolId: "tool", subagentId: nil, occurrenceId: UUIDv7.generate(),
                    providerFields: IPCSessionProviderEventFields()),
                correlationId: UUIDv7.generate())
            let refused = try await valueFromDedicatedThread {
                let prepared = try ProviderHookAgentLine.prepare(
                    .init(
                        params: params, environment: environment,
                        configuration: .init(
                            socketPath: context.fixture.paths.socketURL.path,
                            authToken: environment["AGENTSTUDIO_PANE_TOKEN"]),
                        deadline: .init(limit: .seconds(2), timing: driver.timing),
                        reportedAt: context.domain.time.now),
                    identifiers: { UUIDv7.generate() })
                defer { prepared?.finish() }
                do {
                    try prepared?.perform()
                    return false
                } catch let failure as IPCDescriptorRemoteFailure {
                    return failure.documentedReason == "bindingRequired"
                }
            }
            #expect(refused)
            #expect(try await readPane(context).agentLine?.summary == "Main task")
        }
    }

    @Test("an unavailable ordering store loses progress without failing the hook or its lifecycle report")
    func storeFailureIsNonfatal() async throws {
        try await withS5PaneCLIContext { context in
            let blocked = context.domain.rootURL.appending(path: "not-a-directory")
            try Data("fixture".utf8).write(to: blocked)
            var call = try hookCall("PreToolUse", in: context)
            call.environmentOverrides = ["AGENTSTUDIO_CLI_STORE": blocked.appending(path: "cli.sqlite").path]
            let output = try await runHook(call, in: context)
            #expect(output.exitCode == 0)
            #expect(output.standardOutput.isEmpty)
            #expect(output.standardError.isEmpty)
            #expect(context.port.wire.methods.contains("session.event"))
            #expect(!context.port.wire.methods.contains("pane.line.set"))
            #expect(try await readPane(context).agentLine == nil)
        }
    }

    @Test("a rejected pane token never applies the prepared message")
    func rejectedCredentialDoesNotWriteLine() async throws {
        try await withS5PaneCLIContext { context in
            _ = await context.runWithWallClock(["line", "Main task"], now: context.domain.time.now)
            let writesBefore = context.port.wire.methods.filter { $0 == "pane.line.set" }.count
            var call = try hookCall("PreToolUse", in: context)
            call.environmentOverrides = ["AGENTSTUDIO_PANE_TOKEN": "rejected-fixture-token"]
            let output = try await runHook(call, in: context)
            #expect(output.exitCode == 0)
            #expect(output.standardOutput.isEmpty)
            #expect(output.standardError.isEmpty)
            #expect(context.port.wire.methods.filter { $0 == "pane.line.set" }.count == writesBefore)
            #expect(try await readPane(context).agentLine?.summary == "Main task")
        }
    }

    @Test("oversized hook input is refused silently before lifecycle or progress writes")
    func oversizedInputIsBounded() async throws {
        try await withS5PaneCLIContext { context in
            let call = try hookCall(
                "PreToolUse", in: context,
                fields: ["padding": .string(String(repeating: "x", count: IPCFramePolicy.maximumRequestFrameBytes * 2))]
            )
            let output = try await runHook(call, in: context)
            #expect(output.exitCode == 0)
            #expect(output.standardOutput.isEmpty)
            #expect(output.standardError.isEmpty)
            #expect(context.port.wire.methods.contains("session.refusal"))
            #expect(!context.port.wire.methods.contains("session.event"))
            #expect(!context.port.wire.methods.contains("pane.line.set"))
        }
    }

    @Test("a lifecycle reply exhausting the original hook budget drops its optional line")
    func noFreshDeadlineForProgress() async throws {
        let held = HeldStep<Data>("hook response held until its original deadline expires")
        let callID = UUIDv7.generate()
        try await withS5PaneCLIContext(
            heldReply: (.number(2), held),
            heldReplyFilter: replyFor(callID)
        ) { context in
            let driver = ControlledDeadlineDriver()
            defer { driver.close() }
            var call = try hookCall("PreToolUse", in: context)
            call.correlationId = callID
            let invocation = call
            let running = Task {
                defer { held.retire() }
                return try await runHook(invocation, in: context, clock: driver)
            }
            do {
                _ = try await held.firstArrival()
                try await valueFromDedicatedThread { try driver.advance(by: .seconds(2)) }
                let output = try await running.value
                #expect(output.exitCode == 0)
                #expect(output.standardOutput.isEmpty)
                #expect(output.standardError.isEmpty)
                #expect(!context.port.wire.methods.contains("pane.line.set"))
            } catch {
                driver.cancel()
                held.retire()
                _ = try? await running.value
                throw error
            }
        }
    }

    @Test("a delayed earlier hook cannot overwrite the later Stop's clear")
    func delayedHookCannotResurrectProgress() async throws {
        let held = HeldStep<Data>("older tool hook response held while Stop clears its line")
        let oldID = UUIDv7.generate()
        try await withS5PaneCLIContext(
            heldReply: (.number(2), held),
            heldReplyFilter: replyFor(oldID)
        ) { context in
            let driver = ControlledDeadlineDriver()
            defer { driver.close() }
            var call = try hookCall("PreToolUse", in: context)
            call.correlationId = oldID
            let olderCall = call
            let older = Task {
                defer { held.retire() }
                return try await runHook(olderCall, in: context, clock: driver)
            }
            do {
                _ = try await held.firstArrival()
                let stopped = try await runHook(try hookCall("Stop", in: context), in: context)
                #expect(stopped.exitCode == 0)
                held.release()
                #expect(try await older.value.exitCode == 0)
                #expect(try await readPane(context).agentLine == nil)
                #expect(try await readPane(context).messages.isEmpty)
            } catch {
                driver.cancel()
                held.retire()
                _ = try? await older.value
                throw error
            }
        }
    }

    @Test("a confirmed Stop can clear its own line when SessionEnd commits before the Stop reply")
    func sessionEndCannotPreemptStopClear() async throws {
        let held = HeldStep<Data>("Stop committed while its reply waits for SessionEnd")
        let stopID = UUIDv7.generate()
        try await withS5PaneCLIContext(
            heldReply: (.number(2), held), heldReplyFilter: replyFor(stopID)
        ) { context in
            _ = try await runHook(try hookCall("PreToolUse", in: context), in: context)
            try #require(try await readPane(context).agentLine != nil)
            let driver = ControlledDeadlineDriver()
            defer { driver.close() }
            var call = try hookCall("Stop", in: context)
            call.correlationId = stopID
            let stopCall = call
            let stopped = Task {
                defer { held.retire() }
                return try await runHook(stopCall, in: context, clock: driver)
            }
            do {
                _ = try await held.firstArrival()
                _ = try await runHook(try hookCall("SessionEnd", in: context), in: context)
                held.release()
                #expect(try await stopped.value.exitCode == 0)
                #expect(try await readPane(context).agentLine == nil)
                #expect(try await readPane(context).messages.isEmpty)
            } catch {
                driver.cancel()
                held.retire()
                _ = try? await stopped.value
                throw error
            }
        }
    }

    private func replyFor(_ id: UUID) -> @Sendable (JSONRPCResponseMessage) -> Bool {
        { response in
            guard case .object(let result)? = response.result,
                case .string(let correlation)? = result["correlationId"]
            else { return false }
            return UUID(uuidString: correlation) == id
        }
    }

    private struct HookCall: Sendable {
        let provider: String
        let event: String
        let payload: Data
        var correlationId: UUID
        var environmentOverrides: [String: String] = [:]
    }

    private func hookCall(
        _ event: String, in context: S5PaneCLIContext, fields: [String: JSONValue] = [:]
    ) throws -> HookCall {
        let snake: [String: JSONValue] = [
            "session_id": .string(context.writer.conversationId), "hook_event_name": .string(event),
            "prompt_id": .string("hook-turn"), "turn_id": .string("hook-turn"),
            "tool_use_id": .string("tool-1"), "tool_name": .string("Read"),
        ]
        let camel: [String: JSONValue] = [
            "conversationId": .string(context.writer.conversationId), "hookEventName": .string(event),
            "invocationNum": .number(1), "fullyIdle": .bool(true),
            "toolCall": .object(["id": .string("tool-1"), "name": .string("read_file")]),
        ]
        let base = context.writer.provider == "agy" ? camel : snake
        return HookCall(
            provider: context.writer.provider == "claude-code" ? "claude" : context.writer.provider,
            event: event,
            payload: try JSONEncoder().encode(JSONValue.object(base.merging(fields) { _, value in value })),
            correlationId: UUIDv7.generate())
    }

    private func runHook(
        _ call: HookCall, in context: S5PaneCLIContext, clock: ControlledDeadlineDriver? = nil
    ) async throws -> ClientCommandLineOutcome {
        let inputURL = context.domain.rootURL.appending(path: "hook-\(call.correlationId).json")
        try call.payload.write(to: inputURL)
        let input = try FileHandle(forReadingFrom: inputURL)
        defer { try? input.close() }
        let descriptor = input.fileDescriptor
        let driver = clock ?? ControlledDeadlineDriver()
        defer { if clock == nil { driver.close() } }
        let environment = context.callEnvironment(store: nil, useStore: true)
            .merging(call.environmentOverrides) { _, value in value }
        return await valueFromDedicatedThread {
            let output = Mutex<[String]>([])
            let errors = Mutex<[String]>([])
            let code = AgentStudioIPCClientCommandLineRunner.run(
                props: .init(
                    arguments: ["hook", call.provider, call.event], environment: environment,
                    executablePath: context.executableURL.path, bundleExecutableURL: nil,
                    standardInput: { call.payload }, identifierGenerator: { call.correlationId },
                    standardOutputSink: { line in output.withLock { $0.append(line) } },
                    standardErrorSink: { line in errors.withLock { $0.append(line) } },
                    now: { context.domain.time.now }, standardInputFileDescriptor: descriptor,
                    deadlineTiming: driver.timing))
            return ClientCommandLineOutcome(
                exitCode: code, standardOutput: output.withLock { $0.joined() },
                standardError: errors.withLock { $0.joined() })
        }
    }

    private func readPane(_ context: S5PaneCLIContext) async throws -> IPCPaneContextGetResult {
        let read = await context.runWithWallClock(["pane"], now: context.domain.time.now)
        return try JSONDecoder().decode(IPCPaneContextGetResult.self, from: Data(read.standardOutput.utf8))
    }
}
