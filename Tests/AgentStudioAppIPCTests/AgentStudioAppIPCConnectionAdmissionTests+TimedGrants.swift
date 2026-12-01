import AgentStudioAppIPC
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestSupport
import Foundation
import Synchronization
import Testing

extension AgentStudioAppIPCConnectionAdmissionTests {
    @Test("The server's injected approval clock expires a grant at the exact deadline")
    func timedGrantExpiresOnServerClock() async throws {
        let clock = TestPushClock()
        let scenario = TimedGrantSocketScenario(approvalClock: clock)
        try await withLiveServer(makeFixture: scenario.makeServer) { fixture in
            try fixture.server.start()
            let token = try await scenario.mintWorkspaceGrant(on: fixture, paneToken: nil)
            let claim = IPCClaimLocalSessionParams(claim: scenario.sessionA, paneToken: nil, sessionToken: token)
            let request = try authorityRequest("auth.claimLocalSession", id: 1, claim)

            clock.advance(by: .seconds(299))
            var before = try await TimedGrantTestConnection(fixture)
            defer { before.connection.close() }
            let accepted = try await before.call(request)
            #expect(try decodeResponseResult(IPCAuthStatusResult.self, from: accepted) != .unauthenticated)

            clock.advance(by: .seconds(1))
            var after = try await TimedGrantTestConnection(fixture)
            defer { after.connection.close() }
            let expired = try await after.call(request)
            #expect(expired.error?.code == -32_001)
            #expect(expired.result == nil)
        }
    }

    @Test("A workspace grant covers only its calling session and workspace", arguments: [false, true])
    func timedWorkspaceGrantSeparatesSiblingSessions(hasInheritedPane: Bool) async throws {
        let scenario = TimedGrantSocketScenario()
        try await withLiveServer(makeFixture: scenario.makeServer) { fixture in
            try fixture.server.start()
            let paneToken = try scenario.inheritedPaneToken(on: fixture, enabled: hasInheritedPane)

            let sessionToken = try await scenario.mintWorkspaceGrant(on: fixture, paneToken: paneToken)
            var followup = try await TimedGrantTestConnection(fixture)
            defer { followup.connection.close() }
            try await followup.claim(scenario.sessionA, paneToken: paneToken, sessionToken: sessionToken)

            let result = try await followup.call(terminalSnapshot(scenario.targetPaneId, id: 2))
            let status = try decodeResponseResult(IPCTerminalSnapshotResult.self, from: result)
            #expect(status.paneId == scenario.targetPaneId)
            let ownPaneCalls: [TimedGrantTestRuntimePort.Call] =
                hasInheritedPane ? [.snapshot(scenario.originPaneId)] : []
            let allowedCalls = ownPaneCalls + [.send(scenario.targetPaneId), .snapshot(scenario.targetPaneId)]
            #expect(scenario.runtimePort.recordedCalls == allowedCalls)

            // Reuse A's credential with B's distinct claim, even when both present the same pane token.
            var wrongClaim = try await TimedGrantTestConnection(fixture)
            defer { wrongClaim.connection.close() }
            let rejected = try await wrongClaim.call(
                authorityRequest(
                    "auth.claimLocalSession", id: 1,
                    IPCClaimLocalSessionParams(
                        claim: scenario.sessionB, paneToken: paneToken, sessionToken: sessionToken)))
            #expect(rejected.error?.code == -32_001)
            #expect(rejected.error?.message == "unauthenticated")

            var sibling = try await TimedGrantTestConnection(fixture)
            defer { sibling.connection.close() }
            try await sibling.claim(scenario.sessionB, paneToken: paneToken)
            let siblingSend = try terminalSend(scenario.targetPaneId, id: 2)
            try await sibling.denyGuarded(siblingSend, workspaceId: scenario.workspaceId, on: fixture)
            try await sibling.denyGuarded(
                terminalSnapshot(scenario.targetPaneId, id: 3), workspaceId: scenario.workspaceId, on: fixture)
            try await followup.denyGuarded(
                terminalSnapshot(scenario.foreignPaneId, id: 3), workspaceId: scenario.foreignWorkspaceId, on: fixture)
            try await followup.denyGuarded(
                terminalSend(scenario.foreignPaneId, id: 4), workspaceId: scenario.foreignWorkspaceId, on: fixture)
            #expect(scenario.runtimePort.recordedCalls == allowedCalls)
        }
    }

    @Test("A whole-app grant cannot authorize refused methods", arguments: [false, true])
    func timedWholeAppGrantStillRefusesDiagnosticAndOwnPaneClose(hasInheritedPane: Bool) async throws {
        let scenario = TimedGrantSocketScenario()
        try await withLiveServer(makeFixture: scenario.makeServer) { fixture in
            try fixture.server.start()
            let paneToken = try scenario.inheritedPaneToken(on: fixture, enabled: hasInheritedPane)
            let sessionToken = try await scenario.mintWholeAppGrant(on: fixture, paneToken: paneToken)

            var granted = try await TimedGrantTestConnection(fixture)
            defer { granted.connection.close() }
            try await granted.claim(scenario.sessionA, paneToken: paneToken, sessionToken: sessionToken)
            let allowed = try await granted.call(terminalSnapshot(scenario.foreignPaneId, id: 2))
            #expect(
                try decodeResponseResult(IPCTerminalSnapshotResult.self, from: allowed).paneId == scenario.foreignPaneId
            )

            let windowId = UUIDv7.generate()
            try await granted.expectRefusal(
                authorityRequest("window.render", id: 3, IPCWindowRenderParams(workspaceWindowId: windowId)))
            try await granted.expectRefusal(
                authorityRequest(
                    "window.resize", id: 4,
                    IPCWindowResizeParams(
                        workspaceWindowId: windowId, contentWidth: 600, contentHeight: 500,
                        correlationId: UUIDv7.generate())))
            if hasInheritedPane {
                try await granted.expectRefusal(
                    authorityRequest(
                        "pane.close", id: 5,
                        IPCPaneCloseParams(handle: scenario.originPaneId.uuidString, correlationId: UUIDv7.generate())))
            }
            #expect(scenario.runtimePort.recordedCalls == [.snapshot(scenario.foreignPaneId)])
        }
    }
}

private struct TimedGrantSocketScenario {
    var approvalClock: TestPushClock?
    let workspaceId = UUIDv7.generate()
    let foreignWorkspaceId = UUIDv7.generate()
    let originPaneId = UUIDv7.generate()
    let targetPaneId = UUIDv7.generate()
    let foreignPaneId = UUIDv7.generate()
    let sessionA = IPCSessionClaim(provider: "codex", sessionId: "grant-session-a")
    let sessionB = IPCSessionClaim(provider: "codex", sessionId: "grant-session-b")
    let runtimePort = TimedGrantTestRuntimePort()

    func makeServer() throws -> LiveServerFixture {
        let panes = [
            makePaneSummary(id: originPaneId, ordinal: 1),
            makePaneSummary(id: targetPaneId, ordinal: 2),
            makePaneSummary(id: foreignPaneId, ordinal: 3),
        ]
        let workspacesByPaneId = [
            originPaneId: workspaceId, targetPaneId: workspaceId, foreignPaneId: foreignWorkspaceId,
        ]
        return try LiveServerFixture(
            channel: .debug, panes: panes, workspaceId: workspaceId,
            queryPort: FakeQueryPort(panes: panes, workspaceIdsByPaneId: workspacesByPaneId), runtimePort: runtimePort,
            actionControlPort: TimedGrantTestRestorePort(workspacesByPaneId: workspacesByPaneId),
            actionApprovalClock: approvalClock)
    }

    func inheritedPaneToken(on fixture: LiveServerFixture, enabled: Bool) throws -> String? {
        guard enabled else { return nil }
        return try fixture.issueTestCredential(
            for: .pane(paneId: originPaneId, credentialRecordId: UUIDv7.generate(), status: .registered)
        ).rawValue
    }

    func mintWorkspaceGrant(on fixture: LiveServerFixture, paneToken: String?) async throws -> String {
        var client = try await TimedGrantTestConnection(fixture)
        defer { client.connection.close() }
        try await client.claim(sessionA, paneToken: paneToken)
        if paneToken != nil {
            let ownPane = try await client.call(terminalSnapshot(originPaneId, id: 2))
            #expect(try decodeResponseResult(IPCTerminalSnapshotResult.self, from: ownPane).paneId == originPaneId)
        }

        let correlationId = UUIDv7.generate()
        let request = try terminalSend(targetPaneId, id: 3, correlationId: correlationId)
        let pending = try await client.beginGuarded(request, workspaceId: workspaceId)
        #expect(pending.correlationId == correlationId)
        #expect(!runtimePort.recordedCalls.contains(.send(targetPaneId)))
        let decision = IPCApprovalDecision.allowForWindow(durationSeconds: 300, scope: .workspace(workspaceId))
        try #require(
            try await fixture.server.resolveActionApproval(requestId: pending.requestId, decision: decision) == decision
        )
        let reply = try await client.receiveReply(to: request)
        let receipt = try decodeResponseResult(IPCTerminalSendInputResult.self, from: reply)
        #expect(receipt.paneId == targetPaneId)
        #expect(receipt.disposition == .accepted)
        #expect(receipt.correlationId == correlationId)
        let sessionToken: String?
        if case .object(let fields)? = reply.result, case .string(let token)? = fields["grantedSessionToken"] {
            sessionToken = token
        } else {
            sessionToken = nil
        }
        return try #require(sessionToken, "Workspace approval must return a reusable session credential")
    }

    func mintWholeAppGrant(on fixture: LiveServerFixture, paneToken: String?) async throws -> String {
        var client = try await TimedGrantTestConnection(fixture)
        defer { client.connection.close() }
        try await client.claim(sessionA, paneToken: paneToken)

        let correlationId = UUIDv7.generate()
        let steps = try [targetPaneId, foreignPaneId].enumerated().map { index, paneId in
            let restore = IPCPaneRestoreParams(
                paneIds: [paneId], allowLiveDaemonStop: false, correlationId: UUIDv7.generate())
            return IPCActionBatchStep(
                stepIndex: index + 1, method: "pane.restore", parametersJSON: try JSONEncoder().encode(restore))
        }
        let request = try authorityRequest(
            "actions.run", id: 2, IPCActionBatchParams(correlationId: correlationId, steps: steps))
        let pending = try await client.beginGuarded(request, workspaceId: workspaceId)
        #expect(pending.correlationId == correlationId)
        let decision = IPCApprovalDecision.allowForWindow(durationSeconds: 300, scope: .app)
        try #require(
            try await fixture.server.resolveActionApproval(requestId: pending.requestId, decision: decision) == decision
        )
        let reply = try await client.receiveReply(to: request)
        let receipt = try decodeResponseResult(IPCActionBatchReceipt.self, from: reply)
        #expect(receipt.requestId == pending.requestId)
        #expect(receipt.correlationId == correlationId)
        #expect(receipt.entries == [.alreadyHealthy(paneId: targetPaneId), .alreadyHealthy(paneId: foreignPaneId)])
        return try #require(receipt.grantedSessionToken)
    }
}

private struct TimedGrantTestConnection {
    let connection: UnixSocketConnection
    private var reader = TestFrameReader()

    init(_ fixture: LiveServerFixture) async throws {
        connection = try await connectWithoutBlockingCooperativePool(socketPath: fixture.paths.socketURL.path)
    }

    mutating func claim(_ claim: IPCSessionClaim, paneToken: String?, sessionToken: String? = nil) async throws {
        let reply = try await call(
            authorityRequest(
                "auth.claimLocalSession", id: 1,
                IPCClaimLocalSessionParams(claim: claim, paneToken: paneToken, sessionToken: sessionToken)))
        let status = try decodeResponseResult(IPCAuthStatusResult.self, from: reply)
        try #require(status != .unauthenticated)
    }

    mutating func call(_ request: JSONRPCClientRequest) async throws -> JSONRPCResponseMessage {
        try await sendRequestWithoutBlockingCooperativePool(connection: connection, request: request)
        return try await receiveReply(to: request)
    }

    mutating func receiveReply(to request: JSONRPCClientRequest) async throws -> JSONRPCResponseMessage {
        // Decode the first frame as the final reply. An unexpected progress event fails immediately.
        let reply = try await reader.receiveResponseWithoutBlockingMainActor(connection: connection)
        try #require(reply.id == request.id)
        return reply
    }

    mutating func beginGuarded(_ request: JSONRPCClientRequest, workspaceId: UUID) async throws
        -> IPCActionApprovalPending
    {
        try await sendRequestWithoutBlockingCooperativePool(connection: connection, request: request)
        // A premature final reply or transport EOF fails this same read.
        let pending = try await reader.receiveApprovalProgress(connection: connection)
        try #require(pending.workspaceId == workspaceId)
        return pending
    }

    mutating func denyGuarded(_ request: JSONRPCClientRequest, workspaceId: UUID, on fixture: LiveServerFixture)
        async throws
    {
        let pending = try await beginGuarded(request, workspaceId: workspaceId)
        let decision = IPCApprovalDecision.deny(reason: nil)
        try #require(
            try await fixture.server.resolveActionApproval(requestId: pending.requestId, decision: decision) == decision
        )
        let reply = try await receiveReply(to: request)
        #expect(reply.error?.code == -32_013)
        #expect(reply.error?.data == .object(["reason": .string("approvalDenied")]))
    }

    mutating func expectRefusal(_ request: JSONRPCClientRequest) async throws {
        let reply = try await call(request)
        #expect(reply.error?.code == -32_012)
        #expect(reply.error?.data == .object(["reason": .string("refusedForAgent"), "name": .string(request.method)]))
    }
}

private func authorityRequest(
    _ method: String, id: Int, _ parameters: some Encodable
) throws -> JSONRPCClientRequest {
    try JSONRPCClientRequest(id: .number(id), method: method, params: JSONRPCCodec.encodeJSONValue(parameters))
}

private func terminalSnapshot(_ paneId: UUID, id: Int) throws -> JSONRPCClientRequest {
    try JSONRPCClientRequest(
        id: .number(id), method: "terminal.snapshot", params: .object(["handle": .string(paneId.uuidString)]))
}

private func terminalSend(
    _ paneId: UUID, id: Int, correlationId: UUID = UUIDv7.generate()
) throws -> JSONRPCClientRequest {
    try authorityRequest(
        "terminal.send", id: id,
        IPCTerminalSendParams(handle: paneId.uuidString, input: "grant test\n", correlationId: correlationId))
}

private final class TimedGrantTestRuntimePort: AppIPCRuntimePort {
    enum Call: Equatable, Sendable {
        case send(UUID)
        case snapshot(UUID)
    }

    private nonisolated let calls = Mutex<[Call]>([])
    nonisolated init() {}
    nonisolated var recordedCalls: [Call] { calls.withLock { $0 } }

    func terminalStatus(_ handle: IPCHandle, ownPaneAssertion: AppIPCOwnPaneAssertion?) throws
        -> IPCTerminalStatusResult
    {
        try runtime(for: handle).terminalStatus(handle, ownPaneAssertion: ownPaneAssertion)
    }

    func terminalSnapshot(
        _ handle: IPCHandle, ownPaneAssertion: AppIPCOwnPaneAssertion?
    ) throws -> IPCTerminalSnapshotResult {
        let result = try runtime(for: handle).terminalSnapshot(handle, ownPaneAssertion: ownPaneAssertion)
        calls.withLock { $0.append(.snapshot(result.paneId)) }
        return result
    }

    func sendTerminalInput(
        to handle: IPCHandle, input: String, correlationId: UUID?, ownPaneAssertion: AppIPCOwnPaneAssertion?
    ) async throws -> IPCTerminalSendInputResult {
        let result = try await runtime(for: handle).sendTerminalInput(
            to: handle, input: input, correlationId: correlationId, ownPaneAssertion: ownPaneAssertion)
        calls.withLock { $0.append(.send(result.paneId)) }
        return result
    }

    func waitForTerminal(
        _ handle: IPCHandle, condition: IPCTerminalWaitCondition, timeout: Duration, afterSequence: UInt64?,
        ownPaneAssertion: AppIPCOwnPaneAssertion?
    ) async throws -> IPCTerminalWaitResult {
        throw AppIPCRuntimeError(reason: .timeout)
    }

    private func runtime(for handle: IPCHandle) throws -> FakeRuntimePort {
        guard case .canonicalUUID(let paneId) = handle.reference else {
            throw AppIPCRuntimeError(reason: .targetNotFound)
        }
        return FakeRuntimePort(successfulPaneId: paneId)
    }
}

private struct TimedGrantTestRestorePort: AppIPCActionControlPort {
    let workspacesByPaneId: [UUID: UUID]

    func preparePaneStart(_: IPCPaneStartParams) async -> IPCPreparedPaneStart {
        IPCPreparedPaneStart(targets: []) { .refused(reason: .targetNotFound) }
    }

    func preparePaneRestore(_ parameters: IPCPaneRestoreParams) async -> IPCPreparedAction {
        let targets = parameters.paneIds.compactMap { paneId in
            workspacesByPaneId[paneId].map {
                IPCReviewedActionTarget(
                    workspaceId: $0, targetId: paneId,
                    preview: .init(method: "pane.restore", destination: paneId.uuidString, summary: "Restore terminal"))
            }
        }
        return IPCPreparedAction(targets: targets) { parameters.paneIds.map { .alreadyHealthy(paneId: $0) } }
    }
}
