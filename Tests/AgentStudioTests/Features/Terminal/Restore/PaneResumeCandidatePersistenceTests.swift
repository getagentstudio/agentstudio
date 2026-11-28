import AgentStudioInfrastructure
import AgentStudioTestSupport
import Foundation
import GRDB
import Testing

@testable import AgentStudioCore
@testable import AgentStudioTerminal

@Suite("Terminal resume candidate persistence")
struct PaneResumeCandidatePersistenceTests {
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
            try await reopened.capture(binding, wrapperPID: 10, hasLiveHook: { _ in false }, detector: exited)
            #expect(try await reopened.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID) == nil)
        }
    }

    @Test("A hook suppresses probing and unsafe CLI launch arguments never replace a candidate")
    func hookAndUnsafeLaunch() async throws {
        try await withDatabase { databaseURL in
            let binding = ScrollbackPaneBinding(paneID: .generateUUIDv7(), sessionID: .generateUUIDv7())
            let store = try await makeStore(at: databaseURL, installing: binding)
            let process = ResumeProcessFixture(toolPath: "/bin/claude", argv: ["claude"])
            let detector = PaneResumeDetector(processes: process)
            try await store.capture(binding, wrapperPID: 10, hasLiveHook: { _ in true }, detector: detector)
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

    @Test("A trusted CLI launch survives reopen, then exact zero shell children clear it and old detection")
    func cliLaunchRemainsEligibleUntilCleanExit() async throws {
        try await withDatabase { databaseURL in
            let binding = ScrollbackPaneBinding(paneID: .generateUUIDv7(), sessionID: .generateUUIDv7())
            let store = try await makeStore(at: databaseURL, installing: binding)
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
        let store = try await makeStore(at: databaseURL, installing: binding)
        try await store.capture(binding, wrapperPID: 10, hasLiveHook: { _ in false }, detector: detector)
        return try #require(await store.preferredCandidate(paneId: binding.paneID, sessionId: binding.sessionID))
    }

    private func makeStore(at databaseURL: URL, installing binding: ScrollbackPaneBinding? = nil) async throws
        -> PaneResumeCandidateStore
    {
        let pool = try await withoutBlockingCooperativePool {
            let pool = try SQLiteDatabaseFactory.makeFileBackedPool(at: databaseURL)
            try WorkspaceCoreMigrations.migrate(pool)
            return pool
        }
        if let binding { try await pool.write { try Self.install(binding, in: $0) } }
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
