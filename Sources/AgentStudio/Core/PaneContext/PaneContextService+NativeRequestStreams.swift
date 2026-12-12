import AgentStudioInfrastructure
import Foundation

/// Native callback decisions are ordered owner outcomes; snapshots are coalesced latest state.
/// Both are published from this actor, never from MainActor.
extension PaneContextService {
    /// Registers before reading current state, then returns an existing decision at once or waits for the
    /// exact committed mutation. A wrong key or unknown id never observes another caller's decision.
    /// Every non-arrival ends the wait: cancellation and service stop as `interrupted`, a failed read as
    /// `unavailable`.
    package func waitForNativeRequestDecision(id: AgentMessageId, key: NativeRequestKey) async
        -> NativeRequestDecision
    {
        guard !isStopping else { return .interrupted }
        let token = UUIDv7.generate()
        let channel = AsyncStream<NativeRequestDecision>.makeStream(bufferingPolicy: .bufferingNewest(1))
        nativeDecisionWaiters[id, default: [:]][token] = PaneContextNativeDecisionWaiter(
            key: key, continuation: channel.continuation)
        defer {
            removeNativeDecisionWaiter(id: id, token: token)
            channel.continuation.finish()
        }
        let current: NativeRequestDecision?
        do {
            try await ensureOpen()
            current = try await sqliteAccess.read { database -> NativeRequestDecision? in
                guard let stored = try PaneContextNativeRequestStorage.stored(database, id: id),
                    stored.record.key == key
                else { return .interrupted }
                return stored.firstDecision
            }
        } catch {
            let ended: NativeRequestDecision =
                Task.isCancelled || isStopping ? .interrupted : .unavailable(storageFailure(error))
            current = ended
        }
        // Still registered: nothing was delivered, so the read is the current outcome (or open).
        if nativeDecisionWaiters[id]?[token] != nil, let current { return current }
        var iterator = channel.stream.makeAsyncIterator()
        return await iterator.next() ?? current ?? .interrupted
    }

    /// Latest-state stream of the global pending view. The subscriber registers before its initial read,
    /// and per-subscriber revisions discard any snapshot older than one already delivered.
    package func nativeRequestSnapshots() async -> AsyncStream<NativeRequestSnapshotOutcome> {
        let channel = AsyncStream<NativeRequestSnapshotOutcome>.makeStream(bufferingPolicy: .bufferingNewest(1))
        guard !isStopping else {
            channel.continuation.finish()
            return channel.stream
        }
        pruneNativeSnapshotSubscribers()
        let token = UUIDv7.generate()
        let subscriber = PaneContextNativeSnapshotSubscriber(continuation: channel.continuation)
        nativeSnapshotSubscribers[token] = PaneContextNativeSnapshotDelivery(subscriber: subscriber)
        channel.continuation.onTermination = { [weak subscriber] _ in subscriber?.didEnd() }
        let initial = await nativeRequestsSnapshot()
        deliverNativeSnapshot(initial, to: token)
        return channel.stream
    }

    func deliverNativeDecision(_ delivery: PaneContextNativeDecisionDelivery) {
        guard var waiters = nativeDecisionWaiters[delivery.id] else { return }
        for (token, waiter) in waiters where waiter.key == delivery.key {
            waiter.continuation.yield(delivery.decision)
            waiter.continuation.finish()
            waiters.removeValue(forKey: token)
        }
        nativeDecisionWaiters[delivery.id] = waiters.isEmpty ? nil : waiters
    }

    @discardableResult
    func publishNativeSnapshot(_ outcome: NativeRequestSnapshotOutcome) -> Set<PaneId> {
        var affected: Set<PaneId> = []
        if case .available(let snapshot) = outcome {
            if let newest = nativePublishedRevision, snapshot.revision < newest { return [] }
            nativePublishedRevision = snapshot.revision
            let previous = Dictionary(uniqueKeysWithValues: nativePublishedRecords.map { ($0.id, $0) })
            let current = Dictionary(uniqueKeysWithValues: snapshot.pending.map { ($0.id, $0) })
            let changed = Set(previous.keys).union(current.keys).filter { previous[$0] != current[$0] }
            let sources = Set(
                changed.flatMap { id in
                    [previous[id]?.paneAssociation?.paneId, current[id]?.paneAssociation?.paneId].compactMap { $0 }
                })
            nativePublishedRecords = snapshot.pending
            recordInvalidations(sources)
            affected = sources
        }
        pruneNativeSnapshotSubscribers()
        for token in Array(nativeSnapshotSubscribers.keys) { deliverNativeSnapshot(outcome, to: token) }
        return affected
    }

    /// Runs inside `stop()` after legacy settlement: settles native leases first, then ends every callback
    /// and snapshot stream. A failed settlement is published as unavailable, never as empty or permitted.
    func stopNativeRequests() async {
        var failure: StorageFailureSummary?
        if didOpen, hasActivatedNativeLease {
            let now = wallNow
            do {
                let commit = try await sqliteAccess.write { database in
                    try PaneContextNativeRequestTransactions.retireAll(database, now: now())
                }
                if let commit { await acceptNativeCommit(commit) }
            } catch { failure = storageFailure(error, writing: true) }
        }
        let waiters = nativeDecisionWaiters.values.flatMap(\.values)
        nativeDecisionWaiters.removeAll()
        for waiter in waiters {
            if let failure { waiter.continuation.yield(.unavailable(failure)) }
            waiter.continuation.finish()
        }
        let subscribers = Array(nativeSnapshotSubscribers.values)
        nativeSnapshotSubscribers.removeAll()
        for delivery in subscribers {
            if let failure { delivery.subscriber.continuation.yield(.unavailable(failure)) }
            delivery.subscriber.continuation.finish()
        }
    }

    private func deliverNativeSnapshot(_ outcome: NativeRequestSnapshotOutcome, to token: UUID) {
        guard var delivery = nativeSnapshotSubscribers[token] else { return }
        let visible = delivery.admit(outcome)
        nativeSnapshotSubscribers[token] = delivery
        if visible { delivery.subscriber.continuation.yield(outcome) }
    }

    private func pruneNativeSnapshotSubscribers() {
        nativeSnapshotSubscribers = nativeSnapshotSubscribers.filter { !$0.value.subscriber.isEnded }
    }

    private func removeNativeDecisionWaiter(id: AgentMessageId, token: UUID) {
        nativeDecisionWaiters[id]?.removeValue(forKey: token)
        if nativeDecisionWaiters[id]?.isEmpty == true { nativeDecisionWaiters.removeValue(forKey: id) }
    }
}
