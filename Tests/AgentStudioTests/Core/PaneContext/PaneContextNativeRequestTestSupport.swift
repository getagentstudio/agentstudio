import AgentStudioInfrastructure
import AgentStudioTestHarness
import AgentStudioTestSupport
import Foundation
import GRDB
import Testing

@testable import AgentStudioCore

/// The fixture's real SQLite access plus two seams native request tests need: holding a read after it has
/// executed (so a mutation can commit between a waiter's read and its wait) and failing every later write.
actor NativeRequestTestSQLiteAccess: PaneContextSQLiteAccess {
    private let base: HeldPaneContextSQLiteAccess
    private var afterNextRead: HeldStep<Void>?
    private var failsWrites = false

    init(base: HeldPaneContextSQLiteAccess) {
        self.base = base
    }

    func read<Output: Sendable>(_ operation: @Sendable (Database) throws -> Output) async throws -> Output {
        let after = afterNextRead
        afterNextRead = nil
        let output = try await base.read(operation)
        try await after?.arrive(())
        return output
    }

    func write<Output: Sendable>(_ operation: @Sendable (Database) throws -> Output) async throws -> Output {
        if failsWrites { throw NativeRequestInjectedWriteFailure() }
        return try await base.write(operation)
    }

    func holdAfterNextRead(_ step: HeldStep<Void>) {
        afterNextRead = step
    }

    func failWrites() {
        failsWrites = true
    }
}

struct NativeRequestInjectedWriteFailure: Error {}

func makeNativeRequestService(_ fixture: PaneContextServiceFixture, access: NativeRequestTestSQLiteAccess)
    -> PaneContextService
{
    PaneContextService(
        sqliteAccess: access,
        clock: fixture.clock,
        wallNow: { [time = fixture.time] in time.now },
        membership: fixture.membership,
        currentBindingGeneration: { paneId, database in
            let value = try String.fetchOne(
                database, sql: "SELECT generation FROM test_pane_context_binding WHERE pane_id = ?",
                arguments: [paneId.uuidString])
            return value.flatMap(UUID.init(uuidString:))
        })
}

func withNativeRequestService<Output: Sendable>(
    _ operation:
        @Sendable (PaneContextServiceFixture, PaneContextService, NativeRequestTestSQLiteAccess)
        async throws -> Output
) async throws -> Output {
    let fixture = try await PaneContextServiceFixture.make()
    let access = NativeRequestTestSQLiteAccess(base: fixture.sqliteAccess)
    let service = makeNativeRequestService(fixture, access: access)
    do {
        let output = try await operation(fixture, service, access)
        await service.stop()
        try await fixture.removeFiles()
        return output
    } catch {
        await service.stop()
        try? await fixture.removeFiles()
        throw error
    }
}

/// Starts `operation`, waits until its next read has executed and is held, runs `whileHeld`, then lets
/// the read return. The operation retires the step when it ends, so a run that never reaches the read
/// ends the wait instead of hanging it.
func withHeldNativeRead<Output: Sendable>(
    access: NativeRequestTestSQLiteAccess, name: String,
    operation: @escaping @Sendable () async -> Output,
    whileHeld: @Sendable (Task<Output, Never>) async throws -> Void
) async throws -> Output {
    let held = HeldStep<Void>(name, cancellation: .holdThroughCancellation)
    await access.holdAfterNextRead(held)
    let task = Task {
        let output = await operation()
        held.retire()
        return output
    }
    do {
        try await held.firstArrival()
        try await whileHeld(task)
        held.release()
        return await task.value
    } catch {
        held.retire()
        task.cancel()
        _ = await task.value
        throw error
    }
}

let nativeTestProvider = "codex"

func nativeKey(
    _ connectionId: UUID, conversation: String = "conversation-1", request: NativeRequestIdentifier = .integer(1),
    provider: String = nativeTestProvider
) -> NativeRequestKey {
    NativeRequestKey(connectionId: connectionId, provider: provider, conversationId: conversation, requestId: request)
}

func nativeDraft(
    _ key: NativeRequestKey, body: String = "Allow the edit?", reason: AskReason = .approval,
    form: AskForm = .approval, association: NativeRequestPaneAssociation? = nil
) -> NativeRequestDraft {
    NativeRequestDraft(key: key, body: body, reason: reason, form: form, paneAssociation: association)
}

func beginNativeConnection(_ service: PaneContextService, provider: String = nativeTestProvider) async throws -> UUID {
    let connectionId = UUIDv7.generate()
    let result = await service.beginNativeRequestConnection(connectionId: connectionId, provider: provider)
    try #require(result == .active, "beginNativeRequestConnection must activate a new lease, got \(result)")
    return connectionId
}

func requireNativeCreated(_ result: NativeRequestMutationResult) throws -> NativeRequestRecord {
    let record: NativeRequestRecord?
    if case .created(let value) = result { record = value } else { record = nil }
    return try #require(record, "openNativeRequest must create a record, got \(result)")
}

func openNativeCreated(_ service: PaneContextService, _ draft: NativeRequestDraft) async throws
    -> NativeRequestRecord
{
    try requireNativeCreated(await service.openNativeRequest(draft))
}

func requireNativeSnapshot(_ outcome: NativeRequestSnapshotOutcome) throws -> NativeRequestsSnapshot {
    let snapshot: NativeRequestsSnapshot?
    if case .available(let value) = outcome { snapshot = value } else { snapshot = nil }
    return try #require(snapshot, "native snapshot read must be available, got \(outcome)")
}

func nativePending(_ service: PaneContextService) async throws -> [NativeRequestRecord] {
    try requireNativeSnapshot(await service.nativeRequestsSnapshot()).pending
}

func nativePending(_ service: PaneContextService, paneId: PaneId) async throws -> [NativeRequestRecord] {
    try requireNativeSnapshot(await service.nativeRequests(for: paneId)).pending
}

/// Reads every remaining stream element; the stream must already be finished by its owner.
func collectNativeSnapshots(_ stream: AsyncStream<NativeRequestSnapshotOutcome>) async
    -> [NativeRequestSnapshotOutcome]
{
    var observed: [NativeRequestSnapshotOutcome] = []
    for await outcome in stream { observed.append(outcome) }
    return observed
}

extension NativeRequestRecord {
    func with(state: NativeRequestState) -> NativeRequestRecord {
        NativeRequestRecord(
            id: id, key: key, body: body, reason: reason, form: form, paneAssociation: paneAssociation, state: state,
            createdAt: createdAt)
    }
}
