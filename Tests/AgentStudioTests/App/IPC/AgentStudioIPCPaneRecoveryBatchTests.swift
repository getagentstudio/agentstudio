import AgentStudioInfrastructure
import Foundation
import Testing

@testable import AgentStudio
@testable import AgentStudioBridge
@testable import AgentStudioCore
@testable import AgentStudioTerminal
@testable import AgentStudioTestSupport

@MainActor
@Suite("IPC pane recovery batch", .serialized)
struct AgentStudioIPCPaneRecoveryBatchTests {
    init() { installTestCoreAtomsIfNeeded() }

    @Test("Twenty pane recovery rows use one off-main resume candidate read")
    func listsTwentyPanesWithOneCandidateRead() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "recovery-list-\(UUIDv7.generate())")
        defer { try? FileManager.default.removeItem(at: root) }
        let statements = PaneContextSQLStatementRecorder()
        let workspaceId = UUIDv7.generate()
        let datastore = try await makeDatastore(workspaceId: workspaceId, root: root, statements: statements)
        let store = WorkspaceStore(
            identityAtom: WorkspaceIdentityAtom(workspaceId: workspaceId), sqliteDatastore: datastore,
            startsObserving: false)
        let panes = makePanes(in: store, directory: root)
        let firstTab = try #require(store.tabs.first)
        store.setActiveTab(firstTab.id)
        let flush = await store.flushAsync()
        try #require(flush == .persisted, "Workspace fixture save outcome: \(flush)")
        let scrollback = ScrollbackStore(directoryURL: root.appending(path: "scrollback"))
        try await seedRecoveryData(for: panes, datastore: datastore, scrollback: scrollback)
        let windowLifecycle = WindowLifecycleAtom()
        let coordinator = makeCoordinator(store: store, lifecycle: windowLifecycle, root: root)
        coordinator.scrollbackStore = scrollback
        let executor = WorkspaceActionExecutor(coordinator: coordinator, store: store)
        let adapter = AgentStudioIPCQueryAdapter(
            runtimeId: UUIDv7.generate(), accessMode: .agentStudioOnly, appVersion: "test", workspaceStore: store,
            paneActivityTime: PaneActivityTimeAtom(),
            windowLifecycleReader: WorkspaceWindowLifecycleReader(lifecycleStore: windowLifecycle),
            recoveryAdapter: AgentStudioIPCRecoveryAdapter(
                surfaceCoordinator: coordinator, workspaceActionExecutor: executor,
                resumeCandidateStore: PaneResumeCandidateStore(datastore: datastore), resolveColdResume: nil))

        do {
            statements.begin()
            let listed = try await adapter.listPanesWithRecovery()
            let candidateReads = statements.end().filter { $0.sql.contains("pane_resume_candidate") }
            #expect(candidateReads.count == 1)
            #expect(candidateReads.allSatisfy { $0.isReader && !$0.isMainThread })
            #expect(listed.panes.count == 20)
            for (index, pane) in panes.enumerated() {
                let row = try #require(listed.panes.first { $0.id == pane.id })
                #expect(row.recoveryState == .missingSession)
                #expect(row.hasSavedScrollback == (index.isMultiple(of: 2)))
                // The CLI launch wins for pane zero. Pane 19 has no recorded candidate.
                #expect(row.detectedResumeLabel == ((1..<19).contains(index) ? "claude" : nil))
            }
        } catch {
            _ = statements.end()
            await coordinator.shutdown()
            throw error
        }
        await coordinator.shutdown()
    }

    private func makeDatastore(
        workspaceId: UUID, root: URL, statements: PaneContextSQLStatementRecorder
    ) async throws -> WorkspaceSQLiteDatastoreActor {
        let (core, local) = try await withoutBlockingCooperativePool {
            let pool = try statements.makePool(
                at: root.appending(path: "workspace.sqlite"),
                configuration: SQLiteDatabaseFactory.makeConfiguration(label: "ipc-recovery-batch"))
            try WorkspaceCoreMigrations.migrate(pool)
            let local = try makeWorkspaceLocalSQLiteStoreFixture(workspaceId: workspaceId).repository
            return (WorkspaceCoreRepository(databaseWriter: pool), local)
        }
        return try await preparedWorkspaceSQLiteDatastore(
            coreRepository: core, preparedApplicationLocalRepository: local)
    }

    private func makePanes(in store: WorkspaceStore, directory: URL) -> [Pane] {
        (0..<20).map { _ in
            let pane = store.createPane(launchDirectory: directory, title: "Batch pane")
            store.appendTab(Tab(paneId: pane.id))
            return pane
        }
    }

    private func seedRecoveryData(
        for panes: [Pane], datastore: WorkspaceSQLiteDatastoreActor, scrollback: ScrollbackStore
    ) async throws {
        for (index, pane) in panes.enumerated() {
            let paneId = PaneId(existingUUID: pane.id)
            let sessionId = try #require(pane.terminalState?.zmxSessionID)
            if index.isMultiple(of: 2) {
                _ = try await scrollback.store(paneId: paneId, capture: Data("saved scrollback".utf8))
            }
            if index < 19 {
                try await datastore.savePaneResumeCandidate(
                    .init(
                        paneId: paneId, sessionId: sessionId,
                        invocation: .detectedCommand(tool: .claude, argv: ["claude"], cwd: "/fixture"),
                        capturedAt: .distantPast))
            }
            if index == 0 {
                let candidates = PaneResumeCandidateStore(datastore: datastore)
                try await candidates.saveCLILaunch(
                    paneId: paneId, sessionId: sessionId, label: "Started", argv: ["claude"], cwd: "/fixture")
            }
        }
    }

    private func makeCoordinator(store: WorkspaceStore, lifecycle: WindowLifecycleAtom, root: URL)
        -> WorkspaceSurfaceCoordinator
    {
        let surfaceManager = TerminalRestoreCapturingSurfaceManager()
        let coordinator = WorkspaceSurfaceCoordinator(
            store: store, viewRegistry: ViewRegistry(), runtime: SessionRuntime(store: store),
            surfaceManager: surfaceManager, terminalSurfaceCommandDispatcher: AppTerminalFixtureSurfaceCommands(),
            terminalSurfaceOperations: makeAppTerminalFixtureMountOperations(surfaceManager: surfaceManager),
            runtimeRegistry: RuntimeRegistry(), windowLifecycleStore: lifecycle, ipcLifecycle: .testUnavailable,
            bridgePaneAttendance: BridgePaneAttendanceAtom())
        coordinator.sessionConfig = SessionConfiguration(
            isEnabled: true, zmxPath: "/usr/bin/false", zmxDir: root.appending(path: "empty-zmx").path,
            healthCheckInterval: 30, maxCheckpointAge: 60)
        return coordinator
    }
}
