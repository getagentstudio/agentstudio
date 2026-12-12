import AgentStudioInfrastructure
import Foundation
import GRDB
import Synchronization

struct PaneContextRetirementMailbox: Sendable {
    var accepting = true
    var pending = Set<PaneId>()
    var retired = Set<PaneId>()
    var drain: Task<Void, Never>?
}

final class PaneContextRetirementMailboxBox: Sendable {
    let state = Mutex(PaneContextRetirementMailbox())
}

struct PaneContextStartupCommit: Sendable {
    let settlements: [(PaneContextMessageKey, PaneContextSettlementCommit)]
    let reconciledReceiptSources: Set<PaneId>
}

private enum PaneContextMessageActionAdmission: Sendable {
    case notFound
    case sourceRetired
    case admitted
}

/// Messages and current values share one application-local transaction boundary.
package actor PaneContextService: PaneContextDetailReading, PaneContextPersonActing, PaneContextInvalidationReading {
    let sqliteAccess: any PaneContextSQLiteAccess
    let clock: any Clock<Duration> & Sendable
    let wallNow: @Sendable () -> Date
    let membership: any PaneContextMembershipReading
    let currentBindingGeneration: @Sendable (PaneId, Database) throws -> UUID?
    let sessionSummary: @Sendable (PaneId) async throws -> SessionSummary?
    let openAskSink: @Sendable (PaneContextOpenAskUpdate) async -> Void
    let actionRunner: @Sendable (MessageActionContext) async -> MessageActionResult
    nonisolated let presentationLane: PaneContextPublicationLane?
    let ownsPresentationLane: Bool

    nonisolated let retirementMailbox = PaneContextRetirementMailboxBox()
    nonisolated let retirementWake: AsyncStream<Void>.Continuation
    var retirementCommit: Task<Void, Error>?
    var retirementCommitGeneration: UInt64 = 0
    var opening: Task<PaneContextStartupCommit, Error>?
    var openingToken: UUID?
    var didOpen = false
    var isStopping = false
    var deadlineScheduler: RepositoryRetentionScheduler?
    var deadlineRefreshGeneration: UInt64 = 0
    var waiters: [PaneContextMessageKey: [UUID: AsyncStream<AskOutcome>.Continuation]] = [:]
    // Runtime-only commit invalidation generations; never storage or display revisions.
    var invalidationGenerationBySource: [PaneId: UInt64] = [:]
    var invalidationSubscribers: [UUID: PaneContextInvalidationSubscriber] = [:]
    var detailVersions: [PaneId: (version: PaneContextDetailVersion, revision: PaneContextRevision)] = [:]
    var membershipDrain: Task<Void, Never>?
    var membershipReconcile: Task<Void, Never>?
    var nativeDecisionWaiters: [AgentMessageId: [UUID: PaneContextNativeDecisionWaiter]] = [:]
    var nativeSnapshotSubscribers: [UUID: PaneContextNativeSnapshotDelivery] = [:]
    var nativePublishedRecords: [NativeRequestRecord] = []
    var nativePublishedRevision: UInt64?
    nonisolated let nativeLeaseAdmission = PaneContextNativeLeaseAdmission()
    /// Includes in-flight lease starts, so stop settles a start that committed before its reply resumed.
    var hasActivatedNativeLease = false

    package init(
        sqliteAccess: any PaneContextSQLiteAccess,
        clock: any Clock<Duration> & Sendable,
        wallNow: @escaping @Sendable () -> Date,
        membership: any PaneContextMembershipReading,
        currentBindingGeneration: @escaping @Sendable (PaneId, Database) throws -> UUID?,
        sessionSummary: @escaping @Sendable (PaneId) async throws -> SessionSummary? = { _ in nil },
        openAskSink: @escaping @Sendable (PaneContextOpenAskUpdate) async -> Void = { _ in },
        presentationLane: PaneContextPublicationLane? = nil,
        ownsPresentationLane: Bool = true,
        actionRunner: @escaping @Sendable (MessageActionContext) async -> MessageActionResult = { _ in
            .unavailable(.databaseUnavailable)
        }
    ) {
        self.sqliteAccess = sqliteAccess
        self.clock = clock
        self.wallNow = wallNow
        self.membership = membership
        self.currentBindingGeneration = currentBindingGeneration
        self.sessionSummary = sessionSummary
        self.openAskSink = openAskSink
        self.actionRunner = actionRunner
        self.presentationLane = presentationLane
        self.ownsPresentationLane = ownsPresentationLane
        let wake = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        retirementWake = wake.continuation
        let retirementMailbox = self.retirementMailbox
        retirementMailbox.state.withLock { mailbox in
            mailbox.drain = Task { [weak self, retirementStream = wake.stream] in
                for await _ in retirementStream {
                    guard !Task.isCancelled, let self else { return }
                    do { try await self.ensureOpen() } catch {
                        // Keep pending retirements for the next demand or shutdown.
                    }
                }
            }
        }
    }

    func ensureOpen() async throws {
        guard !isStopping else { throw PaneContextStorageFailure.decode("serviceStopped") }
        if opening == nil {
            let sqliteAccess = self.sqliteAccess
            let wallNow = self.wallNow
            let binding = currentBindingGeneration
            openingToken = UUIDv7.generate()
            opening = Task {
                try await sqliteAccess.write { database in
                    let now = wallNow()
                    let rows = try Row.fetchAll(
                        database,
                        sql:
                            "SELECT pane_id, message_id FROM pane_request WHERE state = 'open' AND waiting = 'blocking'"
                    )
                    let settlements = try rows.map { row in
                        let key = PaneContextMessageKey(
                            paneId: PaneId(existingUUID: try PaneContextStorage.uuid(row, "pane_id")),
                            messageId: AgentMessageId(existingUUID: try PaneContextStorage.uuid(row, "message_id"))
                        )
                        return (
                            key,
                            try PaneContextAskSettlement.commit(
                                database, paneId: key.paneId, id: key.messageId, cause: .appStopping, now: now,
                                currentBindingGeneration: binding)
                        )
                    }
                    let reconciledReceiptSources = try Self.reconcilePendingAnswerReceipts(
                        database, currentBindingGeneration: binding)
                    // A native transport cannot outlive the previous owner: retire its leases and requests.
                    _ = try PaneContextNativeRequestTransactions.retireAll(database, now: now)
                    return PaneContextStartupCommit(
                        settlements: settlements, reconciledReceiptSources: reconciledReceiptSources)
                }
            }
        }
        guard let opening else { return }
        let token = openingToken
        let startup: PaneContextStartupCommit
        do { startup = try await opening.value } catch {
            if token == openingToken {
                self.opening = nil
                openingToken = nil
            }
            throw error
        }
        guard !didOpen else {
            try await drainRetirements()
            return
        }
        didOpen = true
        let settledSources = Set(
            startup.settlements.compactMap { key, commit in
                if case .settled = commit.result { return key.paneId }
                return nil
            })
        recordInvalidations(settledSources.union(startup.reconciledReceiptSources))
        for (key, commit) in startup.settlements { await acceptSettlement(commit, key: key) }
        try await drainRetirements()
        await refreshDeadline()
        await startPresentation()
    }

    /// A binding end can commit before its receipt callback runs. Reconcile in the
    /// startup writer transaction against the Sessions owner's exact current binding.
    private static func reconcilePendingAnswerReceipts(
        _ database: Database, currentBindingGeneration: @Sendable (PaneId, Database) throws -> UUID?
    ) throws -> Set<PaneId> {
        let pendingBindings = try Row.fetchAll(
            database,
            sql: """
                SELECT DISTINCT pane_id, sender_binding_generation FROM pane_request
                WHERE state = 'answered' AND receipt = 'notYetConfirmed'
                """)
        var affectedSources = Set<PaneId>()
        for row in pendingBindings {
            let paneId = PaneId(existingUUID: try PaneContextStorage.uuid(row, "pane_id"))
            let generation = try PaneContextStorage.uuid(row, "sender_binding_generation")
            guard try currentBindingGeneration(paneId, database) != generation else { continue }
            try database.execute(
                sql: """
                    UPDATE pane_request SET receipt = 'unconfirmed'
                    WHERE pane_id = ? AND sender_binding_generation = ?
                        AND state = 'answered' AND receipt = 'notYetConfirmed'
                    """,
                arguments: [paneId.uuidString, generation.uuidString])
            if database.changesCount > 0 { affectedSources.insert(paneId) }
        }
        for source in affectedSources { try PaneContextStorage.bumpRevision(database, paneId: source) }
        return affectedSources
    }

    func isPendingRetirement(_ paneId: PaneId) -> Bool {
        retirementMailbox.state.withLock { $0.retired.contains(paneId) }
    }

    func scopeAdmission() -> @Sendable (PaneId, Database) throws -> Bool {
        let membership = self.membership
        let mailbox = retirementMailbox
        return { paneId, database in
            guard membership.sources(for: paneId) != nil, !mailbox.state.withLock({ $0.retired.contains(paneId) })
            else { return false }
            return try !PaneContextStorage.isRetired(database, paneId: paneId)
        }
    }

    func acceptSettlement(_ commit: PaneContextSettlementCommit, key: PaneContextMessageKey) async {
        if let outcome = commit.outcome, let continuations = waiters.removeValue(forKey: key) {
            for continuation in continuations.values {
                continuation.yield(outcome)
                continuation.finish()
            }
        }
        if let update = commit.openAsks { await openAskSink(update) }
    }

    func storageFailure(_ error: any Error, writing: Bool = false) -> StorageFailureSummary {
        if let failure = error as? PaneContextStorageFailure {
            switch failure {
            case .decode(let field): return .decodeFailed(field)
            }
        }
        return writing ? .commitFailed : .databaseUnavailable
    }

    package func openAskSummaries() async throws -> [PaneContextOpenAskUpdate] {
        try await ensureOpen()
        return try await sqliteAccess.read { try PaneContextStorage.openAskUpdates($0) }
    }

    package func waitForAskOutcome(messageId: AgentMessageId, paneId: PaneId) async -> AskOutcome {
        let key = PaneContextMessageKey(paneId: paneId, messageId: messageId)
        let token = UUIDv7.generate()
        let channel = AsyncStream<AskOutcome>.makeStream(bufferingPolicy: .bufferingNewest(1))
        waiters[key, default: [:]][token] = channel.continuation
        defer {
            waiters[key]?.removeValue(forKey: token)
            if waiters[key]?.isEmpty == true { waiters.removeValue(forKey: key) }
            channel.continuation.finish()
        }
        do {
            try await ensureOpen()
            let outcome = try await sqliteAccess.read { database -> AskOutcome? in
                guard let message = try PaneContextStorage.message(database, paneId: paneId, messageId: messageId),
                    case .ask(_, _, _, let state) = message.detail.shape
                else { return .stale }
                return PaneContextStorage.outcome(state)
            }
            if let outcome {
                channel.continuation.yield(outcome)
                channel.continuation.finish()
            }
        } catch { return .stale }
        var iterator = channel.stream.makeAsyncIterator()
        return await iterator.next() ?? .stale
    }

    package func runAction(_ request: MessageActionRequest) async -> MessageActionResult {
        do {
            try await ensureOpen()
            let admission = try await sqliteAccess.read { database -> PaneContextMessageActionAdmission in
                guard
                    try PaneContextStorage.message(database, paneId: request.paneId, messageId: request.messageId)?
                        .detail
                        .actions.contains(request.action) == true
                else { return .notFound }
                return try PaneContextStorage.isRetired(database, paneId: request.paneId) ? .sourceRetired : .admitted
            }
            switch admission {
            case .notFound: return .notFound
            case .sourceRetired: return sourceUnavailable(for: request.action)
            case .admitted: break
            }
            guard membership.sources(for: request.paneId) != nil, !isPendingRetirement(request.paneId) else {
                return sourceUnavailable(for: request.action)
            }
            return await actionRunner(
                .init(sourcePaneId: request.paneId, messageId: request.messageId, action: request.action))
        } catch { return .unavailable(storageFailure(error)) }
    }

    private func sourceUnavailable(for action: MessageAction) -> MessageActionResult {
        switch action {
        case .openFile: .openFile(.sourceUnavailable)
        case .goToPane, .openPullRequest: .notFound
        }
    }
}
