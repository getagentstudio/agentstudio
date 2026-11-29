import AgentStudioInfrastructure
import AgentStudioTestHarness
import AgentStudioTestSupport
import Foundation
import GRDB
import Testing

@testable import AgentStudioCore
@testable import AgentStudioTerminal

@Suite("Terminal resume candidate persistence")
struct PaneResumeCandidatePersistenceTests {
    @Test("Twenty idle quit captures share one candidate read and perform no per-pane database work")
    func idleQuitCaptureSharesCandidateLookup() async throws {
        try await withDatabase { databaseURL in
            let bindings = (0..<20).map { _ in
                ScrollbackPaneBinding(paneID: .generateUUIDv7(), sessionID: .generateUUIDv7())
            }
            let statements = PaneContextSQLStatementRecorder()
            let candidates = try await makeStore(at: databaseURL, installing: bindings, recording: statements)
            let idle = ResumeProcessFixture(toolPath: "/bin/claude", argv: ["claude"], shellChild: .noChildren)
            let detector = PaneResumeDetector(processes: idle)
            let entries = Dictionary(
                uniqueKeysWithValues: bindings.map { ($0.sessionID, ZmxInventoryEntry.alive(wrapperPid: 10)) })
            let snapshotter = ScrollbackSnapshotter(
                clock: TestPushClock(), store: ScrollbackStore(directoryURL: databaseURL.deletingLastPathComponent()),
                performanceRecorder: nil, inventory: { .complete(entries) }, paneBindings: { bindings },
                capture: { _ in .empty },
                captureResumeCandidate: { binding, pid in
                    try await candidates.capture(
                        binding, wrapperPID: pid, hasLiveHook: { _ in false }, detector: detector)
                },
                prepareFleetResumeCapture: {
                    let snapshot = try await candidates.prepareCapture(activeHooks: [])
                    return { binding, pid in
                        try await candidates.capture(
                            binding, wrapperPID: pid, snapshot: snapshot,
                            hasLiveHook: { _ in
                                Issue.record("An idle miss must not check live hooks per pane")
                                return false
                            }, detector: detector)
                    }
                })

            statements.begin()
            let outcome = await snapshotter.captureForQuit(requestID: UUIDv7.generate(), budget: .seconds(1))
            await snapshotter.shutdown()
            let candidateStatements = statements.end().filter { $0.sql.contains("pane_resume_candidate") }

            #expect(outcome == .completed)
            #expect(idle.childReads.filter { $0 == 20 }.count == bindings.count)
            #expect(
                candidateStatements.map(\.sql) == ["SELECT DISTINCT pane_id, session_id FROM pane_resume_candidate"])
        }
    }

    @Test("Capture survives a datastore reopen and an observed clean exit clears it")
    func candidateReopensAndClears() async throws {
        try await withDatabase { databaseURL in
            let binding = ScrollbackPaneBinding(paneID: .generateUUIDv7(), sessionID: .generateUUIDv7())
            let detector = PaneResumeDetector(
                processes: ResumeProcessFixture(toolPath: "/bin/claude", argv: ["claude"]))
            let stored = try await captureCandidate(binding, detector: detector, at: databaseURL)
            let reopened = try await makeStore(at: databaseURL)
            let reopenedCandidate = try await reopened.preferredCandidate(
                paneId: binding.paneID, sessionId: binding.sessionID)
            #expect(reopenedCandidate == stored)
            #expect(stored.invocation == .detectedCommand(tool: .claude, argv: ["claude"], cwd: "/fixture"))
            let exited = PaneResumeDetector(
                processes: ResumeProcessFixture(toolPath: "/bin/claude", argv: ["claude"], shellChild: .noChildren))
            let snapshot = try await reopened.prepareCapture(activeHooks: [])
            try await reopened.capture(
                binding, wrapperPID: 10, snapshot: snapshot, hasLiveHook: { _ in false }, detector: exited)
            #expect(try await reopened.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID) == nil)
            let cleared = try await makeStore(at: databaseURL)
            #expect(try await cleared.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID) == nil)
        }
    }

    @Test("A hook suppresses probing and unsafe CLI launch arguments never replace a candidate")
    func hookAndUnsafeLaunch() async throws {
        try await withDatabase { databaseURL in
            let binding = ScrollbackPaneBinding(paneID: .generateUUIDv7(), sessionID: .generateUUIDv7())
            let store = try await makeStore(at: databaseURL, installing: [binding])
            let process = ResumeProcessFixture(toolPath: "/bin/claude", argv: ["claude"])
            let detector = PaneResumeDetector(processes: process)
            let snapshot = try await store.prepareCapture(activeHooks: [binding.paneID])
            try await store.capture(
                binding, wrapperPID: 10, snapshot: snapshot, hasLiveHook: { _ in false }, detector: detector)
            #expect(process.childReads.isEmpty)
            #expect(try await store.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID) == nil)

            try await store.capture(binding, wrapperPID: 10, hasLiveHook: { _ in false }, detector: detector)
            try await store.saveCLILaunch(
                paneId: binding.paneID, sessionId: binding.sessionID, label: "SSH",
                argv: ["/usr/bin/ssh", "-oProxyCommand=fixture", "host"], cwd: "/fixture")
            #expect(
                try await store.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID)?.source
                    == .detectedRule)

        }
    }

    @Test("An idle capture from an earlier fleet miss preserves a later durable CLI launch")
    func earlierSnapshotCannotClearLaterLaunch() async throws {
        try await withDatabase { databaseURL in
            let binding = ScrollbackPaneBinding(paneID: .generateUUIDv7(), sessionID: .generateUUIDv7())
            let store = try await makeStore(at: databaseURL, installing: [binding])
            let snapshot = try await store.prepareCapture(activeHooks: [])
            try await store.saveCLILaunch(
                paneId: binding.paneID, sessionId: binding.sessionID, label: "Claude", argv: ["claude"], cwd: "/fixture"
            )
            let idle = ResumeProcessFixture(toolPath: "/bin/claude", argv: ["claude"], shellChild: .noChildren)
            try await store.capture(
                binding, wrapperPID: 10, snapshot: snapshot, hasLiveHook: { _ in false },
                detector: .init(processes: idle))

            let reopened = try await makeStore(at: databaseURL)
            let saved = try await reopened.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID)
            #expect(saved?.invocation == .cliLaunch(label: "Claude", argv: ["claude"], cwd: "/fixture"))
        }
    }

    @Test("A trusted CLI launch survives reopen, then exact zero shell children clear it and old detection")
    func cliLaunchRemainsEligibleUntilCleanExit() async throws {
        try await withDatabase { databaseURL in
            let binding = ScrollbackPaneBinding(paneID: .generateUUIDv7(), sessionID: .generateUUIDv7())
            let store = try await makeStore(at: databaseURL, installing: [binding])
            let earlier = ResumeProcessFixture(toolPath: "/bin/claude", argv: ["claude"])
            try await store.capture(
                binding, wrapperPID: 10, hasLiveHook: { _ in false }, detector: .init(processes: earlier))
            try await store.saveCLILaunch(
                paneId: binding.paneID, sessionId: binding.sessionID, label: "Codex", argv: ["codex"], cwd: "/fixture")
            let reopened = try await makeStore(at: databaseURL)
            let candidate = try #require(
                await reopened.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID))
            #expect(
                candidate.invocation == .cliLaunch(label: "Codex", argv: ["codex", "--no-daemon"], cwd: "/fixture"))

            for child in [PaneResumeChild.one(30), .ambiguous, .unavailable] {
                let observed = ResumeProcessFixture(toolPath: "/bin/codex", argv: ["codex"], shellChild: child)
                try await reopened.capture(
                    binding, wrapperPID: 10, hasLiveHook: { _ in false }, detector: .init(processes: observed))
                #expect(observed.childReads == [10, 20])
                #expect(observed.argumentReads.isEmpty)
                #expect(
                    try await reopened.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID)
                        == candidate)
            }

            let exited = ResumeProcessFixture(toolPath: "/bin/codex", argv: ["codex"], shellChild: .noChildren)
            try await reopened.capture(
                binding, wrapperPID: 10, hasLiveHook: { _ in false }, detector: .init(processes: exited))
            #expect(try await reopened.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID) == nil)
        }
    }

    private func captureCandidate(
        _ binding: ScrollbackPaneBinding, detector: PaneResumeDetector, at databaseURL: URL
    ) async throws -> PaneResumeRecord {
        let store = try await makeStore(at: databaseURL, installing: [binding])
        try await store.capture(binding, wrapperPID: 10, hasLiveHook: { _ in false }, detector: detector)
        return try #require(await store.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID))
    }

    private func makeStore(
        at databaseURL: URL, installing bindings: [ScrollbackPaneBinding] = [],
        recording statements: PaneContextSQLStatementRecorder? = nil
    ) async throws -> PaneResumeCandidateStore {
        let pool = try await withoutBlockingCooperativePool {
            let pool: DatabasePool
            if let statements {
                pool = try statements.makePool(
                    at: databaseURL, configuration: SQLiteDatabaseFactory.makeConfiguration(label: "resume-capture"))
            } else {
                pool = try SQLiteDatabaseFactory.makeFileBackedPool(at: databaseURL)
            }
            try WorkspaceCoreMigrations.migrate(pool)
            return pool
        }
        if !bindings.isEmpty {
            try await pool.write { database in
                for binding in bindings { try Self.install(binding, in: database) }
            }
        }
        let datastore = WorkspaceSQLiteDatastoreActor(
            preparedCoreRepository: WorkspaceCoreRepository(databaseWriter: pool),
            preparationReceipt: .init(
                core: .uninitialized,
                local: .unavailable(
                    .init(WorkspaceSQLiteDatastoreError.applicationLocalRepositoryUnavailable))),
            preparedApplicationLocalRepository: nil)
        return .init(datastore: datastore)
    }

    private static func install(_ binding: ScrollbackPaneBinding, in database: Database) throws {
        let workspaceID = UUIDv7.generate().uuidString
        try database.execute(sql: "INSERT INTO workspace VALUES (?, 'fixture', 0, 0)", arguments: [workspaceID])
        try database.execute(
            sql: """
                INSERT INTO pane (id, workspace_id, content_type, execution_backend, title, residency_kind, kind,
                    created_at, updated_at) VALUES (?, ?, 'terminal', 'local', 'fixture', 'active', 'layout', 0, 0)
                """, arguments: [binding.paneID.uuid.uuidString, workspaceID])
        try database.execute(
            sql: """
                INSERT INTO pane_content_terminal (pane_id, provider, lifetime, zmx_session_id) VALUES (?, 'zmx', 'persistent', ?)
                """, arguments: [binding.paneID.uuid.uuidString, binding.sessionID.rawValue])
    }

    private func withDatabase(_ exercise: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "pane-resume-\(UUIDv7.generate())")
        do {
            try await exercise(directory.appending(path: "core.sqlite"))
        } catch {
            try? await withoutBlockingCooperativePool { try FileManager.default.removeItem(at: directory) }
            throw error
        }
        try await withoutBlockingCooperativePool { try FileManager.default.removeItem(at: directory) }
    }
}
