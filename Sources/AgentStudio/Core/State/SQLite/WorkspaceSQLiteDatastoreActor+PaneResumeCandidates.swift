extension WorkspaceSQLiteDatastoreActor {
    package func paneResumeCandidateBindings() async throws -> Set<ScrollbackPaneBinding> {
        try await withWorkspacePersistenceOrder(cancelBeforeAdmission: true) { datastore in
            try await datastore.journalRepository().paneResumeCandidateBindings()
        }
    }

    package func paneResumeCandidate(paneId: PaneId, sessionId: ZmxSessionID) async throws -> PaneResumeRecord? {
        try await withWorkspacePersistenceOrder(cancelBeforeAdmission: true) { datastore in
            try await datastore.journalRepository().paneResumeCandidate(paneId: paneId, sessionId: sessionId)
        }
    }

    package func paneResumeCandidates(
        for bindings: Set<ScrollbackPaneBinding>
    ) async throws -> [ScrollbackPaneBinding: PaneResumeRecord] {
        try await withWorkspacePersistenceOrder(cancelBeforeAdmission: true) { datastore in
            try await datastore.journalRepository().paneResumeCandidates(for: bindings)
        }
    }

    package func savePaneResumeCandidate(_ record: PaneResumeRecord) async throws {
        try await withWorkspacePersistenceOrder(cancelBeforeAdmission: true) { datastore in
            try await datastore.journalRepository().savePaneResumeCandidate(record)
        }
    }

    package func clearPaneResumeCandidate(paneId: PaneId, sessionId: ZmxSessionID, source: PaneResumeSource)
        async throws
    {
        try await withWorkspacePersistenceOrder(cancelBeforeAdmission: true) { datastore in
            try await datastore.journalRepository().clearPaneResumeCandidate(
                paneId: paneId, sessionId: sessionId, source: source)
        }
    }
}
