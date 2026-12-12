import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioSessions
import AgentStudioTerminal
import Foundation

/// App joins the existing owners; each owner retains its own decisions and state.
struct SessionsPaneContextComposition: Sendable {
    struct Inputs: Sendable {
        let datastore: WorkspaceSQLiteDatastoreActor
        let directory: PaneContextMembershipDirectory
        let workspaceId: UUID
        let clock: any Clock<Duration> & Sendable
        let wallNow: @Sendable () -> Date
        let limits: SessionsIngestionLimits
        let paneViewedMailbox: SessionsPaneViewedMailbox
        let presentationAtom: PaneContextPresentationAtom
        var statusReconciliation: PaneStatusReconciliationProjector?
        var presentationApplyMeasurement: PaneContextPresentationApplyMeasurement = .init()
        var presentationApplyProbe: @Sendable (PaneContextPresentationApplySnapshot) -> Void = { _ in }
        var performanceTraceRecorder: AgentStudioPerformanceTraceRecorder?
        var ingestionProbe: SessionsIngestionProbe = { _ in }
        var statusSink: (@MainActor @Sendable ([PaneId: SessionStatusPublication]) async -> Void)?
        var statusApplyMeasurement: SessionStatusApplyMeasurement = .init()
        var statusApplyProbe: @Sendable (SessionStatusApplySnapshot) -> Void = { _ in }
        var activityClock: PaneActivityClock?
        var resumedSessionStartSink: (@Sendable (UUID, String, String) async -> Void)?
        var terminalLeaderReader: (any PaneTerminalLeaderReading)?
        var processChainReader: (any ProcessChainReading)?
        var messageActionRunner: @Sendable (MessageActionContext) async -> MessageActionResult = { _ in
            .unavailable(.databaseUnavailable)
        }
    }

    let ingestion: SessionsIngestion
    let paneContextService: PaneContextService
    let liveSessionsAdapter: AgentStudioIPCSessionsAdapter
    let paneContextIPCAdapter: AgentStudioIPCPaneContextAdapter
    let presentationLane: PaneContextPublicationLane
    let terminalLeaders: any PaneTerminalLeaderReading
    private let bridge: PaneContextSessionsBridge

    static func make(inputs: Inputs) -> Self {
        let directory = inputs.directory
        let presentationLane =
            inputs.statusReconciliation?.publicationLane
            ?? makePresentationLane(
                directory: directory, workspaceId: inputs.workspaceId, atom: inputs.presentationAtom,
                measurement: inputs.presentationApplyMeasurement, traceRecorder: inputs.performanceTraceRecorder,
                applyProbe: inputs.presentationApplyProbe)
        let bridge = PaneContextSessionsBridge()
        let terminalLeaders = inputs.terminalLeaderReader ?? AppPaneTerminalLeaderReader(datastore: inputs.datastore)
        let processes = inputs.processChainReader ?? DarwinProcessChainReader()
        let ingestion = SessionsIngestion(
            repository: SessionsRepository(
                sqliteAccess: WorkspaceSessionsSQLiteAccess(datastore: inputs.datastore),
                performanceTraceRecorder: inputs.performanceTraceRecorder),
            limits: inputs.limits, probe: inputs.ingestionProbe, paneViewedMailbox: inputs.paneViewedMailbox,
            statusSink: inputs.statusSink,
            beforeStatusPublication: inputs.statusReconciliation.map { projector in
                { @Sendable batch in await projector.receiveSessionStatus(batch) }
            },
            openAskSource: bridge,
            sessionEnded: { generation in await bridge.sessionEnded(bindingGenerationId: generation) },
            statusApplyMeasurement: inputs.statusApplyMeasurement, statusApplyProbe: inputs.statusApplyProbe,
            terminalLeaderReader: terminalLeaders)
        let service = PaneContextService(
            sqliteAccess: WorkspacePaneContextSQLiteAccess(datastore: inputs.datastore), clock: inputs.clock,
            wallNow: inputs.wallNow, membership: inputs.directory,
            currentBindingGeneration: PaneContextSessionsBridge.currentBindingGeneration,
            sessionSummary: { paneId in try await bridge.sessionSummary(paneId: paneId) },
            openAskSink: { update in await bridge.receiveOpenAskSummary(update) },
            presentationLane: presentationLane, ownsPresentationLane: inputs.statusReconciliation == nil,
            actionRunner: inputs.messageActionRunner)
        let ownerPaneLookup: @Sendable (PaneId) -> PaneId? = { directory.ownerPaneId(for: $0) }
        let remoteAttribution = CodexRemotePaneAttribution(
            directory: directory, workspaceId: inputs.workspaceId, terminalLeaders: terminalLeaders,
            processes: processes, ingestion: ingestion)
        let composition = Self(
            ingestion: ingestion, paneContextService: service,
            liveSessionsAdapter: AgentStudioIPCSessionsAdapter(
                ingestion: ingestion, now: inputs.wallNow,
                activityClock: inputs.activityClock, ownerPaneLookup: ownerPaneLookup,
                performanceTraceRecorder: inputs.performanceTraceRecorder,
                resumedSessionStartSink: inputs.resumedSessionStartSink,
                processChainReader: processes, codexRemoteAttribution: remoteAttribution),
            paneContextIPCAdapter: AgentStudioIPCPaneContextAdapter(
                service: service, ingestion: ingestion, performanceTraceRecorder: inputs.performanceTraceRecorder,
                codexRemoteAttribution: remoteAttribution),
            presentationLane: presentationLane, terminalLeaders: terminalLeaders, bridge: bridge
        )
        composition.connect()
        return composition
    }

    private func connect() {
        bridge.connect(service: paneContextService, ingestion: ingestion)
    }

    static func makePresentationLane(
        directory: PaneContextMembershipDirectory, workspaceId: UUID, atom: PaneContextPresentationAtom,
        measurement: PaneContextPresentationApplyMeasurement = .init(),
        traceRecorder: AgentStudioPerformanceTraceRecorder?,
        applyProbe: @escaping @Sendable (PaneContextPresentationApplySnapshot) -> Void = { _ in }
    ) -> PaneContextPublicationLane {
        let mailbox = PaneContextPublicationMailbox(
            isPresent: { directory.contains(paneID: $0.uuid, inWorkspace: workspaceId) })
        return PaneContextPublicationLane(
            mailbox: mailbox,
            sink: { batch in
                let began = ContinuousClock.now
                atom.apply(batch)
                measurement.recordHeldDuration(began.duration(to: ContinuousClock.now))
            },
            measurement: measurement,
            probe: { snapshot in
                traceRecorder?.recordDuration(
                    .paneContextPresentationApply, duration: snapshot.heldDuration,
                    attributes: [
                        "agentstudio.pane_context.computed_count": .int(snapshot.counts.computed),
                        "agentstudio.pane_context.equal_suppressed_count": .int(snapshot.counts.suppressed),
                        "agentstudio.pane_context.coalesced_count": .int(snapshot.counts.coalesced),
                        "agentstudio.pane_context.batch_size": .int(snapshot.batchSize),
                        "agentstudio.pane_context.main_actor_total_ms": .double(
                            AgentStudioPerformanceTraceRecorder.milliseconds(from: snapshot.totalHeldDuration)),
                        "agentstudio.pane_context.main_actor_max_ms": .double(
                            AgentStudioPerformanceTraceRecorder.milliseconds(from: snapshot.maximumHeldDuration)),
                    ])
                applyProbe(snapshot)
            })
    }

    /// The caller joins spool and socket handlers before stopping this assembly.
    func shutdown() async {
        await paneContextService.stop()
        await ingestion.finish()
    }
}
