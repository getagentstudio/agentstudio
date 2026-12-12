import AgentStudioInfrastructure
import Foundation
import GRDB

/// Native requests that exist without any pane. The caller (App) authenticates connections and owns the
/// native transport; Core owns identity, state, ordering, persistence, and publication.
extension PaneContextService {
    func nativeRequestsForSources(_ sources: [PaneId]) async throws -> NativeRequestsSnapshot {
        let admission = scopeAdmission()
        let binding = currentBindingGeneration
        return try await sqliteAccess.read { database in
            let snapshot = try PaneContextNativeRequestStorage.snapshot(database)
            let scope = Set(sources)
            let candidates = Set(
                snapshot.pending.compactMap { record -> PaneId? in
                    guard let pane = record.paneAssociation?.paneId, scope.contains(pane) else { return nil }
                    return pane
                })
            var admitted: [PaneId: UUID] = [:]
            // Unrelated binding failures must not break legacy context reads with no native associations.
            for pane in candidates where try admission(pane, database) {
                if let generation = try binding(pane, database) { admitted[pane] = generation }
            }
            let pending = snapshot.pending.filter { record in
                guard let pane = record.paneAssociation else { return false }
                return admitted[pane.paneId] == pane.bindingGeneration
            }
            return NativeRequestsSnapshot(revision: snapshot.revision, pending: pending)
        }
    }

    /// Activates a caller-admitted lease. Repeating an active identical lease is idempotent; a provider
    /// mismatch or a retired UUID is refused. This API does not authenticate the UUID.
    package func beginNativeRequestConnection(connectionId: UUID, provider: String) async
        -> NativeRequestConnectionResult
    {
        if let refusal = PaneContextNativeRequestAdmission.providerRefusal(provider) { return .refused(refusal) }
        do {
            try await ensureOpen()
            let now = wallNow
            let admission = nativeLeaseAdmission
            hasActivatedNativeLease = true
            let commit = try await sqliteAccess.write { database in
                guard admission.isAccepting else {
                    return PaneContextNativeRequestCommit<NativeRequestConnectionResult>.unchanged(
                        .refused(.retiredConnection))
                }
                return try PaneContextNativeRequestTransactions.begin(
                    database, connectionId: connectionId, provider: provider, now: now())
            }
            await acceptNativeCommit(commit)
            return commit.result
        } catch { return .unavailable(storageFailure(error, writing: true)) }
    }

    package func openNativeRequest(_ draft: NativeRequestDraft) async -> NativeRequestMutationResult {
        if let refusal = PaneContextNativeRequestAdmission.refusal(draft) { return .refused(refusal) }
        do {
            try await ensureOpen()
            let admission = scopeAdmission()
            let binding = currentBindingGeneration
            let now = wallNow
            let commit = try await sqliteAccess.write { database in
                try PaneContextNativeRequestTransactions.open(draft, database: database, now: now()) { association in
                    try admission(association.paneId, database)
                        && binding(association.paneId, database) == association.bindingGeneration
                }
            }
            await acceptNativeCommit(commit)
            return commit.result
        } catch { return .unavailable(storageFailure(error, writing: true)) }
    }

    /// Records the app's answer candidate (open -> submitted). It never claims the provider accepted it.
    package func submitNativeRequestAnswer(id: AgentMessageId, value: AskAnswerValue) async
        -> NativeRequestMutationResult
    {
        do {
            try await ensureOpen()
            let now = wallNow
            let commit = try await sqliteAccess.write { database in
                try PaneContextNativeRequestTransactions.submit(database, id: id, value: value, now: now())
            }
            await acceptNativeCommit(commit)
            return commit.result
        } catch { return .unavailable(storageFailure(error, writing: true)) }
    }

    /// The provider's own resolution for the exact key (open/submitted -> resolved); idempotent once resolved.
    package func resolveNativeRequest(key: NativeRequestKey) async -> NativeRequestMutationResult {
        do {
            try await ensureOpen()
            let now = wallNow
            let commit = try await sqliteAccess.write { database in
                try PaneContextNativeRequestTransactions.resolve(database, key: key, now: now())
            }
            await acceptNativeCommit(commit)
            return commit.result
        } catch { return .unavailable(storageFailure(error, writing: true)) }
    }

    /// Retires one lease and interrupts only its pending requests; other connections are untouched.
    package func interruptNativeRequestConnection(connectionId: UUID) async -> NativeRequestConnectionResult {
        do {
            try await ensureOpen()
            let now = wallNow
            let commit = try await sqliteAccess.write { database in
                try PaneContextNativeRequestTransactions.interrupt(database, connectionId: connectionId, now: now())
            }
            await acceptNativeCommit(commit)
            return commit.result
        } catch { return .unavailable(storageFailure(error, writing: true)) }
    }

    /// Global pending view; no pane is required.
    package func nativeRequestsSnapshot() async -> NativeRequestSnapshotOutcome {
        do {
            try await ensureOpen()
            let snapshot = try await sqliteAccess.read { try PaneContextNativeRequestStorage.snapshot($0) }
            return .available(snapshot)
        } catch { return .unavailable(storageFailure(error)) }
    }

    /// Pending requests whose optional association is still admitted and current for `paneId`. A deleted
    /// or replaced pane only drops this projection; the global snapshot keeps the request.
    package func nativeRequests(for paneId: PaneId) async -> NativeRequestSnapshotOutcome {
        do {
            try await ensureOpen()
            let admission = scopeAdmission()
            let binding = currentBindingGeneration
            let snapshot = try await sqliteAccess.read { database in
                let global = try PaneContextNativeRequestStorage.snapshot(database)
                guard try admission(paneId, database), let generation = try binding(paneId, database) else {
                    return NativeRequestsSnapshot(revision: global.revision, pending: [])
                }
                let current = NativeRequestPaneAssociation(paneId: paneId, bindingGeneration: generation)
                return NativeRequestsSnapshot(
                    revision: global.revision, pending: global.pending.filter { $0.paneAssociation == current })
            }
            return .available(snapshot)
        } catch { return .unavailable(storageFailure(error)) }
    }

    /// Called immediately after a successful native transaction, before any awaited effect.
    func acceptNativeCommit<Outcome: Sendable>(_ commit: PaneContextNativeRequestCommit<Outcome>) async {
        for delivery in commit.deliveries { deliverNativeDecision(delivery) }
        if let snapshot = commit.snapshot {
            let sources = publishNativeSnapshot(.available(snapshot))
            await publishAffectedSources(sources)
        }
    }
}
