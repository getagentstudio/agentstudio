import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import CryptoKit
import Foundation

/// Owns one approval and one execution per retained correlation ID. A connection waits
/// for the result, while the broker owns the action's lifetime.
package actor ActionApprovalBroker {
    package struct Requester: Sendable {
        package let claim: IPCSessionClaim?
        package let originPaneId: UUID?
        package let sessionKey: IPCSessionKey?
        package let label: String

        package init(
            claim: IPCSessionClaim?, originPaneId: UUID?, sessionKey: IPCSessionKey?, label: String
        ) {
            self.claim = claim
            self.originPaneId = originPaneId
            self.sessionKey = sessionKey
            self.label = label
        }

        fileprivate func matches(_ other: Self) -> Bool {
            if let sessionKey, let otherKey = other.sessionKey { return sessionKey == otherKey }
            guard originPaneId == other.originPaneId,
                IPCSessionClaim.identifiesSameSession(claim, other.claim)
            else { return false }
            // For callers with no claim, the correlation ID is their re-query handle.
            return claim != nil || sessionKey == other.sessionKey
        }
    }

    package struct PromptDetails: Sendable {
        let defaultScope: IPCGrantScope
        let offersWholeAppScope: Bool
        let actions: [IPCApprovalActionPreview]

        package init(defaultScope: IPCGrantScope, offersWholeAppScope: Bool, actions: [IPCApprovalActionPreview]) {
            self.defaultScope = defaultScope
            self.offersWholeAppScope = offersWholeAppScope
            self.actions = actions
        }
    }

    package struct Submission: Sendable {
        let correlationId: UUID
        let payload: Data
        let requester: Requester
        let prompt: PromptDetails?
        let waitSeconds: Int?

        package init(
            correlationId: UUID, payload: Data, requester: Requester, prompt: PromptDetails?, waitSeconds: Int? = nil
        ) {
            self.correlationId = correlationId
            self.payload = payload
            self.requester = requester
            self.prompt = prompt
            self.waitSeconds = waitSeconds
        }
    }

    package struct Receipt: Sendable {
        package let requestId: UUID
        package let correlationId: UUID
        package let result: JSONValue
        package let grantExpiresAt: Date?
        package let sessionGrantToken: String?
    }

    package enum Settlement: Sendable {
        case receipt(Receipt)
        case cancelled(requestId: UUID, correlationId: UUID)
        case failed(requestId: UUID, correlationId: UUID, reason: IPCActionFailureReason)
    }

    package enum Status: Sendable {
        case pending(IPCApprovalPromptModel)
        case executing(requestId: UUID)
        case settled(requestId: UUID, result: Result<Receipt, any Error>)
    }

    package enum Refusal: String, Error, Sendable {
        case approvalDenied
        case approvalExpired
        case cancelled
        case conflictingCorrelationId
        case capacityReached
        case invalidDecision
        case grantUnavailable
    }

    private typealias Action = @Sendable () async throws -> JSONValue

    private struct TimedApproval: Sendable {
        let scope: IPCGrantScope
        let time: IPCTimedGrantLedger.ApprovalTime
    }
    private typealias Outcome = Result<Receipt, any Error>

    private struct Pending {
        let prompt: IPCApprovalPromptModel
        let deadline: Duration
        let expiryTask: Task<Void, Never>
        let execute: Action
    }

    private struct Waiter {
        let id: UUID
        let continuation: AsyncStream<Outcome>.Continuation
    }

    private enum Phase {
        case pending(Pending)
        case executing
        case settled(Outcome)
    }

    private struct Entry {
        let requestId: UUID
        let requester: Requester
        let payloadDigest: SHA256.Digest
        var phase: Phase
        var decision: IPCApprovalDecision?
        var issuedSessionKey: IPCSessionKey?
        var waiters: [Waiter] = []
    }

    private static let maximumWaitersPerRequest = 16

    private let grantLedger: IPCTimedGrantLedger
    private let clock: IPCApprovalClock
    private let wallNow: @Sendable () -> Date
    private let pendingPromptsDidChange: @Sendable ([IPCApprovalPromptModel]) -> Void
    private let actionDidSettle: @Sendable (Settlement) -> Void
    private let maximumEntries: Int
    private var entries: [UUID: Entry] = [:]
    private var correlationIdsByRequestId: [UUID: UUID] = [:]
    private var settlementOrder: [UUID] = []
    private var originPaneIdsByMintingRequest: [UUID: UUID] = [:]
    private var isShutdown = false

    package init(
        grantLedger: IPCTimedGrantLedger,
        clock: (any Clock<Duration>)? = nil,
        wallNow: @escaping @Sendable () -> Date = { Date() },
        maximumEntries: Int = 256,
        pendingPromptsDidChange: @escaping @Sendable ([IPCApprovalPromptModel]) -> Void = { _ in },
        actionDidSettle: @escaping @Sendable (Settlement) -> Void = { _ in }
    ) {
        precondition(maximumEntries > 0)
        self.grantLedger = grantLedger
        self.clock = IPCApprovalClock(clock)
        self.wallNow = wallNow
        self.maximumEntries = maximumEntries
        self.pendingPromptsDidChange = pendingPromptsDidChange
        self.actionDidSettle = actionDidSettle
    }

    package func submitOrAwaitApproval(
        _ submission: Submission,
        onPending: (@Sendable (IPCApprovalPromptModel, Int) async -> Void)? = nil,
        execute: @escaping @Sendable () async throws -> JSONValue
    ) async throws -> Receipt {
        try Task.checkCancellation()
        let correlationId = submission.correlationId
        let payloadDigest = SHA256.hash(data: submission.payload)
        if let entry = entries[correlationId] {
            guard owns(entry, requester: submission.requester), entry.payloadDigest == payloadDigest else {
                throw Refusal.conflictingCorrelationId
            }
        } else {
            guard !isShutdown else { throw Refusal.cancelled }
            try register(submission, payloadDigest: payloadDigest, execute: execute)
        }

        var progress: (IPCApprovalPromptModel, Int)?
        if case .pending(let pending) = entries[correlationId]?.phase {
            let remaining = pending.deadline - clock.now
            if remaining <= .zero {
                expire(correlationId: correlationId)
            } else {
                let components = remaining.components
                let seconds = Int(components.seconds) + (components.attoseconds > 0 ? 1 : 0)
                progress = (pending.prompt, seconds)
            }
        }
        guard let entry = entries[correlationId] else { throw Refusal.cancelled }
        if case .settled(let result) = entry.phase { return try result.get() }
        guard entry.waiters.count < Self.maximumWaitersPerRequest else { throw Refusal.capacityReached }

        let waiterId = UUIDv7.generate()
        let (outcomes, continuation) = AsyncStream.makeStream(of: Outcome.self, bufferingPolicy: .bufferingOldest(1))
        entries[correlationId]?.waiters.append(Waiter(id: waiterId, continuation: continuation))
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if let (prompt, seconds) = progress, let onPending {
                await onPending(prompt, seconds)
            }
            var iterator = outcomes.makeAsyncIterator()
            guard let outcome = await iterator.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return try outcome.get()
        } onCancel: {
            Task { await self.cancelWaiter(waiterId, correlationId: correlationId) }
        }
    }

    package func status(correlationId: UUID, requester: Requester) -> Status? {
        guard let entry = entries[correlationId], owns(entry, requester: requester) else { return nil }
        if case .pending(let pending) = entry.phase, clock.now >= pending.deadline {
            expire(correlationId: correlationId)
        }
        guard let current = entries[correlationId] else { return nil }
        switch current.phase {
        case .pending(let pending): return .pending(pending.prompt)
        case .executing: return .executing(requestId: current.requestId)
        case .settled(let result): return .settled(requestId: current.requestId, result: result)
        }
    }

    /// The trusted UI owns this decision. There is no IPC method that invokes it.
    @discardableResult
    package func resolve(requestId: UUID, decision: IPCApprovalDecision) throws -> IPCApprovalDecision? {
        guard let correlationId = correlationIdsByRequestId[requestId], let entry = entries[correlationId]
        else { return nil }
        guard case .pending(let pending) = entry.phase else { return entry.decision }
        guard clock.now < pending.deadline else {
            expire(correlationId: correlationId)
            return .expired
        }

        switch decision {
        case .approveOnce:
            approve(correlationId: correlationId, entry: entry, pending: pending, decision: decision, timed: nil)
        case .allowForWindow(let durationSeconds, let scope):
            guard IPCActionTimedGrantPolicy.allowedDurationsSeconds.contains(durationSeconds),
                scope == pending.prompt.defaultScope || (scope == .app && pending.prompt.offersWholeAppScope)
            else { throw Refusal.invalidDecision }
            let timed = TimedApproval(
                scope: scope, time: grantLedger.captureApprovalTime(durationSeconds: durationSeconds))
            approve(correlationId: correlationId, entry: entry, pending: pending, decision: decision, timed: timed)
        case .deny:
            finishPending(correlationId: correlationId, decision: decision, refusal: .approvalDenied)
        case .cancelled:
            finishPending(correlationId: correlationId, decision: decision, refusal: .cancelled)
        case .expired:
            throw Refusal.invalidDecision
        }
        return decision
    }

    package func pendingPrompts() -> [IPCApprovalPromptModel] {
        let now = clock.now
        return entries.values.compactMap { entry in
            guard case .pending(let pending) = entry.phase, now < pending.deadline else { return nil }
            return pending.prompt
        }.sorted { $0.requestId.uuidString < $1.requestId.uuidString }
    }

    package func retire(originPaneId: UUID) async {
        let pendingIds = entries.compactMap { correlationId, entry -> UUID? in
            guard entry.requester.originPaneId == originPaneId, case .pending = entry.phase else { return nil }
            return correlationId
        }
        originPaneIdsByMintingRequest = originPaneIdsByMintingRequest.filter { $0.value != originPaneId }
        for correlationId in pendingIds {
            finishPending(correlationId: correlationId, decision: .cancelled, refusal: .cancelled)
        }
        await grantLedger.revoke(originPaneId: originPaneId)
    }

    package func shutdown() async {
        isShutdown = true
        let pending = entries.compactMap { correlationId, entry -> (UUID, Task<Void, Never>)? in
            guard case .pending(let pending) = entry.phase else { return nil }
            return (correlationId, pending.expiryTask)
        }
        for (correlationId, _) in pending {
            finishPending(correlationId: correlationId, decision: .cancelled, refusal: .cancelled)
        }
        await grantLedger.shutdown()
        for (_, task) in pending { await task.value }
    }

    private func register(_ submission: Submission, payloadDigest: SHA256.Digest, execute: @escaping Action) throws {
        if entries.count == maximumEntries {
            guard !settlementOrder.isEmpty else { throw Refusal.capacityReached }
            if let evicted = entries.removeValue(forKey: settlementOrder.removeFirst()) {
                correlationIdsByRequestId.removeValue(forKey: evicted.requestId)
            }
        }

        let requestId = UUIDv7.generate()
        let correlationId = submission.correlationId
        let phase: Phase
        if let details = submission.prompt {
            let seconds = IPCActionApprovalWait.seconds(requested: submission.waitSeconds)
            let deadline = clock.now + .seconds(seconds)
            let now = wallNow()
            let prompt = IPCApprovalPromptModel(
                requestId: requestId, correlationId: correlationId, requesterLabel: submission.requester.label,
                requesterClaim: submission.requester.claim, originPaneId: submission.requester.originPaneId,
                defaultScope: details.defaultScope, offersWholeAppScope: details.offersWholeAppScope,
                actions: details.actions, createdAt: now, expiresAt: now.addingTimeInterval(TimeInterval(seconds)))
            let expiryTask = Task { [weak self, clock] in
                guard (try? await clock.sleep(until: deadline)) != nil, !Task.isCancelled else { return }
                await self?.expire(correlationId: correlationId)
            }
            phase = .pending(Pending(prompt: prompt, deadline: deadline, expiryTask: expiryTask, execute: execute))
        } else {
            phase = .executing
        }
        entries[correlationId] = Entry(
            requestId: requestId, requester: submission.requester, payloadDigest: payloadDigest, phase: phase)
        correlationIdsByRequestId[requestId] = correlationId

        switch phase {
        case .pending:
            publishPendingPrompts()
        case .executing:
            executeAction(correlationId: correlationId, execute: execute)
        case .settled:
            break
        }
    }

    private func approve(
        correlationId: UUID, entry: Entry, pending: Pending, decision: IPCApprovalDecision, timed: TimedApproval?
    ) {
        pending.expiryTask.cancel()
        entries[correlationId]?.phase = .executing
        entries[correlationId]?.decision = decision
        publishPendingPrompts()
        if timed != nil, let originPaneId = entry.requester.originPaneId {
            originPaneIdsByMintingRequest[entry.requestId] = originPaneId
        }
        executeAction(correlationId: correlationId, execute: pending.execute, timed: timed)
    }

    private func executeAction(correlationId: UUID, execute: @escaping Action, timed: TimedApproval? = nil) {
        Task {
            let issuance: IPCTimedGrantLedger.Issuance?
            do {
                if let timed {
                    issuance = try await mintTimedGrant(correlationId: correlationId, approval: timed)
                } else {
                    issuance = nil
                }
            } catch {
                settle(correlationId: correlationId, result: .failure(Refusal.grantUnavailable))
                return
            }

            do {
                let result = try await execute()
                guard let requestId = entries[correlationId]?.requestId else { return }
                let token: String?
                if let issuance, let requester = entries[correlationId]?.requester,
                    await grantLedger.authenticate(token: issuance.token, claim: requester.claim) != nil
                {
                    token = issuance.token
                } else {
                    token = nil
                }
                let receipt = Receipt(
                    requestId: requestId, correlationId: correlationId, result: result,
                    grantExpiresAt: issuance?.grant.expiresAt, sessionGrantToken: nil)
                settle(correlationId: correlationId, result: .success(receipt), token: token)
            } catch {
                settle(correlationId: correlationId, result: .failure(error))
            }
        }
    }

    private func mintTimedGrant(correlationId: UUID, approval: TimedApproval) async throws
        -> IPCTimedGrantLedger.Issuance
    {
        guard let entry = entries[correlationId], !isShutdown,
            entry.requester.originPaneId == originPaneIdsByMintingRequest[entry.requestId]
        else { throw Refusal.grantUnavailable }
        defer { originPaneIdsByMintingRequest.removeValue(forKey: entry.requestId) }
        let issuance = try await grantLedger.mintTimedGrant(
            claim: entry.requester.claim, originPaneId: entry.requester.originPaneId,
            requesterLabel: entry.requester.label, scope: approval.scope, approvedAt: approval.time)
        let mintingOrigin = originPaneIdsByMintingRequest[entry.requestId]
        guard !isShutdown, entry.requester.originPaneId == mintingOrigin else {
            await grantLedger.revoke(grantId: issuance.grant.grantId)
            throw Refusal.grantUnavailable
        }
        entries[correlationId]?.issuedSessionKey = issuance.grant.sessionKey
        return issuance
    }

    private func expire(correlationId: UUID) {
        finishPending(correlationId: correlationId, decision: .expired, refusal: .approvalExpired)
    }

    private func finishPending(correlationId: UUID, decision: IPCApprovalDecision, refusal: Refusal) {
        guard let entry = entries[correlationId], case .pending(let pending) = entry.phase else { return }
        pending.expiryTask.cancel()
        entries[correlationId]?.decision = decision
        settle(correlationId: correlationId, result: .failure(refusal))
        publishPendingPrompts()
    }

    private func settle(correlationId: UUID, result: Outcome, token: String? = nil) {
        guard let entry = entries[correlationId] else { return }
        entries[correlationId]?.phase = .settled(result)
        entries[correlationId]?.waiters.removeAll()
        settlementOrder.append(correlationId)
        switch result {
        case .success(let receipt):
            actionDidSettle(.receipt(receipt))
        case .failure(let error) where (error as? Refusal) == .cancelled:
            actionDidSettle(.cancelled(requestId: entry.requestId, correlationId: correlationId))
        case .failure(let error):
            let reason: IPCActionFailureReason =
                switch error as? Refusal {
                case .approvalDenied?: .approvalDenied
                case .approvalExpired?: .approvalExpired
                default: .executionFailed
                }
            actionDidSettle(.failed(requestId: entry.requestId, correlationId: correlationId, reason: reason))
        }
        for (index, waiter) in entry.waiters.enumerated() {
            if index == 0, let token, case .success(let receipt) = result {
                waiter.continuation.yield(
                    .success(
                        Receipt(
                            requestId: receipt.requestId, correlationId: receipt.correlationId, result: receipt.result,
                            grantExpiresAt: receipt.grantExpiresAt, sessionGrantToken: token)))
            } else {
                waiter.continuation.yield(result)
            }
            waiter.continuation.finish()
        }
    }

    private func cancelWaiter(_ waiterId: UUID, correlationId: UUID) {
        guard let index = entries[correlationId]?.waiters.firstIndex(where: { $0.id == waiterId }),
            let waiter = entries[correlationId]?.waiters.remove(at: index)
        else { return }
        waiter.continuation.finish()
    }

    private func owns(_ entry: Entry, requester: Requester) -> Bool {
        entry.requester.matches(requester)
            || (entry.issuedSessionKey != nil && entry.issuedSessionKey == requester.sessionKey)
    }

    private func publishPendingPrompts() {
        pendingPromptsDidChange(pendingPrompts())
    }
}
