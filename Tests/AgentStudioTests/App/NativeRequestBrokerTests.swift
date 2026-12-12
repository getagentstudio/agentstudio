import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestHarness
import AgentStudioTestSupport
import Darwin
import Foundation
import GRDB
import Testing

@testable import AgentStudio

@Suite("Native callback delivery beside the provider")
struct NativeRequestBrokerTests {
    enum Winner: CaseIterable, Sendable { case app, native, cancellation }

    @Test(
        "a callback has one scoped answer or hands back when native completion or cancellation wins",
        arguments: Winner.allCases)
    func callbackOrdering(winner: Winner) async throws {
        let database = try CallbackDatabase()
        let clock = TestPushClock()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let service = PaneContextService(
            sqliteAccess: database, clock: clock, wallNow: { now },
            membership: NoNativePanes(), currentBindingGeneration: { _, _ in nil })
        let process = try #require(DarwinProcessChainFactsReader().bsdInfo(of: getpid()))
        let broker = NativeRequestBroker(
            service: service, processes: CallbackProcesses(process: process.incarnation),
            clock: clock, wallNow: { now })
        let principal = callbackPrincipal()
        let request = callbackRequest(deadline: now.addingTimeInterval(60))
        _ = try await broker.report(callbackEvent(.question), principal: principal, peer: nil)
        // The SQL commit is held before its reply. Every wait retires when its producing task ends.
        let held = HeldStep<Void>(
            "native request committed before callback attaches", cancellation: .holdThroughCancellation)
        await database.holdOpen(held)
        let task = Task {
            defer { held.retire() }
            return try await broker.ask(request, principal: principal, peer: nil, connectionEndCause: { .eof })
        }
        do {
            try await held.firstArrival()
            guard case .available(let snapshot) = await service.nativeRequestsSnapshot() else {
                throw CallbackFailure.missingRequest
            }
            let record = try #require(snapshot.pending.first)
            #expect(record.paneAssociation == nil, "A real callback must remain globally answerable without a pane")
            switch winner {
            case .app:
                _ = await service.submitNativeRequestAnswer(id: record.id, value: .text("Beta"))
            case .native:
                // Native completion is keyed by its tool ID even when updatedInput changes the signature.
                _ = try await broker.report(
                    callbackEvent(.toolCompleted, signature: "updated-input"),
                    principal: principal, peer: nil)
            case .cancellation: task.cancel()
            }
            held.release()
            let outcome = try await task.value
            switch winner {
            case .app:
                #expect(outcome == .answered(value: .text(value: "Beta")))
                _ = try await broker.report(callbackEvent(.toolCompleted), principal: principal, peer: nil)
            case .native: #expect(outcome == .withdrawn)
            case .cancellation: #expect(outcome == .handedBack)
            }
            guard case .available(let settled) = await service.nativeRequestsSnapshot() else {
                throw CallbackFailure.missingRequest
            }
            #expect(settled.pending.isEmpty)
            await broker.stop()
            #expect(clock.pendingSleepCount == 0)
            await service.stop()
            try await database.close()
        } catch {
            held.retire()
            task.cancel()
            _ = try? await task.value
            await broker.stop()
            await service.stop()
            try? await database.close()
            throw error
        }
    }

    @Test("completed tool and turn tombstones refuse delayed pre-tool facts and callback opens")
    func delayedFactsStayClosed() async throws {
        let database = try CallbackDatabase()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let service = PaneContextService(
            sqliteAccess: database, clock: TestPushClock(), wallNow: { now },
            membership: NoNativePanes(), currentBindingGeneration: { _, _ in nil })
        let process = try #require(DarwinProcessChainFactsReader().bsdInfo(of: getpid()))
        let broker = NativeRequestBroker(
            service: service, processes: CallbackProcesses(process: process.incarnation),
            wallNow: { now })
        do {
            let principal = callbackPrincipal()
            _ = try await broker.report(callbackEvent(.toolCompleted), principal: principal, peer: nil)
            _ = try await broker.report(callbackEvent(.question), principal: principal, peer: nil)
            let outcome = try await broker.ask(
                callbackRequest(deadline: now.addingTimeInterval(60)),
                principal: principal, peer: nil, connectionEndCause: { .eof })
            #expect(outcome == .handedBack)
            _ = try await broker.report(callbackEvent(.turnDone), principal: principal, peer: nil)
            let late = try await broker.report(callbackEvent(.question), principal: principal, peer: nil)
            #expect(late.disposition == .ignored)
            await broker.stop()
            await service.stop()
            try await database.close()
        } catch {
            await broker.stop()
            await service.stop()
            try? await database.close()
            throw error
        }
    }

    @Test("a Codex session end never starts, attaches, or resumes a native connection")
    func codexSessionEndOpensNoConnection() async throws {
        let database = try CallbackDatabase()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let service = PaneContextService(
            sqliteAccess: database, clock: TestPushClock(), wallNow: { now },
            membership: NoNativePanes(), currentBindingGeneration: { _, _ in nil })
        let process = try #require(DarwinProcessChainFactsReader().bsdInfo(of: getpid()))
        let broker = NativeRequestBroker(
            service: service, processes: CallbackProcesses(process: process.incarnation), wallNow: { now })
        do {
            // The reported endpoint is admissible, so the report reaches the Codex connection branch.
            let path = "/agentstudio-absent-codex-home/app-server-control/app-server-control.sock"
            #expect(NativeRequestBroker.codexSocketPath(observed: nil, reported: path) == path)
            let result = try await broker.report(
                codexEvent(.sessionEnd, socketPath: path), principal: codexPrincipal(), peer: nil)
            #expect(result.disposition == .accepted)
            #expect(await broker.codex.isEmpty, "Session end must not create a connection to end")
            await broker.stop()
            await service.stop()
            try await database.close()
        } catch {
            await broker.stop()
            await service.stop()
            try? await database.close()
            throw error
        }
    }
}

private func codexPrincipal() -> IPCPrincipal {
    .init(
        principalId: UUIDv7.generate(), runtimeId: UUIDv7.generate(), accessMode: .agentStudioOnly,
        kind: .sameUIDLocal, approvalAuthority: .noApprovalAuthority,
        sessionClaim: .init(provider: "codex", sessionId: "codex-thread"), sessionGrant: nil)
}
private func codexEvent(_ name: IPCSessionEventName, socketPath: String) -> IPCNativeSessionEventParams {
    .init(
        provider: .init(identifier: "codex", version: "fixture", mode: "cli"),
        event: .init(
            name: name, conversationId: "codex-thread", turnId: nil, requestId: nil, toolId: nil,
            subagentId: nil, occurrenceId: UUIDv7.generate(), providerFields: IPCSessionProviderEventFields()),
        toolSignature: nil, codexSocketPath: socketPath, correlationId: UUIDv7.generate())
}

private enum CallbackFailure: Error { case missingRequest }
private struct NoNativePanes: PaneContextMembershipReading {
    func sources(for _: PaneId) -> [PaneId]? { nil }
}
private struct CallbackProcesses: ProcessChainReading {
    let process: ZmxProcessIncarnation
    func observe(peer _: ProcessChainPeer?, provider _: String) -> ProcessChainObservation { .unknown(.peerUnbound) }
    func nativeProviderOrigin(peer _: ProcessChainPeer?, provider _: String) -> NativeProviderProcessOrigin? {
        .init(process: process, endpoint: nil)
    }
}
private func callbackPrincipal() -> IPCPrincipal {
    .init(
        principalId: UUIDv7.generate(), runtimeId: UUIDv7.generate(), accessMode: .agentStudioOnly,
        kind: .sameUIDLocal, approvalAuthority: .noApprovalAuthority,
        sessionClaim: .init(provider: "claude-code", sessionId: "native-conversation"), sessionGrant: nil)
}
private func callbackRequest(deadline: Date) -> IPCNativeRequestAskParams {
    .init(
        requestId: UUIDv7.generate(), provider: .init(identifier: "claude-code", version: "fixture", mode: "cli"),
        conversationId: "native-conversation", turnId: "native-turn", toolId: nil,
        toolSignature: "native-signature", toolName: "AskUserQuestion", body: "Alpha or Beta?", reason: .question,
        form: .freeText(placeholder: nil), deadline: deadline, correlationId: UUIDv7.generate())
}
private func callbackEvent(_ name: IPCSessionEventName, signature: String = "native-signature")
    -> IPCNativeSessionEventParams
{
    var fields = IPCSessionProviderEventFields()
    fields.toolName = "AskUserQuestion"
    return .init(
        provider: .init(identifier: "claude-code", version: "fixture", mode: "cli"),
        event: .init(
            name: name, conversationId: "native-conversation", turnId: "native-turn", requestId: nil,
            toolId: "native-tool", subagentId: nil, occurrenceId: UUIDv7.generate(), providerFields: fields),
        toolSignature: signature, correlationId: UUIDv7.generate())
}

private actor CallbackDatabase: PaneContextSQLiteAccess {
    let queue: DatabaseQueue
    private var held: HeldStep<Void>?
    init() throws {
        queue = try SQLiteDatabaseFactory.makeInMemoryQueue()
        try WorkspaceLocalMigrations.migrate(queue)
    }
    func holdOpen(_ step: HeldStep<Void>) { held = step }
    func read<Output: Sendable>(_ operation: @Sendable (Database) throws -> Output) async throws -> Output {
        try await queue.read(operation)
    }
    func write<Output: Sendable>(_ operation: @Sendable (Database) throws -> Output) async throws -> Output {
        let output = try await queue.write(operation)
        if let step = held,
            try await queue.read({ try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM native_request") ?? 0 }) > 0
        {
            held = nil
            try await step.arrive(())
        }
        return output
    }
    func close() throws { try queue.close() }
}
