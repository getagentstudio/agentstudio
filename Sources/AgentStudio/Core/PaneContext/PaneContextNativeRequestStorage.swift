import AgentStudioInfrastructure
import Foundation
import GRDB

/// A stored row with its first owner decision. The first decision is immutable once set: an app
/// submission stays the callback's answer even after the provider later resolves the request.
struct PaneContextNativeRequestRow: Sendable {
    let record: NativeRequestRecord
    let firstDecision: NativeRequestDecision?
}

enum PaneContextNativeRequestLeaseStatus: String, Sendable {
    case active
    case retired
}

struct PaneContextNativeRequestLease: Sendable {
    let provider: String
    let status: PaneContextNativeRequestLeaseStatus
}

/// Private SQL owner for native requests on the existing application-local database.
enum PaneContextNativeRequestStorage {
    static func revision(_ database: Database) throws -> UInt64 {
        guard
            let value = try Int64.fetchOne(
                database, sql: "SELECT revision FROM native_request_revision WHERE singleton_id = 1"),
            let revision = UInt64(exactly: value)
        else { throw PaneContextStorageFailure.decode("native_request_revision") }
        return revision
    }

    /// Every semantic native mutation calls this inside its own transaction.
    static func bumpRevision(_ database: Database) throws {
        try database.execute(
            sql: "UPDATE native_request_revision SET revision = revision + 1 WHERE singleton_id = 1")
        guard database.changesCount == 1 else { throw PaneContextStorageFailure.decode("native_request_revision") }
    }

    static func snapshot(_ database: Database) throws -> NativeRequestsSnapshot {
        let rows = try Row.fetchAll(
            database,
            sql: "SELECT * FROM native_request WHERE state IN ('open', 'submitted') ORDER BY created_at, id")
        let pending = try rows.map { try decodeRow($0).record }
        return NativeRequestsSnapshot(revision: try revision(database), pending: pending)
    }

    static func lease(_ database: Database, connectionId: UUID) throws -> PaneContextNativeRequestLease? {
        guard
            let row = try Row.fetchOne(
                database, sql: "SELECT provider, status FROM native_request_connection WHERE connection_id = ?",
                arguments: [connectionId.uuidString])
        else { return nil }
        guard let status = PaneContextNativeRequestLeaseStatus(rawValue: try PaneContextStorage.required(row, "status"))
        else { throw PaneContextStorageFailure.decode("native_request_connection.status") }
        return PaneContextNativeRequestLease(provider: try PaneContextStorage.required(row, "provider"), status: status)
    }

    static func insertLease(_ database: Database, connectionId: UUID, provider: String, now: Date) throws {
        try database.execute(
            sql: """
                INSERT INTO native_request_connection(connection_id, provider, status, began_at)
                VALUES (?, ?, 'active', ?)
                """,
            arguments: [connectionId.uuidString, provider, try PaneContextStorage.timestamp(now)])
    }

    static func stored(_ database: Database, id: AgentMessageId) throws -> PaneContextNativeRequestRow? {
        try Row.fetchOne(database, sql: "SELECT * FROM native_request WHERE id = ?", arguments: [id.uuid.uuidString])
            .map(decodeRow)
    }

    static func stored(_ database: Database, key: NativeRequestKey) throws -> PaneContextNativeRequestRow? {
        let identifier = identifierColumns(key.requestId)
        return try Row.fetchOne(
            database,
            sql: """
                SELECT * FROM native_request
                WHERE connection_id = ? AND provider = ? AND conversation_id = ?
                    AND request_id_kind = ? AND request_id_value = ?
                """,
            arguments: [
                key.connectionId.uuidString, key.provider, key.conversationId, identifier.kind, identifier.value,
            ]
        ).map(decodeRow)
    }

    static func pendingCount(_ database: Database, connectionId: UUID) throws -> Int {
        try Int.fetchOne(
            database,
            sql: "SELECT COUNT(*) FROM native_request WHERE connection_id = ? AND state IN ('open', 'submitted')",
            arguments: [connectionId.uuidString]) ?? 0
    }

    static func insert(_ database: Database, record: NativeRequestRecord) throws {
        let identifier = identifierColumns(record.key.requestId)
        try PaneContextStorage.insert(
            database, table: "native_request",
            fields: [
                "id": PaneContextStorage.sqlValue(record.id.uuid.uuidString),
                "connection_id": PaneContextStorage.sqlValue(record.key.connectionId.uuidString),
                "provider": PaneContextStorage.sqlValue(record.key.provider),
                "conversation_id": PaneContextStorage.sqlValue(record.key.conversationId),
                "request_id_kind": PaneContextStorage.sqlValue(identifier.kind),
                "request_id_value": PaneContextStorage.sqlValue(identifier.value),
                "body": PaneContextStorage.sqlValue(record.body),
                "reason": PaneContextStorage.sqlValue(reasonName(record.reason)),
                "form_encoding_version": PaneContextStorage.sqlValue(PaneContextNativeRequestCodec.currentVersion),
                "form_encoding": PaneContextStorage.sqlValue(try PaneContextNativeRequestCodec.encode(record.form)),
                "pane_id": PaneContextStorage.sqlValue(record.paneAssociation?.paneId.uuidString),
                "pane_binding_generation": PaneContextStorage.sqlValue(
                    record.paneAssociation?.bindingGeneration.uuidString),
                "state": PaneContextStorage.sqlValue("open"),
                "created_at": PaneContextStorage.sqlValue(try PaneContextStorage.timestamp(record.createdAt)),
            ])
    }

    /// The stored instant, so a returned record equals the record a later read decodes.
    static func storedInstant(_ date: Date) throws -> Date {
        let microseconds = try PaneContextStorage.timestamp(date)
        return Date(timeIntervalSince1970: Double(microseconds) / 1_000_000)
    }

    private static func decodeRow(_ row: Row) throws -> PaneContextNativeRequestRow {
        let answer = try storedAnswer(row)
        let stateName: String = try PaneContextStorage.required(row, "state")
        let state: NativeRequestState
        let firstDecision: NativeRequestDecision?
        switch stateName {
        case "open":
            guard answer == nil else { throw PaneContextStorageFailure.decode("native_request.answer") }
            state = .open
            firstDecision = nil
        case "submitted":
            guard let answer else { throw PaneContextStorageFailure.decode("native_request.answer") }
            state = .submitted(answer)
            firstDecision = .answer(answer)
        case "resolved":
            state = .resolved
            firstDecision = answer.map(NativeRequestDecision.answer) ?? .resolved
        case "interrupted":
            state = .interrupted
            firstDecision = answer.map(NativeRequestDecision.answer) ?? .interrupted
        default: throw PaneContextStorageFailure.decode("native_request.state")
        }
        let record = NativeRequestRecord(
            id: AgentMessageId(existingUUID: try PaneContextStorage.uuid(row, "id")),
            key: try key(row), body: try PaneContextStorage.required(row, "body"), reason: try reason(row),
            form: try PaneContextNativeRequestCodec.form(
                try PaneContextStorage.required(row, "form_encoding"),
                version: try PaneContextStorage.required(row, "form_encoding_version")),
            paneAssociation: try association(row), state: state,
            createdAt: try PaneContextStorage.date(row, "created_at"))
        return PaneContextNativeRequestRow(record: record, firstDecision: firstDecision)
    }

    private static func storedAnswer(_ row: Row) throws -> AskAnswerValue? {
        let text: String? = try PaneContextStorage.optional(row, "answer_encoding")
        guard let text else { return nil }
        return try PaneContextNativeRequestCodec.answer(
            text, version: try PaneContextStorage.required(row, "answer_encoding_version"))
    }

    private static func key(_ row: Row) throws -> NativeRequestKey {
        let kind: String = try PaneContextStorage.required(row, "request_id_kind")
        let value: String = try PaneContextStorage.required(row, "request_id_value")
        let identifier: NativeRequestIdentifier
        switch kind {
        case "string": identifier = .string(value)
        case "integer":
            guard let number = Int64(value) else { throw PaneContextStorageFailure.decode("request_id_value") }
            identifier = .integer(number)
        case "callback":
            guard let uuid = UUID(uuidString: value) else { throw PaneContextStorageFailure.decode("request_id_value") }
            identifier = .callback(uuid)
        default: throw PaneContextStorageFailure.decode("request_id_kind")
        }
        return NativeRequestKey(
            connectionId: try PaneContextStorage.uuid(row, "connection_id"),
            provider: try PaneContextStorage.required(row, "provider"),
            conversationId: try PaneContextStorage.required(row, "conversation_id"), requestId: identifier)
    }

    private static func association(_ row: Row) throws -> NativeRequestPaneAssociation? {
        let paneText: String? = try PaneContextStorage.optional(row, "pane_id")
        guard paneText != nil else { return nil }
        return NativeRequestPaneAssociation(
            paneId: PaneId(existingUUID: try PaneContextStorage.uuid(row, "pane_id")),
            bindingGeneration: try PaneContextStorage.uuid(row, "pane_binding_generation"))
    }

    private static func identifierColumns(_ identifier: NativeRequestIdentifier) -> (kind: String, value: String) {
        switch identifier {
        case .string(let value): ("string", value)
        case .integer(let value): ("integer", String(value))
        case .callback(let uuid): ("callback", uuid.uuidString)
        }
    }

    private static func reasonName(_ reason: AskReason) -> String {
        switch reason {
        case .approval: "approval"
        case .question: "question"
        case .blocked: "blocked"
        }
    }

    private static func reason(_ row: Row) throws -> AskReason {
        let name: String = try PaneContextStorage.required(row, "reason")
        switch name {
        case "approval": return .approval
        case "question": return .question
        case "blocked": return .blocked
        default: throw PaneContextStorageFailure.decode("native_request.reason")
        }
    }
}
