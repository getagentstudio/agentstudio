import AgentStudioIPCTransport
import AgentStudioPrimitives
import AgentStudioProgrammaticControl
import AgentStudioTestHarness
import Foundation
import Testing

@testable import AgentStudioIPCClientCore

@Suite("Agent control CLI")
struct IPCActionControlCLITests {
    @Test("The CLI shows one pending line, preserves the receipt, and reuses the grant for only the named session")
    func timedApprovalHandoff() async throws {
        let endpoint = UnixSocketEndpoint(path: temporaryIPCDescriptorClientSocketPath())
        let directory = fixtureCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let workspaceID = UUIDv7.generate()
        let correlationID = UUIDv7.generate()
        let requestID = UUIDv7.generate()
        let paneID = UUIDv7.generate()
        let pending = IPCActionApprovalPending(
            requestId: requestID, correlationId: correlationID, workspaceId: workspaceID, timeoutSeconds: 120)
        let progressObservation = CLIApprovalProgressObservation(expected: pending)
        let receipt = IPCPaneStartReceipt(
            requestId: requestID, correlationId: correlationID, grantedSessionToken: "fixture-grant",
            grantExpiresAt: now.addingTimeInterval(300),
            result: .started(paneId: paneID, tabId: UUIDv7.generate(), workspaceId: workspaceID, launchLabel: "Codex"))
        let claims = IPCDescriptorClientLockedBox<[IPCClaimLocalSessionParams]>([])
        let listener = UnixSocketListener(endpoint: endpoint)
        try listener.start { connection in
            defer { connection.close() }
            let (authentication, request) = try authenticatedControlRequest(connection)
            claims.set(claims.value() + [authentication])
            switch request.method {
            case "pane.start":
                let parameters = try JSONDecoder().decode(
                    IPCPaneStartParams.self, from: JSONEncoder().encode(request.params))
                #expect(parameters.placement == .newTab(workspaceId: workspaceID))
                #expect(parameters.correlationId == correlationID)
                let progress = try NDJSONFrameEncoder.encode(
                    JSONRPCCodec.encodeNotification(
                        JSONRPCNotification(
                            method: IPCActionApprovalPending.methodName, params: JSONRPCCodec.encodeJSONValue(pending))),
                    maxFrameBytes: 65_536)
                try progressObservation.sendPendingAndHoldFinalReply(progress, connection: connection)
                try connection.send(makeIPCDescriptorClientResponseFrame(id: request.id, result: receipt))
            case "actions.status":
                let status = IPCActionStatusResult(phase: .settled, requestId: requestID, correlationId: correlationID)
                try connection.send(makeIPCDescriptorClientResponseFrame(id: request.id, result: status))
            default:
                Issue.record("Unexpected method \(request.method)")
            }
        }
        defer { listener.stop() }

        let parameters = IPCPaneStartParams(
            placement: .newTab(workspaceId: workspaceID), cwd: "/tmp", launch: .preset(agent: .codex, extraArgs: []),
            correlationId: correlationID)
        let first = await runControlCLI(
            endpoint: endpoint, arguments: ["pane", "start", "--stdin"], sessionID: "caller-a",
            input: try JSONEncoder().encode(parameters),
            runtime: .init(cacheDirectory: directory, now: now, approvalProgress: progressObservation))
        try #require(
            progressObservation.outcome == .reportedBeforeFinalReply,
            "Expected the correlated stderr line before releasing final reply, observed \(String(describing: progressObservation.outcome))"
        )
        #expect(first.exitCode == 0)
        #expect(first.stdout.count == 1)
        let stdout = try #require(first.stdout.first)
        #expect(try JSONDecoder().decode(IPCPaneStartReceipt.self, from: Data(stdout.utf8)) == receipt)
        #expect(first.stderr.count == 1)
        #expect(first.stderr.first?.contains(requestID.uuidString) == true)
        #expect(first.stderr.first?.contains(workspaceID.uuidString) == true)
        #expect(first.stderr.first?.contains("120s") == true)
        #expect(first.stderr.first?.contains("fixture-grant") == false)

        for sessionID in ["caller-a", "caller-b", nil] {
            let followup = await runControlCLI(
                endpoint: endpoint, arguments: ["actions", "status", "--correlation-id", correlationID.uuidString],
                sessionID: sessionID, runtime: .init(cacheDirectory: directory, now: now))
            #expect(followup.exitCode == 0)
            #expect(followup.stderr.isEmpty)
        }
        let observed = claims.value()
        #expect(observed.map { $0.claim?.sessionId } == ["caller-a", "caller-a", "caller-b", nil])
        #expect(observed.map(\.sessionToken) == [nil, "fixture-grant", nil, nil])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 1)
    }

    @Test("A rejected cached token is replaced after one authorized legacy action")
    func rejectedCacheFallsBackBeforeSubmitting() async throws {
        let endpoint = UnixSocketEndpoint(path: temporaryIPCDescriptorClientSocketPath())
        let directory = fixtureCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let expiry = now.addingTimeInterval(300)
        let claim = IPCSessionClaim(provider: "codex", sessionId: "claim")
        let cache = try #require(
            IPCClientSessionTokenCache(socketPath: endpoint.path, claim: claim, directory: directory))
        cache.store("old-grant", expiresAt: expiry, now: now)
        let attemptedTokens = IPCDescriptorClientLockedBox<[String?]>([])
        let submittedMethods = IPCDescriptorClientLockedBox<[String]>([])
        let paneID = UUIDv7.generate()
        let correlationID = UUIDv7.generate()
        let result = IPCTerminalSendInputResult(
            paneId: paneID, commandId: UUIDv7.generate(), correlationId: correlationID,
            disposition: .accepted, queuePosition: nil)
        let listener = UnixSocketListener(endpoint: endpoint)
        try listener.start { connection in
            defer { connection.close() }
            var reader = NDJSONFrameDecoder(maxFrameBytes: 65_536)
            let request = try receiveIPCDescriptorClientRequest(connection: connection, decoder: &reader)
            #expect(request.method == "auth.claimLocalSession")
            let auth = try JSONDecoder().decode(
                IPCClaimLocalSessionParams.self, from: JSONEncoder().encode(request.params))
            attemptedTokens.set(attemptedTokens.value() + [auth.sessionToken])
            if auth.sessionToken != nil {
                try connection.send(
                    makeIPCDescriptorClientErrorFrame(id: request.id, code: -32_001, message: "Revoked"))
                return
            }
            try acceptControlAuthentication(connection, request: request)
            let submitted = try receiveIPCDescriptorClientRequest(connection: connection, decoder: &reader)
            submittedMethods.set(submittedMethods.value() + [submitted.method])
            let encoded = try JSONRPCCodec.encodeJSONValue(result)
            guard case .object(var fields) = encoded else { throw IPCDescriptorClientFixtureError.expectedFailure }
            fields["grantedSessionToken"] = .string("new-grant")
            fields["grantExpiresAt"] = .number(expiry.timeIntervalSinceReferenceDate)
            try connection.send(
                makeIPCDescriptorClientResponseFrame(id: submitted.id, result: JSONValue.object(fields)))
        }
        defer { listener.stop() }

        let invocation = await runControlCLI(
            endpoint: endpoint,
            arguments: [
                "terminal.send", "--handle", paneID.uuidString, "--input", "echo ok\n",
                "--correlation-id", correlationID.uuidString,
            ],
            sessionID: claim.sessionId, runtime: .init(cacheDirectory: directory, now: now))
        #expect(invocation.exitCode == 0)
        #expect(attemptedTokens.value() == ["old-grant", nil])
        #expect(submittedMethods.value() == ["terminal.send"])
        #expect(cache.token(now: now) == "new-grant")
        let output = try #require(invocation.stdout.first)
        let response = try JSONDecoder().decode(JSONValue.self, from: Data(output.utf8))
        guard case .object(let fields) = response else {
            Issue.record("Expected terminal result and session grant fields in one object")
            return
        }
        #expect(fields["grantedSessionToken"] == .string("new-grant"))
        #expect(fields["paneId"] == .string(paneID.uuidString))
    }

    @Test("Explicit credentials replace a cached token without dropping the inherited origin credential")
    func explicitCredentialPrecedence() throws {
        let directory = fixtureCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let socket = "/tmp/session-test.sock"
        let claim = IPCSessionClaim(provider: "codex", sessionId: "chosen")
        let cache = try #require(IPCClientSessionTokenCache(socketPath: socket, claim: claim, directory: directory))
        cache.store("cached", expiresAt: now.addingTimeInterval(300), now: now)
        let environment = [
            "CODEX_THREAD_ID": "inherited", "AGENTSTUDIO_AGENT_SESSION_ID": "fallback",
            "AGENTSTUDIO_PANE_TOKEN": "pane", "AGENTSTUDIO_SESSION_TOKEN": "explicit",
        ]
        let arguments = ["--socket", socket, "--session-id", "chosen"]
        let fromEnvironment = try AgentStudioIPCClientArguments.parseGlobal(
            arguments + ["pane.list"], environment: environment, now: now, sessionTokenCacheDirectory: directory,
            standardInputProvider: { Data() })
        #expect(
            fromEnvironment.configuration.sessionAuthentication
                == .claim(claim, paneToken: "pane", sessionToken: "explicit", usesCachedToken: false))
        let fromInput = try AgentStudioIPCClientArguments.parseGlobal(
            arguments + ["--token-stdin", "pane.list"], environment: environment, now: now,
            sessionTokenCacheDirectory: directory, standardInputProvider: { Data("standard-input\n".utf8) })
        #expect(fromInput.configuration.loginParameters(token: "standard-input").paneToken == "pane")
        #expect(fromInput.configuration.sessionAuthentication == .stdin(claim: claim, paneToken: "pane"))
        #expect(fromInput.configuration.authToken == "standard-input")
    }

    @Test(
        "Each provider environment names its own calling session",
        arguments: [
            ["CODEX_THREAD_ID", "codex"], ["CLAUDE_CODE_SESSION_ID", "claude-code"],
            ["CURSOR_CONVERSATION_ID", "cursor"], ["ANTIGRAVITY_CONVERSATION_ID", "agy"],
            ["AGY_CONVERSATION_ID", "agy"], ["AGENTSTUDIO_AGENT_SESSION_ID", "local"],
        ])
    func providerSessionEnvironment(testCase: [String]) throws {
        let parsed = try AgentStudioIPCClientArguments.parseGlobal(
            ["--socket", "/tmp/session-environment.sock", "pane.list"], environment: [testCase[0]: "test-session"],
            sessionTokenCacheDirectory: fixtureCacheDirectory(), standardInputProvider: { Data() })
        let claim = IPCSessionClaim(provider: testCase[1], sessionId: "test-session")
        #expect(
            parsed.configuration.sessionAuthentication
                == .claim(claim, paneToken: nil, sessionToken: nil, usesCachedToken: false))
    }

    @Test(
        "Antigravity environment prefers ANTIGRAVITY_CONVERSATION_ID without treating AGY_CONVERSATION_ID as ambiguous")
    func antigravitySessionVariablePrecedence() throws {
        let parsed = try AgentStudioIPCClientArguments.parseGlobal(
            ["--socket", "/tmp/agy-precedence.sock", "pane.list"],
            environment: [
                "ANTIGRAVITY_CONVERSATION_ID": "primary-agy-session",
                "AGY_CONVERSATION_ID": "legacy-agy-session",
            ],
            sessionTokenCacheDirectory: fixtureCacheDirectory(), standardInputProvider: { Data() })
        let claim = IPCSessionClaim(provider: "agy", sessionId: "primary-agy-session")
        #expect(
            parsed.configuration.sessionAuthentication
                == .claim(claim, paneToken: nil, sessionToken: nil, usesCachedToken: false))
    }

    @Test("An unclaimed caller that receives a timed grant gets a non-secret stderr hint without caching")
    func unclaimedTimedGrantExplainsReuseWithoutCaching() async throws {
        let endpoint = UnixSocketEndpoint(path: temporaryIPCDescriptorClientSocketPath())
        let directory = fixtureCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let expiry = now.addingTimeInterval(300)
        let paneID = UUIDv7.generate()
        let correlationID = UUIDv7.generate()
        let result = IPCTerminalSendInputResult(
            paneId: paneID, commandId: UUIDv7.generate(), correlationId: correlationID,
            disposition: .accepted, queuePosition: nil)
        let listener = UnixSocketListener(endpoint: endpoint)
        try listener.start { connection in
            defer { connection.close() }
            let (_, submitted) = try authenticatedControlRequest(connection)
            let encoded = try JSONRPCCodec.encodeJSONValue(result)
            guard case .object(var fields) = encoded else { throw IPCDescriptorClientFixtureError.expectedFailure }
            fields["grantedSessionToken"] = .string("unclaimed-secret-grant")
            fields["grantExpiresAt"] = .number(expiry.timeIntervalSinceReferenceDate)
            try connection.send(
                makeIPCDescriptorClientResponseFrame(id: submitted.id, result: JSONValue.object(fields)))
        }
        defer { listener.stop() }

        let invocation = await runControlCLI(
            endpoint: endpoint,
            arguments: [
                "terminal.send", "--handle", paneID.uuidString, "--input", "echo ok\n",
                "--correlation-id", correlationID.uuidString,
            ],
            sessionID: nil, runtime: .init(cacheDirectory: directory, now: now))
        #expect(invocation.exitCode == 0)
        #expect(
            invocation.stderr.contains { $0.contains("AGENTSTUDIO_AGENT_SESSION_ID") && $0.contains("--token-stdin") })
        #expect(invocation.stderr.allSatisfy { !$0.contains("unclaimed-secret-grant") })
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("Each named token cache entry is private, isolated across endpoint and provider, and bounded by expiry")
    func tokenCacheIsolation() throws {
        let directory = fixtureCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let claim = IPCSessionClaim(provider: "codex", sessionId: "shared-id")
        let endpoint = "/tmp/first.sock"
        let cache = try #require(IPCClientSessionTokenCache(socketPath: endpoint, claim: claim, directory: directory))
        let expiry = now.addingTimeInterval(300)
        cache.store("fixture-grant", expiresAt: expiry, now: now)

        let entry = directory.appending(path: cache.entryName)
        #expect(try permissions(directory) == 0o700)
        #expect(try permissions(entry) == 0o600)
        #expect(cache.token(now: now) == "fixture-grant")
        #expect(cache.token(now: expiry) == nil)
        #expect(IPCClientSessionTokenCache(socketPath: endpoint, claim: nil, directory: directory) == nil)
        #expect(
            IPCClientSessionTokenCache(socketPath: "/tmp/other.sock", claim: claim, directory: directory)?
                .token(now: now) == nil)
        #expect(
            IPCClientSessionTokenCache(
                socketPath: endpoint, claim: .init(provider: "agy", sessionId: "shared-id"), directory: directory)?
                .token(now: now) == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: entry.path)
        #expect(cache.token(now: now) == nil)
    }

    @Test("Batch submission uses the bounded approval wait and its compiled descriptor")
    func batchTimeout() throws {
        let correlationID = UUIDv7.generate()
        let inputs = IPCBuiltInMethodCatalogInputs(examples: .init(illustrativeIdentifier: correlationID))
        let arguments = ["actions", "run", "--stdin"]
        let descriptors = try IPCCompiledInvocationResolver().resolve(
            arguments: arguments, authenticationMethod: "auth.claimLocalSession", inputs: inputs)
        let parameters = IPCActionBatchParams(
            correlationId: correlationID, waitTimeoutSeconds: 999,
            steps: [.init(stepIndex: 1, method: "terminal.send", parametersJSON: Data("{}".utf8))])
        let invocation = try AgentStudioIPCClientArguments.parse(
            ["--socket", "/tmp/batch.sock"] + arguments, descriptors: descriptors, environment: [:],
            correlationIDGenerator: { correlationID }, standardInputProvider: { try JSONEncoder().encode(parameters) })
        #expect(invocation.descriptorInvocation.descriptor.metadata.name == "actions.run")
        #expect(try CLIPolicy.descriptorCallLimit(invocation.descriptorInvocation) == .seconds(305))
    }
}

private func fixtureCacheDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "session-cache-fixture-\(UUIDv7.generate())")
}

private func permissions(_ url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
}

private func authenticatedControlRequest(_ connection: UnixSocketConnection) throws
    -> (IPCClaimLocalSessionParams, JSONRPCRequest)
{
    var reader = NDJSONFrameDecoder(maxFrameBytes: 65_536)
    let authentication = try receiveIPCDescriptorClientRequest(connection: connection, decoder: &reader)
    #expect(authentication.method == "auth.claimLocalSession")
    let parameters = try JSONDecoder().decode(
        IPCClaimLocalSessionParams.self, from: JSONEncoder().encode(authentication.params))
    try acceptControlAuthentication(connection, request: authentication)
    return (parameters, try receiveIPCDescriptorClientRequest(connection: connection, decoder: &reader))
}

private func acceptControlAuthentication(_ connection: UnixSocketConnection, request: JSONRPCRequest) throws {
    let authResult = IPCAuthStatusResult.authenticated(
        principalId: UUIDv7.generate(), runtimeId: UUIDv7.generate(), accessMode: .automationSameUser)
    try connection.send(makeIPCDescriptorClientResponseFrame(id: request.id, result: authResult))
}

private struct CLIControlTestRuntime: Sendable {
    let cacheDirectory: URL
    let now: Date
    let approvalProgress: CLIApprovalProgressObservation?

    init(cacheDirectory: URL, now: Date, approvalProgress: CLIApprovalProgressObservation? = nil) {
        self.cacheDirectory = cacheDirectory
        self.now = now
        self.approvalProgress = approvalProgress
    }
}

private func runControlCLI(
    endpoint: UnixSocketEndpoint, arguments: [String], sessionID: String?, input: Data = Data(),
    runtime: CLIControlTestRuntime
) async -> (exitCode: Int32, stdout: [String], stderr: [String]) {
    let output = IPCDescriptorClientLockedBox<[String]>([])
    let progress = IPCDescriptorClientLockedBox<[String]>([])
    let environment = sessionID.map { ["CODEX_THREAD_ID": $0] } ?? [:]
    let stderrSink: @Sendable (String) -> Void = { line in
        progress.set(progress.value() + [line])
        runtime.approvalProgress?.recordStandardError(line)
    }
    let props = AgentStudioIPCClientCommandLineRunner.Props(
        arguments: ["--socket", endpoint.path] + arguments, environment: environment,
        executablePath: "agentstudio", bundleExecutableURL: nil, standardInput: { input },
        identifierGenerator: { UUIDv7.generate() }, standardOutputSink: { output.set(output.value() + [$0]) },
        standardErrorSink: stderrSink, now: { runtime.now }, deadlineTiming: runtime.approvalProgress,
        sessionTokenCacheDirectory: runtime.cacheDirectory)
    let exitCode = await valueFromDedicatedThread { AgentStudioIPCClientCommandLineRunner.run(props: props) }
    runtime.approvalProgress?.finish(exitCode: exitCode)
    return (exitCode, output.value(), progress.value())
}
