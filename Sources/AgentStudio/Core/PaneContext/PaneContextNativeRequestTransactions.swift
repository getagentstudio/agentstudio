import AgentStudioInfrastructure
import Foundation
import GRDB

/// One callback decision produced by a committed mutation, delivered only to waiters holding the exact key.
struct PaneContextNativeDecisionDelivery: Sendable {
    let id: AgentMessageId
    let key: NativeRequestKey
    let decision: NativeRequestDecision
}

/// A committed (or refused) native transaction. `snapshot` is present exactly when the native revision
/// changed in this transaction, and carries that committed revision.
struct PaneContextNativeRequestCommit<Outcome: Sendable>: Sendable {
    let result: Outcome
    let deliveries: [PaneContextNativeDecisionDelivery]
    let snapshot: NativeRequestsSnapshot?

    static func unchanged(_ result: Outcome) -> Self {
        Self(result: result, deliveries: [], snapshot: nil)
    }
}

/// Native request transactions. Each runs inside one writer transaction supplied by the service.
enum PaneContextNativeRequestTransactions {
    typealias Storage = PaneContextNativeRequestStorage

    static func begin(_ database: Database, connectionId: UUID, provider: String, now: Date) throws
        -> PaneContextNativeRequestCommit<NativeRequestConnectionResult>
    {
        if let lease = try Storage.lease(database, connectionId: connectionId) {
            switch lease.status {
            case .retired: return .unchanged(.refused(.retiredConnection))
            case .active: return .unchanged(lease.provider == provider ? .active : .refused(.wrongConnection))
            }
        }
        try Storage.insertLease(database, connectionId: connectionId, provider: provider, now: now)
        return try committed(.active, database: database, changed: [])
    }

    static func open(
        _ draft: NativeRequestDraft, database: Database, now: Date,
        admitsAssociation: (NativeRequestPaneAssociation) throws -> Bool
    ) throws -> PaneContextNativeRequestCommit<NativeRequestMutationResult> {
        let key = draft.key
        guard let lease = try Storage.lease(database, connectionId: key.connectionId), lease.provider == key.provider
        else { return .unchanged(.refused(.wrongConnection)) }
        // A retired lease refuses every replay, so an old open can never be resurrected.
        guard lease.status == .active else { return .unchanged(.refused(.retiredConnection)) }
        if let existing = try Storage.stored(database, key: key)?.record {
            // Pane association is optional metadata, not intent; terminal tombstones replay as existing.
            let sameIntent =
                existing.body == draft.body && existing.reason == draft.reason && existing.form == draft.form
            return .unchanged(sameIntent ? .existing(existing) : .refused(.conflict))
        }
        let pending = try Storage.pendingCount(database, connectionId: key.connectionId)
        guard pending < AppPolicies.PaneContext.maximumOpenAsks else {
            return .unchanged(.refused(.tooLarge(.openAsks)))
        }
        var association: NativeRequestPaneAssociation?
        if let candidate = draft.paneAssociation, try admitsAssociation(candidate) { association = candidate }
        let record = NativeRequestRecord(
            id: .generateUUIDv7(), key: key, body: draft.body, reason: draft.reason, form: draft.form,
            paneAssociation: association, state: .open, createdAt: try Storage.storedInstant(now))
        try Storage.insert(database, record: record)
        return try committed(.created(record), database: database, changed: [])
    }

    static func submit(_ database: Database, id: AgentMessageId, value: AskAnswerValue, now: Date) throws
        -> PaneContextNativeRequestCommit<NativeRequestMutationResult>
    {
        guard let stored = try Storage.stored(database, id: id) else { return .unchanged(.refused(.notFound)) }
        switch stored.record.state {
        case .submitted: return .unchanged(.refused(.alreadySubmitted))
        case .resolved, .interrupted: return .unchanged(.refused(.notPending))
        case .open: break
        }
        if let refusal = PaneContextNativeRequestAdmission.answerRefusal(value, form: stored.record.form) {
            return .unchanged(.refused(refusal))
        }
        try database.execute(
            sql: """
                UPDATE native_request
                SET state = 'submitted', answer_encoding_version = ?, answer_encoding = ?, submitted_at = ?
                WHERE id = ? AND state = 'open'
                """,
            arguments: [
                PaneContextNativeRequestCodec.currentVersion, try PaneContextNativeRequestCodec.encode(value),
                try PaneContextStorage.timestamp(now), id.uuid.uuidString,
            ])
        guard database.changesCount == 1 else { throw PaneContextStorageFailure.decode("native_request.state") }
        let changed = try requireStored(database, id: id)
        return try committed(.changed(changed.record), database: database, changed: [changed])
    }

    static func resolve(_ database: Database, key: NativeRequestKey, now: Date) throws
        -> PaneContextNativeRequestCommit<NativeRequestMutationResult>
    {
        guard let stored = try Storage.stored(database, key: key) else { return .unchanged(.refused(.notFound)) }
        switch stored.record.state {
        case .resolved: return .unchanged(.existing(stored.record))
        case .interrupted: return .unchanged(.refused(.notPending))
        case .open, .submitted: break
        }
        try database.execute(
            sql: """
                UPDATE native_request SET state = 'resolved', settled_at = ?
                WHERE id = ? AND state IN ('open', 'submitted')
                """,
            arguments: [try PaneContextStorage.timestamp(now), stored.record.id.uuid.uuidString])
        guard database.changesCount == 1 else { throw PaneContextStorageFailure.decode("native_request.state") }
        let changed = try requireStored(database, id: stored.record.id)
        return try committed(.changed(changed.record), database: database, changed: [changed])
    }

    static func interrupt(_ database: Database, connectionId: UUID, now: Date) throws
        -> PaneContextNativeRequestCommit<NativeRequestConnectionResult>
    {
        guard let lease = try Storage.lease(database, connectionId: connectionId) else {
            return .unchanged(.refused(.notFound))
        }
        guard lease.status == .active else { return .unchanged(.retired) }
        let timestamp = try PaneContextStorage.timestamp(now)
        let ids = try String.fetchAll(
            database,
            sql: "SELECT id FROM native_request WHERE connection_id = ? AND state IN ('open', 'submitted')",
            arguments: [connectionId.uuidString])
        try database.execute(
            sql: """
                UPDATE native_request_connection SET status = 'retired', retired_at = ?
                WHERE connection_id = ? AND status = 'active'
                """,
            arguments: [timestamp, connectionId.uuidString])
        try database.execute(
            sql: """
                UPDATE native_request SET state = 'interrupted', settled_at = ?
                WHERE connection_id = ? AND state IN ('open', 'submitted')
                """,
            arguments: [timestamp, connectionId.uuidString])
        return try committed(.retired, database: database, changed: try requireStored(database, ids: ids))
    }

    /// Startup and stop: transports cannot be assumed alive, so every active lease retires and every
    /// pending request is interrupted. Returns nil without issuing a mutation when nothing is active.
    static func retireAll(_ database: Database, now: Date) throws -> PaneContextNativeRequestCommit<Int>? {
        let activeLeases =
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM native_request_connection WHERE status = 'active'")
            ?? 0
        let ids = try String.fetchAll(
            database, sql: "SELECT id FROM native_request WHERE state IN ('open', 'submitted')")
        guard activeLeases > 0 || !ids.isEmpty else { return nil }
        let timestamp = try PaneContextStorage.timestamp(now)
        try database.execute(
            sql: "UPDATE native_request_connection SET status = 'retired', retired_at = ? WHERE status = 'active'",
            arguments: [timestamp])
        try database.execute(
            sql: """
                UPDATE native_request SET state = 'interrupted', settled_at = ?
                WHERE state IN ('open', 'submitted')
                """,
            arguments: [timestamp])
        return try committed(ids.count, database: database, changed: try requireStored(database, ids: ids))
    }

    private static func committed<Outcome: Sendable>(
        _ result: Outcome, database: Database, changed: [PaneContextNativeRequestRow]
    ) throws -> PaneContextNativeRequestCommit<Outcome> {
        try Storage.bumpRevision(database)
        let deliveries = changed.compactMap { row in
            row.firstDecision.map {
                PaneContextNativeDecisionDelivery(id: row.record.id, key: row.record.key, decision: $0)
            }
        }
        return PaneContextNativeRequestCommit(
            result: result, deliveries: deliveries, snapshot: try Storage.snapshot(database))
    }

    private static func requireStored(_ database: Database, id: AgentMessageId) throws -> PaneContextNativeRequestRow {
        guard let stored = try Storage.stored(database, id: id) else {
            throw PaneContextStorageFailure.decode("native_request.id")
        }
        return stored
    }

    private static func requireStored(_ database: Database, ids: [String]) throws -> [PaneContextNativeRequestRow] {
        try ids.map { text in
            guard let uuid = UUID(uuidString: text) else { throw PaneContextStorageFailure.decode("native_request.id") }
            return try requireStored(database, id: AgentMessageId(existingUUID: uuid))
        }
    }
}
