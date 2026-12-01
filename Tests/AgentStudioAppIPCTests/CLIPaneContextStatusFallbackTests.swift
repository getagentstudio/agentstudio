import AgentStudioCore
import AgentStudioDeadlineTestSupport
import AgentStudioIPCClientCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestHarness
import Foundation
import Synchronization
import Testing

@testable import AgentStudioSessions

@Suite("Pane CLI status fallback ordering", .serialized)
struct CLIPaneContextStatusFallbackTests {
    @Test(
        "refused-token title and line allocate a pane epoch then reuse it", arguments: ["title", "line"],
        ["claude", "codex", "cursor"])
    func firstAndCachedEpochUsePaneWriter(verb: String, provider: String) async throws {
        try await withRefusedTokenPaneCLIContext(provider: provider) { context in
            let first = await runFallbackCLI(context, arguments: [verb, "first"])
            #expect(first.exitCode == 0)
            #expect(context.port.wire.methods == ["auth.login", "pane.writer.claimEpoch", "pane.\(verb).set"])
            let claim = try #require(context.port.claims.first)
            #expect(claim.writer == nil)
            #expect(claim.paneClaim?.paneId == context.domain.paneId)
            #expect(claim.paneClaim?.workspaceId.uuidString == context.environment["AGENTSTUDIO_WORKSPACE_ID"])
            let second = await runFallbackCLI(context, arguments: [verb, "second"])
            #expect(second.exitCode == 0)
            #expect(Array(context.port.wire.methods.suffix(2)) == ["auth.login", "pane.\(verb).set"])
            #expect(context.port.claims.count == 1)
            let detail = await context.domain.service.readDetail(
                .init(paneId: PaneId(existingUUID: context.domain.paneId), page: .first))
            guard case .detail(let value) = detail else {
                Issue.record("Missing post-write pane context")
                return
            }
            if verb == "title" {
                #expect(value.agentTitle == "second")
                #expect(context.port.titles.map(\.number.counter) == [1, 2])
                #expect(context.port.titles.allSatisfy { $0.writer == nil && $0.paneClaim == claim.paneClaim })
            } else {
                #expect(value.agentLine?.summary == "second")
                #expect(context.port.lineWriteCount == 2)
            }
            #expect(value.ownSession?.sessionRef.value == context.writer.conversationId)
            #expect(context.port.messages.isEmpty)
        }
    }

    @Test(
        "an unbound fallback status write applies without a credential warning",
        arguments: ["title", "line"], [false, true])
    func unboundWriteIsQuiet(verb: String, absentToken: Bool) async throws {
        try await withRefusedTokenPaneCLIContext(bindSession: false) { context in
            var environment = context.callEnvironment(store: nil, useStore: true)
            if absentToken { environment.removeValue(forKey: "AGENTSTUDIO_PANE_TOKEN") }
            let result = await runFallbackCLI(context, arguments: [verb, "visible status"], environment: environment)
            #expect(result.exitCode == 0)
            let read = await context.domain.service.readDetail(
                .init(paneId: PaneId(existingUUID: context.domain.paneId), page: .first))
            guard case .detail(let detail) = read else {
                Issue.record("Missing unbound pane detail")
                return
            }
            #expect(detail.ownSession == nil)
            if verb == "title" {
                #expect(detail.agentTitle == "visible status")
            } else {
                #expect(detail.agentLine?.summary == "visible status")
            }
            let refusal = await context.domain.ingestion.lastRefusal(paneId: context.domain.paneId)
            #expect(refusal == nil)
            let mailbox = await context.domain.ingestion.statusPublicationMailbox
            #expect(
                mailbox.takeBatch().values.allSatisfy {
                    $0 == .set(.init(status: .unknown))
                })
        }
    }

    @Test(
        "an older call held at rejected login keeps its pre-login slot for first and cached epochs",
        arguments: [false, true], ["title", "line"])
    func rejectedLoginCannotRenumberOlderCall(cachedEpoch: Bool, verb: String) async throws {
        try await withRefusedTokenPaneCLIContext { context in
            if cachedEpoch {
                try #require(await runFallbackCLI(context, arguments: [verb, "seed"]).exitCode == 0)
            }
            let claimsBefore = context.port.claims.count
            let hold = context.port.holdNextRejectedLogin()
            let older = Task {
                let result = await runFallbackCLI(context, arguments: [verb, "older"])
                hold.retire()
                return result
            }
            do {
                let bytes = try await hold.firstArrival()
                let frame = try #require(String(data: bytes, encoding: .utf8))
                let rejected = try JSONRPCCodec.decodeResponse(frame)
                #expect(rejected.error != nil)
                #expect(context.port.claims.count == claimsBefore)
                let newer = await runFallbackCLI(context, arguments: [verb, "newer"])
                try #require(newer.exitCode == 0)
                hold.release()
                let stale = await older.value
                #expect(stale.exitCode != 0)
                #expect(stale.standardError.contains("lastAccepted"))
                let read = await context.domain.service.readDetail(
                    .init(paneId: PaneId(existingUUID: context.domain.paneId), page: .first))
                guard case .detail(let detail) = read else {
                    Issue.record("Missing final pane detail")
                    return
                }
                if verb == "title" {
                    #expect(detail.agentTitle == "newer")
                    let attempts = context.port.titles.filter { $0.text != "seed" }
                    #expect(attempts.map(\.text) == ["newer", "older"])
                    #expect(attempts.map(\.number.counter) == (cachedEpoch ? [3, 2] : [2, 1]))
                } else {
                    #expect(detail.agentLine?.summary == "newer")
                }
            } catch {
                hold.release()
                _ = await older.value
                throw error
            }
        }
    }

    @Test(
        "protected verbs remain refused and record E7 only through session.status",
        arguments: ["notify", "ask", "blockingAsk", "withdraw", "answers", "pane"], [false, true])
    func protectedVerbsNeverFallBack(verb: String, absentToken: Bool) async throws {
        try await withRefusedTokenPaneCLIContext(bindSession: false) { context in
            let arguments: [String]
            switch verb {
            case "notify", "ask": arguments = [verb, "protected"]
            case "blockingAsk": arguments = ["ask", "protected", "--wait", "--timeout", "30"]
            case "withdraw": arguments = [verb, UUIDv7.generate().uuidString]
            default: arguments = [verb]
            }
            var environment = context.callEnvironment(store: nil, useStore: true)
            if absentToken { environment.removeValue(forKey: "AGENTSTUDIO_PANE_TOKEN") }
            let output = await runFallbackCLI(context, arguments: arguments, environment: environment)
            #expect(output.exitCode != 0)
            #expect(!output.standardError.isEmpty)
            let protectedMethod: String
            switch verb {
            case "notify", "ask": protectedMethod = "pane.message.send"
            case "blockingAsk": protectedMethod = "pane.message.ask"
            case "withdraw": protectedMethod = "pane.message.withdraw"
            case "answers": protectedMethod = "pane.message.changes"
            default: protectedMethod = "pane.context.get"
            }
            #expect(
                context.port.wire.methods
                    == [absentToken ? protectedMethod : "auth.login", "session.status"])
            let requests = context.port.wire.requests
            for request in requests where request.method == protectedMethod {
                guard case .object(let parameters) = request.params else {
                    Issue.record("Missing protected method parameters")
                    continue
                }
                #expect(parameters["paneClaim"] == nil)
            }
            let statusRequest = try #require(requests.first { $0.method == "session.status" })
            let status = try JSONDecoder().decode(
                IPCSessionStatusParams.self, from: JSONEncoder().encode(statusRequest.params))
            #expect(status.paneClaim.paneId == context.domain.paneId)
            #expect(status.tokenOutcome == (absentToken ? .absent : .rejected))
            #expect(status.report == .refusal(reason: .credentialNotRecognized))
            #expect(context.port.claims.isEmpty)
            #expect(context.port.messages.isEmpty)
            let refusal = await context.domain.ingestion.lastRefusal(paneId: context.domain.paneId)
            #expect(refusal?.reason == .credentialNotRecognized)
            #expect(refusal?.count == 1)
            let reason = try #require(refusal?.reason)
            let warning = LocalActionSpec.paneAgentConnectionIssue(reason).actionSpec
            #expect(warning.label == "Messages unavailable · restart this shell to reconnect")
            #expect(warning.helpText == warning.label)
            #expect(!warning.helpText.contains(reason.rawValue))
            let mailbox = await context.domain.ingestion.statusPublicationMailbox
            #expect(
                mailbox.takeBatch()[.init(existingUUID: context.domain.paneId)]
                    == .set(.init(status: .unknown, connectionIssue: .credentialNotRecognized)))
            context.domain.clock.advance(by: .seconds(1))
            #expect(context.domain.time.now > (try #require(refusal?.at)))
            let later = await runFallbackCLI(
                context, arguments: ["hook", "claude", "UserPromptSubmit"], environment: environment,
                standardInput: Data(#"{"session_id":"unverified-main","hook_event_name":"UserPromptSubmit"}"#.utf8))
            #expect(later.exitCode == 0)
            #expect(await context.domain.ingestion.lastRefusal(paneId: context.domain.paneId) == refusal)
            #expect(
                mailbox.takeBatch()[.init(existingUUID: context.domain.paneId)]
                    == .set(
                        .init(
                            status: .working(.active), connectionIssue: .credentialNotRecognized,
                            evidence: .unverified, compactPrompt: nil, promptListRevision: 0)))
            for verb in ["title", "line"] {
                #expect(
                    await runFallbackCLI(context, arguments: [verb, "still working"], environment: environment).exitCode
                        == 0)
                #expect(await context.domain.ingestion.lastRefusal(paneId: context.domain.paneId) == refusal)
                #expect(mailbox.takeBatch().isEmpty)
            }
        }
    }

    @Test("hook fallback applies Working without a credential warning", arguments: [false, true])
    func unboundHookIsQuiet(absentToken: Bool) async throws {
        try await withRefusedTokenPaneCLIContext(bindSession: false) { context in
            var environment = context.callEnvironment(store: nil, useStore: true)
            if absentToken { environment.removeValue(forKey: "AGENTSTUDIO_PANE_TOKEN") }
            let output = await runFallbackCLI(
                context, arguments: ["hook", "claude", "UserPromptSubmit"], environment: environment,
                standardInput: Data(#"{"session_id":"unverified-main","hook_event_name":"UserPromptSubmit"}"#.utf8))
            #expect(output.exitCode == 0)
            #expect(context.port.wire.methods == (absentToken ? ["session.status"] : ["auth.login", "session.status"]))
            #expect(await context.domain.ingestion.lastRefusal(paneId: context.domain.paneId) == nil)
            let mailbox = await context.domain.ingestion.statusPublicationMailbox
            #expect(
                mailbox.takeBatch()[.init(existingUUID: context.domain.paneId)]
                    == .set(
                        .init(
                            status: .working(.active), evidence: .unverified,
                            compactPrompt: nil, promptListRevision: 0)))
        }
    }

    @Test("an unrelated no-token failure keeps its original error without attempting a refusal report")
    func unrelatedFailureIsQuietWithReachableReporting() async throws {
        try await withRefusedTokenPaneCLIContext(bindSession: false) { context in
            var environment = context.callEnvironment(store: nil, useStore: true)
            environment.removeValue(forKey: "AGENTSTUDIO_PANE_TOKEN")
            let oversized = String(repeating: "x", count: IPCFramePolicy.maximumRequestFrameBytes)
            let output = await runFallbackCLI(context, arguments: ["notify", oversized], environment: environment)
            #expect(output.exitCode == 1)
            #expect(output.standardError == "notSent(localRequestEncoding)")
            #expect(output.standardOutput.isEmpty)
            #expect(context.port.wire.methods.isEmpty)
            #expect(await context.domain.ingestion.lastRefusal(paneId: context.domain.paneId) == nil)
            let mailbox = await context.domain.ingestion.statusPublicationMailbox
            #expect(mailbox.takeBatch().isEmpty)
            // The same claim, live server and unadvanced deadline can record a genuine failure.
            let protected = await runFallbackCLI(context, arguments: ["notify", "small"], environment: environment)
            #expect(protected.exitCode == 1)
            #expect(context.port.wire.methods.suffix(2) == ["pane.message.send", "session.status"])
            #expect(await context.domain.ingestion.lastRefusal(paneId: context.domain.paneId)?.count == 1)
        }
    }

    @Test("a refused-token shell discovers the same cli.sqlite beside matching runtime metadata")
    func metadataDiscoversExistingStore() async throws {
        try await withRefusedTokenPaneCLIContext { context in
            let storeURL = context.fixture.paths.socketURL.deletingLastPathComponent().appending(path: "cli.sqlite")
            var explicit = context.environment
            explicit["AGENTSTUDIO_CLI_STORE"] = storeURL.path
            explicit["AGENTSTUDIO_CLI_STORE_CHANNEL"] = "debug"
            let seed = await runFallbackCLI(context, arguments: ["title", "seed"], environment: explicit)
            #expect(seed.exitCode == 0)
            let discovered = await runFallbackCLI(
                context, arguments: ["title", "discovered"], environment: context.environment)
            #expect(discovered.exitCode == 0)
            #expect(context.port.claims.count == 1)
            #expect(context.port.titles.map(\.number.counter) == [1, 2])
            let title = try await context.title()
            #expect(title == "discovered")
        }
    }

    @Test(
        "missing, mismatched or unreadable runtime metadata refuses without an ordering mutation",
        arguments: ["missing", "mismatched", "unreadable", "channelMismatch", "missingStore", "mismatchedMissingStore"])
    func missingStoreIsLocalRefusal(metadataCase: String) async throws {
        try await withRefusedTokenPaneCLIContext { context in
            let directory = context.fixture.paths.socketURL.deletingLastPathComponent()
            let hasStore = metadataCase != "missingStore" && metadataCase != "mismatchedMissingStore"
            if hasStore {
                var seedEnvironment = context.environment
                seedEnvironment["AGENTSTUDIO_CLI_STORE"] = directory.appending(path: "cli.sqlite").path
                seedEnvironment["AGENTSTUDIO_CLI_STORE_CHANNEL"] = "debug"
                let seed = await runFallbackCLI(context, arguments: ["title", "seed"], environment: seedEnvironment)
                try #require(seed.exitCode == 0)
            }
            let methodsBefore = context.port.wire.methods
            let claimsBefore = context.port.claims.count
            let titlesBefore = context.port.titles.count
            try await valueFromDedicatedThread {
                let metadataURL = directory.appending(path: "runtime.json")
                switch metadataCase {
                case "missing": try FileManager.default.removeItem(at: metadataURL)
                case "mismatched", "mismatchedMissingStore":
                    try Data(#"{"socketPath":"/another/socket","channel":"debug"}"#.utf8).write(to: metadataURL)
                case "unreadable": try Data("invalid metadata".utf8).write(to: metadataURL)
                case "channelMismatch":
                    try JSONSerialization.data(withJSONObject: [
                        "socketPath": context.fixture.paths.socketURL.path, "channel": "beta",
                    ]).write(to: metadataURL)
                default: break
                }
            }
            let result = await runFallbackCLI(
                context, arguments: ["title", "refused"], environment: context.environment)
            #expect(result.exitCode == 1)
            #expect(result.standardError == "unavailable(orderingStoreUnavailable)")
            #expect(context.port.wire.methods == methodsBefore)
            #expect(context.port.claims.count == claimsBefore)
            #expect(context.port.titles.count == titlesBefore)
            #expect(FileManager.default.fileExists(atPath: directory.appending(path: "cli.sqlite").path) == hasStore)
        }
    }

    @Test("a refused-token lower counter is final and only a new intent receives the next counter")
    func staleCounterNeverResubmits() async throws {
        try await withRefusedTokenPaneCLIContext { context in
            #expect(await runFallbackCLI(context, arguments: ["title", "seed"]).exitCode == 0)
            let seed = try #require(context.port.titles.first)
            let claim = try #require(context.port.claims.first?.paneClaim)
            let higher = IPCPaneTitleSetParams(
                handle: "self", paneClaim: claim, text: "higher",
                writeNumber: .init(epoch: seed.number.epoch, counter: 17),
                correlationId: UUIDv7.generate())
            var tokenless = context.environment
            tokenless.removeValue(forKey: "AGENTSTUDIO_PANE_TOKEN")
            let json = try #require(String(data: JSONEncoder().encode(higher), encoding: .utf8))
            let competing = await runFallbackCLI(
                context, arguments: ["pane.title.set", "--json", json], environment: tokenless)
            #expect(competing.exitCode == 0)
            let refused = await runFallbackCLI(context, arguments: ["title", "lower"])
            #expect(refused.exitCode == 1)
            #expect(refused.standardError == "stale(lastAccepted)")
            #expect(context.port.titles.filter { $0.text == "lower" }.count == 1)
            #expect(try await context.title() == "higher")
            #expect(await runFallbackCLI(context, arguments: ["title", "next"]).exitCode == 0)
            #expect(context.port.titles.last?.number == .init(epoch: seed.number.epoch, counter: 18))
        }
    }

    @Test(
        "an older refused-token call cannot overwrite a newer title through an explicit or discovered store",
        arguments: [false, true], ["claude", "codex", "cursor"])
    func heldOlderCallIsRejected(discoverStore: Bool, provider: String) async throws {
        try await withRefusedTokenPaneCLIContext(provider: provider) { context in
            var seedEnvironment = context.callEnvironment(store: nil, useStore: true)
            if discoverStore {
                seedEnvironment["AGENTSTUDIO_CLI_STORE"] =
                    context.fixture.paths.socketURL.deletingLastPathComponent()
                    .appending(path: "cli.sqlite").path
            }
            let seed = await runFallbackCLI(context, arguments: ["title", "seed"], environment: seedEnvironment)
            try #require(seed.exitCode == 0)
            let writeEnvironment = discoverStore ? context.environment : seedEnvironment
            let scope = UUIDv7.generate()
            let hold = context.port.holdNextTitle(in: scope)
            let older = Task {
                let result = await runFallbackCLI(
                    context, arguments: ["title", "older"], environment: writeEnvironment)
                hold.retire()
                return result
            }
            do {
                let request = try await hold.firstArrival()
                #expect(request.writer == nil)
                #expect(request.paneClaim?.paneId == context.domain.paneId)
                let newer = await runFallbackCLI(context, arguments: ["title", "newer"], environment: writeEnvironment)
                #expect(newer.exitCode == 0)
                hold.release()
                let stale = await older.value
                #expect(stale.exitCode != 0)
                #expect(stale.standardError.contains("lastAccepted"))
                #expect(try await context.title() == "newer")
                #expect(context.port.titles.filter { $0.text == "older" }.count == 1)
                #expect(context.port.titles.map(\.number.counter) == [1, 2, 3])
            } catch {
                hold.release()
                _ = await older.value
                throw error
            }
        }
    }
}

private func withRefusedTokenPaneCLIContext<Output: Sendable>(
    provider: String = "claude", bindSession: Bool = true, _ body: (S5PaneCLIContext) async throws -> Output
) async throws -> Output {
    try await withS5PaneCLIContext(bindSession: bindSession) { context in
        var environment = context.environment
        environment["AGENTSTUDIO_PANE_TOKEN"] = "unrecognized-pane-cli-fixture-token"
        if provider == "codex" || provider == "cursor" {
            environment.removeValue(forKey: "CLAUDE_CODE_SESSION_ID")
            environment[provider == "codex" ? "CODEX_THREAD_ID" : "CURSOR_CONVERSATION_ID"] =
                context.writer.conversationId
        }
        return try await body(
            S5PaneCLIContext(
                domain: context.domain, fixture: context.fixture, port: context.port, clients: context.clients,
                executableURL: context.executableURL, environment: environment, storeURL: context.storeURL,
                writer: context.writer))
    }
}

private func runFallbackCLI(
    _ context: S5PaneCLIContext, arguments: [String], environment: [String: String]? = nil,
    standardInput: Data = Data()
) async -> ClientCommandLineOutcome {
    let environment = environment ?? context.callEnvironment(store: nil, useStore: true)
    let driver = ControlledDeadlineDriver()
    defer { driver.close() }
    return await valueFromDedicatedThread {
        let input = Pipe()
        defer {
            try? input.fileHandleForReading.close()
            try? input.fileHandleForWriting.close()
        }
        do {
            try input.fileHandleForWriting.write(contentsOf: standardInput)
            try input.fileHandleForWriting.close()
        } catch {
            return ClientCommandLineOutcome(
                exitCode: 1, standardOutput: "", standardError: "Fixture stdin failed: \(error)")
        }
        let output = Mutex<[String]>([])
        let error = Mutex<[String]>([])
        let status = AgentStudioIPCClientCommandLineRunner.run(
            props: .init(
                arguments: arguments, environment: environment, executablePath: context.executableURL.path,
                bundleExecutableURL: nil, standardInput: { standardInput }, identifierGenerator: { UUIDv7.generate() },
                standardOutputSink: { line in output.withLock { $0.append(line) } },
                standardErrorSink: { line in error.withLock { $0.append(line) } },
                standardInputFileDescriptor: input.fileHandleForReading.fileDescriptor, deadlineTiming: driver.timing))
        return ClientCommandLineOutcome(
            exitCode: status, standardOutput: output.withLock { $0.joined(separator: "\n") },
            standardError: error.withLock { $0.joined(separator: "\n") })
    }
}
