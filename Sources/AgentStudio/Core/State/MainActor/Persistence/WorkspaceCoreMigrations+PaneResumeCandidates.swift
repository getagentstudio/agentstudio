extension WorkspaceCoreMigrations {
    static let paneResumeCandidateMigrations: [(identifier: String, statements: [String])] = [
        ("021_pane_resume_candidates", paneResumeCandidateStatements)
    ]

    private static let paneResumeCandidateStatements = [
        """
        CREATE TABLE pane_resume_candidate (
            pane_id TEXT NOT NULL,
            session_id TEXT NOT NULL REFERENCES workspace_terminal_session_ownership(session_id) ON DELETE CASCADE,
            source TEXT NOT NULL CHECK (source IN ('cliLaunch', 'detectedRule')),
            label TEXT NOT NULL,
            arguments_json BLOB NOT NULL,
            working_directory TEXT NOT NULL,
            captured_at REAL NOT NULL,
            PRIMARY KEY (pane_id, session_id, source)
        )
        """
    ]
}
