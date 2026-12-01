import Foundation
import GRDB

extension WorkspaceCoreRepository {
    @concurrent nonisolated func paneResumeCandidateBindings() async throws -> Set<ScrollbackPaneBinding> {
        try await databaseWriter.read { database in
            let rows = try Row.fetchAll(database, sql: "SELECT DISTINCT pane_id, session_id FROM pane_resume_candidate")
            return Set(
                try rows.map { row in
                    let paneId: String = row["pane_id"]
                    let sessionId: String = row["session_id"]
                    guard let paneUUID = UUID(uuidString: paneId), let session = ZmxSessionID(restoring: sessionId)
                    else { throw WorkspaceUndoJournalFailure.invalidStoredIdentifier }
                    return ScrollbackPaneBinding(paneID: PaneId(existingUUID: paneUUID), sessionID: session)
                })
        }
    }

    @concurrent nonisolated func paneResumeCandidate(
        paneId: PaneId, sessionId: ZmxSessionID
    ) async throws -> PaneResumeRecord? {
        try await databaseWriter.read { database in
            let row = try Row.fetchOne(
                database,
                sql: """
                    SELECT source, label, arguments_json, working_directory, captured_at
                    FROM pane_resume_candidate
                    WHERE pane_id = ? AND session_id = ?
                    ORDER BY \(Self.paneResumeSourcePreference) LIMIT 1
                    """, arguments: [paneId.uuid.uuidString, sessionId.rawValue])
            guard let row else { return nil }
            return try Self.decodePaneResumeCandidate(row, paneId: paneId, sessionId: sessionId)
        }
    }

    @concurrent nonisolated func paneResumeCandidates(
        for bindings: Set<ScrollbackPaneBinding>
    ) async throws -> [ScrollbackPaneBinding: PaneResumeRecord] {
        guard !bindings.isEmpty else { return [:] }
        let bindingKeys = bindings.map { [$0.paneID.uuid.uuidString, $0.sessionID.rawValue] }
        let bindingJSON = try JSONEncoder().encode(bindingKeys)
        return try await databaseWriter.read { database in
            let rows = try Row.fetchAll(
                database,
                sql: """
                    WITH ranked_candidates AS (
                        SELECT candidate.*,
                               ROW_NUMBER() OVER (
                                   PARTITION BY candidate.pane_id, candidate.session_id
                                   ORDER BY \(Self.paneResumeSourcePreference)
                               ) AS preference
                        FROM json_each(CAST(? AS TEXT)) AS binding
                        JOIN pane_resume_candidate AS candidate
                          ON candidate.pane_id = json_extract(binding.value, '$[0]')
                         AND candidate.session_id = json_extract(binding.value, '$[1]')
                    )
                    SELECT * FROM ranked_candidates WHERE preference = 1
                    """,
                arguments: [bindingJSON])
            var result: [ScrollbackPaneBinding: PaneResumeRecord] = [:]
            for row in rows {
                let storedPaneId: String = row["pane_id"]
                let storedSessionId: String = row["session_id"]
                guard let paneUUID = UUID(uuidString: storedPaneId),
                    let sessionId = ZmxSessionID(restoring: storedSessionId)
                else { continue }
                let paneId = PaneId(existingUUID: paneUUID)
                // A malformed preferred row hides only that pane's candidate.
                result[.init(paneID: paneId, sessionID: sessionId)] =
                    try? Self.decodePaneResumeCandidate(row, paneId: paneId, sessionId: sessionId)
            }
            return result
        }
    }

    private static let paneResumeSourcePreference = "source = 'cliLaunch' DESC"

    private static func decodePaneResumeCandidate(
        _ row: Row, paneId: PaneId, sessionId: ZmxSessionID
    ) throws -> PaneResumeRecord? {
        let source: String = row["source"]
        let label: String = row["label"]
        let cwd: String = row["working_directory"]
        let capturedAt: Double = row["captured_at"]
        let argv = try JSONDecoder().decode([String].self, from: row["arguments_json"] as Data)
        guard let command = paneResumeInvocation(source: source, label: label, argv: argv, cwd: cwd) else {
            return nil
        }
        return .init(
            paneId: paneId, sessionId: sessionId, invocation: command,
            capturedAt: Date(timeIntervalSince1970: capturedAt))
    }

    @concurrent nonisolated func savePaneResumeCandidate(_ record: PaneResumeRecord) async throws {
        let label: String
        let cwd: String
        switch record.invocation {
        case .detectedCommand(let tool, _, let workingDirectory):
            label = tool.rawValue
            cwd = workingDirectory
        case .cliLaunch(let launchLabel, _, let workingDirectory):
            label = launchLabel
            cwd = workingDirectory
        case .providerSession:
            return
        }
        guard
            Self.paneResumeInvocation(
                source: record.source.rawValue, label: label, argv: record.invocation.argv, cwd: cwd) != nil
        else { return }
        let arguments = try JSONEncoder().encode(record.invocation.argv)
        try await databaseWriter.write { database in
            try database.execute(
                sql: """
                    INSERT INTO pane_resume_candidate(
                        pane_id, session_id, source, label, arguments_json, working_directory, captured_at
                    ) SELECT ?, ?, ?, ?, ?, ?, ? WHERE EXISTS (
                        SELECT 1 FROM pane_content_terminal WHERE pane_id = ? AND zmx_session_id = ?
                        UNION ALL
                        SELECT 1 FROM workspace_undo_close_member AS member
                        JOIN workspace_undo_close AS operation USING(close_id)
                        WHERE member.pane_id = ? AND member.session_id = ? AND operation.state = 'available'
                    ) ON CONFLICT (pane_id, session_id, source) DO UPDATE SET
                        label = excluded.label, arguments_json = excluded.arguments_json,
                        working_directory = excluded.working_directory, captured_at = excluded.captured_at
                    WHERE label IS NOT excluded.label OR arguments_json IS NOT excluded.arguments_json
                        OR working_directory IS NOT excluded.working_directory
                    """,
                arguments: [
                    record.paneId.uuid.uuidString, record.sessionId.rawValue, record.source.rawValue, label, arguments,
                    cwd, record.capturedAt.timeIntervalSince1970,
                    record.paneId.uuid.uuidString, record.sessionId.rawValue,
                    record.paneId.uuid.uuidString, record.sessionId.rawValue,
                ])
        }
    }

    @concurrent nonisolated func clearPaneResumeCandidate(
        paneId: PaneId, sessionId: ZmxSessionID, source: PaneResumeSource
    ) async throws {
        try await databaseWriter.write { database in
            try database.execute(
                sql: "DELETE FROM pane_resume_candidate WHERE pane_id = ? AND session_id = ? AND source = ?",
                arguments: [paneId.uuid.uuidString, sessionId.rawValue, source.rawValue])
        }
    }

    private static func paneResumeInvocation(
        source: String, label: String, argv: [String], cwd: String
    ) -> ResumeInvocation? {
        guard let executable = argv.first, !executable.isEmpty, !label.isEmpty, cwd.hasPrefix("/"),
            !cwd.contains("\0"), !label.utf8.contains(where: { $0 < 32 || $0 == 127 }),
            argv.allSatisfy({ !$0.contains("\0") })
        else { return nil }
        switch PaneResumeSource(rawValue: source) {
        case .detectedRule:
            guard let tool = DetectedResumeTool(rawValue: label) else { return nil }
            return .detectedCommand(tool: tool, argv: argv, cwd: cwd)
        case .cliLaunch:
            return .cliLaunch(label: label, argv: argv, cwd: cwd)
        case .osc7577Reserved, .providerHook, nil:
            return nil
        }
    }
}
