import AgentStudioBridge
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation
import Synchronization
import Testing

@testable import AgentStudio
@testable import AgentStudioAppIPC
@testable import AgentStudioCore
@testable import AgentStudioTerminal
@testable import AgentStudioTestSupport

@MainActor
final class ApprovedTerminalOwnerFixture {
    let workspaceId = UUIDv7.generate()
    let store: WorkspaceStore
    let actionControl: AgentStudioIPCActionControlAdapter
    let renderer: ApprovedTerminalRendererFixture
    let zmx: ResumeEvidenceZmxEnvironment
    let notices = ApprovedTerminalCompletionRecorder()
    private let sqlite: WorkspaceSQLiteBridgeFixture
    private let coordinator: WorkspaceSurfaceCoordinator
    private let executor: WorkspaceActionExecutor
    private let broker: ActionApprovalBroker

    init(zmx: ResumeEvidenceZmxEnvironment, resolveColdResume: ColdResumePlanResolution? = nil) throws {
        let zmxPath = try #require(zmx.harness.zmxPath)
        self.zmx = zmx
        sqlite = try makeWorkspaceSQLiteBridgeFixture(workspaceId: workspaceId)
        let datastore = try preparedWorkspaceSQLiteDatastore(from: sqlite.backend)
        store = WorkspaceStore(
            identityAtom: WorkspaceIdentityAtom(workspaceId: workspaceId), sqliteDatastore: datastore,
            startsObserving: false)
        renderer = ApprovedTerminalRendererFixture(zmx: zmx)
        let viewRegistry = ViewRegistry()
        let windows = WindowLifecycleAtom()
        windows.recordTerminalContainerBounds(CGRect(x: 0, y: 0, width: 1000, height: 600))
        coordinator = WorkspaceSurfaceCoordinator(
            store: store, viewRegistry: viewRegistry, runtime: SessionRuntime(store: store), surfaceManager: renderer,
            terminalSurfaceCommandDispatcher: AppTerminalFixtureSurfaceCommands(),
            terminalSurfaceOperations: makeAppTerminalFixtureMountOperations(surfaceManager: renderer),
            runtimeRegistry: RuntimeRegistry(), windowLifecycleStore: windows,
            ipcLifecycle: .testUnavailable, bridgePaneAttendance: BridgePaneAttendanceAtom())
        coordinator.sessionConfig = SessionConfiguration(
            isEnabled: true, zmxPath: zmxPath, zmxDir: zmx.harness.zmxDir,
            healthCheckInterval: 30, maxCheckpointAge: 60)
        executor = WorkspaceActionExecutor(coordinator: coordinator, store: store)
        actionControl = AgentStudioIPCActionControlAdapter(
            layout: AgentStudioIPCLayoutAdapter(
                workspaceStore: store, windowLifecycleReader: WorkspaceWindowLifecycleReader(lifecycleStore: windows),
                paneFocusControl: NoPaneFocus(), workspaceActionExecutor: executor),
            recovery: AgentStudioIPCRecoveryAdapter(
                surfaceCoordinator: coordinator, workspaceActionExecutor: executor,
                resumeCandidateStore: PaneResumeCandidateStore(datastore: datastore),
                resolveColdResume: resolveColdResume))
        let clock = TestPushClock()
        broker = ActionApprovalBroker(
            grantLedger: IPCTimedGrantLedger(clock: clock), clock: clock,
            actionDidSettle: { [notices] settlement in
                if case .receipt(let receipt) = settlement { notices.record(receipt.result) }
            })
    }

    func installRecoveryRuntime() async -> ScrollbackStore {
        let scrollback = ScrollbackStore(
            directoryURL: URL(fileURLWithPath: zmx.harness.scratchHomeDirectory).appending(path: "restore-scrollback"))
        coordinator.scrollbackStore = scrollback
        let router = TerminalActivityRouter(
            bus: EventBus<RuntimeEnvelope>(), activityAtom: TerminalActivityAtom(),
            callbackHandlingAccess: { nil }, projector: TerminalActivityProjector(),
            surfaceIDForPaneID: { _ in nil }, lastOutputLineReader: { _ in .surfaceStale })
        coordinator.terminalActivityRouter = router
        await router.start()
        return scrollback
    }

    struct LaunchRequest {
        let parameters: IPCPaneStartParams
        let workingDirectory: URL
        let proofFile: URL
        let argumentWitness: String
    }

    func launchRequest(label: String, placement: IPCPanePlacement? = nil) throws -> LaunchRequest {
        let directory = URL(fileURLWithPath: zmx.harness.scratchHomeDirectory, isDirectory: true)
            .appendingPathComponent("\(label) cwd's witness", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let nonce = "argument \(UUIDv7.generate().uuidString) '"
        let parameters = IPCPaneStartParams(
            placement: placement ?? .newTab(workspaceId: workspaceId), cwd: directory.path,
            launch: .command(
                executable: "/bin/sh",
                args: [
                    "-c", "pwd -P > observed-command; printf '%s\\n' \"$1\" >> observed-command", "agentstudio-proof",
                    nonce,
                ]),
            label: label, correlationId: UUIDv7.generate())
        return LaunchRequest(
            parameters: parameters, workingDirectory: directory,
            proofFile: directory.appendingPathComponent("observed-command"),
            argumentWitness: nonce)
    }

    func approve<Result: Encodable & Sendable>(
        targets: [IPCReviewedActionTarget], correlationId: UUID,
        beforeApproval: @escaping @MainActor @Sendable (IPCApprovalPromptModel) -> Void,
        execute: @escaping @Sendable () async -> Result
    ) async throws -> ActionApprovalBroker.Receipt {
        let prompt = try #require(
            AppIPCBuiltInMethodRegistrations.actionReviewPrompt(targets: targets, coveringGrant: false))
        let requester = ActionApprovalBroker.Requester(
            claim: nil, originPaneId: nil, sessionKey: nil, label: "Terminal action fixture")
        let submission = ActionApprovalBroker.Submission(
            correlationId: correlationId, payload: Data(correlationId.uuidString.utf8), requester: requester,
            prompt: prompt)
        return try await broker.submitOrAwaitApproval(
            submission,
            onPending: { [broker] prompt, _ in
                guard case .pending = await broker.status(correlationId: correlationId, requester: requester) else {
                    Issue.record("The reviewed terminal request was never pending")
                    await broker.shutdown()
                    return
                }
                await beforeApproval(prompt)
                do {
                    let decision = try await broker.resolve(requestId: prompt.requestId, decision: .approveOnce)
                    if decision != .approveOnce { await broker.shutdown() }
                } catch {
                    Issue.record("Pending terminal request failed to resolve: \(error)")
                    await broker.shutdown()
                }
            },
            execute: { try await JSONRPCCodec.encodeJSONValue(execute()) })
    }

    func decode<Result: Decodable>(_ receipt: ActionApprovalBroker.Receipt, as type: Result.Type) throws -> Result {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(receipt.result))
    }

    func persistedPanes() throws -> [WorkspaceCoreRepository.PaneRecord] {
        try sqlite.coreRepository.fetchPaneGraph(workspaceId: workspaceId).panes
    }

    func finish() async {
        await broker.shutdown()
        await executor.stopAcceptingCommandsAndDrain()
        await renderer.joinLaunches()
        await coordinator.shutdown()
        await coordinator.terminalActivityRouter?.stop()
    }
}

@MainActor
private final class NoPaneFocus: PaneFocusAppControlling {
    func focusPane(_ paneId: UUID) async throws {
        Issue.record("Starting a terminal unexpectedly invoked pane focus")
        throw PaneFocusAppControlError.validationRejected
    }
}

final class ApprovedTerminalCompletionRecorder: Sendable {
    private let recorded = Mutex<[JSONValue]>([])

    var results: [JSONValue] { recorded.withLock { $0 } }

    func record(_ result: JSONValue) {
        recorded.withLock { $0.append(result) }
    }
}
