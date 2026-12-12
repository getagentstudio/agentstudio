import GRDB

extension WorkspaceLocalMigrations {
    /// Pane-independent native requests owned by `PaneContextService`. Legacy pane tables are untouched.
    static func registerNativeRequestSchema(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("033_create_native_request") { database in
            try database.execute(
                sql: """
                    CREATE TABLE native_request_connection (
                        connection_id TEXT PRIMARY KEY,
                        provider TEXT NOT NULL,
                        status TEXT NOT NULL CHECK (status IN ('active', 'retired')),
                        began_at INTEGER NOT NULL,
                        retired_at INTEGER
                    )
                    """)
            try database.execute(
                sql: """
                    CREATE TABLE native_request (
                        id TEXT PRIMARY KEY,
                        connection_id TEXT NOT NULL REFERENCES native_request_connection(connection_id),
                        provider TEXT NOT NULL,
                        conversation_id TEXT NOT NULL,
                        request_id_kind TEXT NOT NULL CHECK (request_id_kind IN ('string', 'integer', 'callback')),
                        request_id_value TEXT NOT NULL,
                        body TEXT NOT NULL,
                        reason TEXT NOT NULL,
                        form_encoding_version INTEGER NOT NULL,
                        form_encoding TEXT NOT NULL,
                        pane_id TEXT,
                        pane_binding_generation TEXT,
                        state TEXT NOT NULL CHECK (state IN ('open', 'submitted', 'resolved', 'interrupted')),
                        answer_encoding_version INTEGER,
                        answer_encoding TEXT,
                        created_at INTEGER NOT NULL,
                        submitted_at INTEGER,
                        settled_at INTEGER,
                        CHECK ((pane_id IS NULL) = (pane_binding_generation IS NULL)),
                        CHECK ((answer_encoding IS NULL) = (answer_encoding_version IS NULL)),
                        UNIQUE (connection_id, provider, conversation_id, request_id_kind, request_id_value)
                    )
                    """)
            try database.execute(
                sql: """
                    CREATE INDEX native_request_pending_order ON native_request(created_at, id)
                    WHERE state IN ('open', 'submitted')
                    """)
            try database.execute(
                sql: """
                    CREATE TABLE native_request_revision (
                        singleton_id INTEGER PRIMARY KEY CHECK (singleton_id = 1),
                        revision INTEGER NOT NULL CHECK (revision >= 0)
                    )
                    """)
            try database.execute(sql: "INSERT INTO native_request_revision(singleton_id, revision) VALUES (1, 0)")
        }
    }
}
