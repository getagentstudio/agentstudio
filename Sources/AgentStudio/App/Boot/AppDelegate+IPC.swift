import AgentStudioAppIPC
import AgentStudioCLIStore
import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSessions
import AgentStudioTerminal
import CryptoKit
import Foundation
import Security

/// Why optional App IPC did not start. Agent IPC v2 R-25 keeps IPC
/// unavailable without retry when its release edges or optional work fail;
/// `app.ipc.start` records which, so the unavailability is explicit.
enum AppIPCStartUnavailability: String, Equatable, Sendable {
    case firstFrameCancelled = "first_frame_cancelled"
    case firstFrameTimeout = "first_frame_timeout"
    case initializationCancelled = "initialization_cancelled"
    case localStoreUnavailable = "local_store_unavailable"
    case optionalSchemaUnavailable = "optional_schema_unavailable"
    case noActiveWindow = "no_active_window"
    case ipcPathUntrusted = "ipc_path_untrusted"
    case socketInUse = "socket_in_use"
    case serverStartFailed = "server_start_failed"
    case restoreBoundsUnavailable = "restore_bounds_unavailable"

    /// Names the server-start failures the owner can act on; anything else
    /// stays `server_start_failed`.
    init(serverStartError error: any Error) {
        switch error {
        case let layoutError as AppIPCLayoutError where layoutError.reason == .noActiveWindow:
            self = .noActiveWindow
        case is AgentStudioIPCFilesystemTrustError:
            self = .ipcPathUntrusted
        case let serverError as AgentStudioAppIPCServerError where serverError.reason == .liveSocketAlreadyExists:
            self = .socketInUse
        default:
            self = .serverStartFailed
        }
    }
}

@MainActor
enum AppIPCDeferredInitialization {
    /// Runs `initialization` after the first interactive frame. Returns why it
    /// did not start or complete, or `nil` after normal completion.
    @discardableResult
    static func run(
        windowLifecycleStore: WindowLifecycleAtom,
        initialization: @escaping @MainActor @Sendable () async -> Void
    ) async -> AppIPCStartUnavailability? {
        switch await windowLifecycleStore.waitUntilFirstInteractiveFramePublished() {
        case .completed:
            break
        case .fallbackTimeout:
            return .firstFrameTimeout
        case .cancelled:
            return .firstFrameCancelled
        }
        guard !Task.isCancelled else { return .firstFrameCancelled }
        await initialization()
        // Preserve cancellation that arrives during optional IPC initialization for the caller to record.
        return Task.isCancelled ? .initializationCancelled : nil
    }

    static func prepareOptionalSchema(
        using datastore: WorkspaceSQLiteDatastoreActor
    ) async -> Bool {
        guard case .ready = await datastore.prepareOptionalApplicationLocalSchema() else {
            return false
        }
        return !Task.isCancelled
    }
}

extension AppDelegate {
    func installAppIPCIdentityAuthority(datastore: WorkspaceSQLiteDatastoreActor) {
        let runtimeID = UUIDv7.generate()
        let paths = AgentStudioIPCPathResolver().paths(
            rootDirectory: AppDataPaths.rootDirectory(),
            socketDirectory: Self.appIPCSocketDirectory()
        )
        let repository = IPCContinuityRepository(datastore: datastore)
        let resolver = IPCContinuityCredentialResolver(repository: repository)
        let directory = atomStore.core.workspacePaneGraph.paneContextMembershipDirectory
        let registry = AgentStudioIPCPrincipalRegistry(
            runtimeId: runtimeID,
            credentialResolver: resolver,
            canonicalPaneMembership: { paneID, workspaceID in
                directory.contains(paneID: paneID, inWorkspace: workspaceID)
            }
        )
        appIPCRuntimeID = runtimeID
        appIPCPaths = paths
        appIPCDebugCredentialEscrowURL = Self.appIPCDebugCredentialEscrowURL()
        appIPCContinuityRepository = repository
        appIPCCredentialResolver = resolver
        appIPCPrincipalRegistry = registry
        paneIPCIdentityOwner = PaneIPCIdentityOwner(
            principalRegistry: registry,
            socketURL: paths.socketURL,
            cliStoreURL: paths.cliStoreURL,
            cliStoreChannel: cliStoreChannel,
            cliExecutableURL: Bundle.main.bundleURL
                .appending(path: "Contents/Helpers/agentstudio"),
            canonicalPaneMembership: { paneID, workspaceID in
                directory.contains(paneID: paneID, inWorkspace: workspaceID)
            }
        )
    }

    func appIPCWorkspaceSurfaceLifecycle() -> WorkspaceSurfaceIPCLifecycle {
        let paneIPCIdentityOwner = paneIPCIdentityOwner!
        return WorkspaceSurfaceIPCLifecycle(
            environment: { paneID, workspaceID in
                paneIPCIdentityOwner.terminalEnvironment(paneID: paneID, workspaceID: workspaceID)
            },
            invalidatePaneIDs: { [weak self] paneIDs in
                for paneID in paneIDs {
                    if let server = self?.appIPCServer {
                        server.invalidatePrincipals(boundToPaneId: paneID.uuidString)
                    } else {
                        self?.appIPCPrincipalRegistry.invalidatePrincipals(boundToPaneId: paneID.uuidString)
                    }
                }
            },
            finalRevokePaneIDs: { [weak self] paneIDs in
                for paneID in paneIDs {
                    if let server = self?.appIPCServer {
                        server.finalRevokePrincipals(boundToPaneID: paneID)
                    } else {
                        self?.appIPCPrincipalRegistry.finalRevokePane(paneID)
                    }
                }
            }
        )
    }

    func scheduleAppIPCInitialization() {
        guard appIPCServer == nil, appIPCInitializationTask == nil else { return }
        let windowLifecycleStore = windowLifecycleStore!
        let readiness = restoreResumeReadiness
        appIPCInitializationTask = Task { @MainActor [weak self] in
            let unavailability = await AppIPCDeferredInitialization.run(
                windowLifecycleStore: windowLifecycleStore
            ) { [weak self] in
                guard let self else {
                    await readiness.shutdown()
                    return
                }
                _ = await self.startAppIPCServer()
            }
            if let unavailability {
                await readiness.shutdown()
                self?.recordAppIPCStart(unavailable: unavailability)
            }
        }
    }

    /// Records `app.ipc.start`: started, or unavailable with its reason.
    func recordAppIPCStart(unavailable reason: AppIPCStartUnavailability? = nil) {
        guard !didRecordAppIPCStartOutcome else {
            appLogger.warning("Ignoring duplicate app.ipc.start outcome")
            return
        }
        didRecordAppIPCStartOutcome = true
        startupTraceRecorder.recordAppStartup(
            "app.ipc.start",
            phase: "app_ipc",
            outcome: reason == nil ? "started" : "unavailable",
            attributes: reason.map { ["agentstudio.app.ipc.start.reason": .string($0.rawValue)] } ?? [:]
        )
    }

    @discardableResult
    func startAppIPCServer() async -> AppIPCStartUnavailability? {
        guard appIPCServer == nil else { return nil }
        guard let workspaceSQLiteDatastore else {
            appLogger.warning("App IPC server skipped: local SQLite is unavailable")
            await restoreResumeReadiness.shutdown()
            recordAppIPCStart(unavailable: .localStoreUnavailable)
            return .localStoreUnavailable
        }
        guard await AppIPCDeferredInitialization.prepareOptionalSchema(using: workspaceSQLiteDatastore) else {
            appLogger.warning("App IPC server skipped: optional local schema is unavailable")
            await restoreResumeReadiness.shutdown()
            // A cancelled attempt is a shutdown, not an unavailable store.
            if !Task.isCancelled {
                recordAppIPCStart(unavailable: .optionalSchemaUnavailable)
                return .optionalSchemaUnavailable
            }
            return .initializationCancelled
        }
        replayBootRestoreRetirements()
        guard appIPCServer == nil else { return nil }
        guard let sessionsComposition = await prepareAppIPCSessionsPaneContext(datastore: workspaceSQLiteDatastore)
        else {
            await restoreResumeReadiness.shutdown()
            return .initializationCancelled
        }

        let approvalPort = AgentStudioIPCHumanApprovalPort()
        do {
            guard
                let composition = try await makeAppIPCServer(
                    sessionsComposition: sessionsComposition, datastore: workspaceSQLiteDatastore,
                    approvalPort: approvalPort)
            else {
                if appIPCServer == nil { await restoreResumeReadiness.shutdown() }
                return Task.isCancelled ? .initializationCancelled : nil
            }
            try composition.server.start()
            appIPCServer = composition.server
            appIPCHumanApprovalPort = approvalPort
            approvalPort.startPublishing(server: composition.server, presentation: atomStore.agentApprovalPresentation)
            approvalPort.startNativeRequestPublishing(service: sessionsComposition.paneContextService)
            if !(await Self.prepareAppCLIOrderingStore(
                at: composition.server.paths.cliStoreURL, channel: cliStoreChannel))
            {
                appLogger.warning("App CLI ordering store unavailable; title and Agent Line writes may be refused")
            }
            appLogger.info("App IPC server started at \(composition.socketURL.path, privacy: .private)")
            publishDebugCredentialEscrow(socketURL: composition.socketURL)
            await startPaneCLIOutboxDrain(sessionsComposition: sessionsComposition, datastore: workspaceSQLiteDatastore)
            recordAppIPCStart()
            return nil
        } catch {
            appLogger.warning(
                "App IPC server failed to start: \(error.localizedDescription, privacy: .private)")
            await restoreResumeReadiness.shutdown()
            if !Task.isCancelled {
                let reason = AppIPCStartUnavailability(serverStartError: error)
                recordAppIPCStart(unavailable: reason)
                return reason
            }
            return .initializationCancelled
        }
    }

    /// Old pane shells discover this channel's shared store through the published IPC runtime.
    @concurrent nonisolated private static func prepareAppCLIOrderingStore(
        at url: URL, channel: CLIStoreChannel
    ) async -> Bool {
        do {
            let writer = try CLIStore.openWriter(url: url, channel: channel).get()
            try writer.close()
            return true
        } catch {
            return false
        }
    }

    /// Only a debug app whose launcher named an escrow file hands out a reusable
    /// credential, and only after the socket is listening: the raw value reaches
    /// disk with the endpoint that accepts it. The credential lives in the
    /// principal registry's memory and is never persisted. A failed handover
    /// leaves debug authentication unavailable; it never falls back to the
    /// separate unsafe no-auth composition.
    private func publishDebugCredentialEscrow(socketURL: URL) {
        guard Self.compiledAppIPCChannel() == .debug,
            let escrowURL = appIPCDebugCredentialEscrowURL
        else { return }
        var credentialBytes = Data(count: 32)
        let generatedCredential = credentialBytes.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, baseAddress)
        }
        guard generatedCredential == errSecSuccess else {
            appLogger.warning("Debug IPC credential unavailable: random generation failed")
            return
        }
        let token = credentialBytes.base64EncodedString()
        let generationID = appIPCPrincipalRegistry.installDiagnosticCredential(
            verifierSHA256: Data(SHA256.hash(data: Data(token.utf8)))
        )
        do {
            try AgentStudioIPCFilesystem.writeDebugCredentialEscrow(
                IPCDebugCredentialEscrowDocument(
                    runtimeId: appIPCRuntimeID,
                    socketPath: socketURL.path,
                    token: token
                ),
                to: escrowURL
            )
        } catch {
            appIPCPrincipalRegistry.revokeDiagnosticCredential()
            appLogger.warning(
                """
                Debug IPC credential unavailable: escrow handover failed for generation \
                \(generationID, privacy: .public)
                """
            )
        }
    }

    private func retireDebugCredentialEscrow() {
        appIPCPrincipalRegistry?.revokeDiagnosticCredential()
        guard let escrowURL = appIPCDebugCredentialEscrowURL else { return }
        AgentStudioIPCFilesystem.removeDebugCredentialEscrow(at: escrowURL)
    }

    /// Notifications the CLI queued while this app was unreachable are admitted
    /// once IPC is listening and ingestion is prepared. The drain is detached and
    /// awaited nowhere, so no startup, terminal or zmx path waits on it.
    func startPaneCLIOutboxDrain(
        sessionsComposition: SessionsPaneContextComposition, datastore: WorkspaceSQLiteDatastoreActor
    ) async {
        guard paneCLIOutboxDrainTask == nil else { return }
        guard let storeURL = appIPCPaths?.cliStoreURL else {
            await restoreResumeReadiness.shutdown()
            return
        }
        let noticeAdmission = sessionsComposition.paneContextIPCAdapter
        let sqliteAccess = WorkspaceSessionsSQLiteAccess(datastore: datastore)
        let channel = cliStoreChannel
        let readiness = restoreResumeReadiness
        let ingestion = sessionsComposition.ingestion
        let workspaceId = store.identityAtom.workspaceId
        let evidenceRepository =
            restoreReportEvidenceRepository
            ?? SQLitePaneForegroundEvidenceRepository(
                access: WorkspaceForegroundEvidenceSQLiteAccess(datastore: datastore),
                observerLaunchId: UUIDv7.generate())
        restoreReportEvidenceRepository = evidenceRepository
        let restoreEvidence = ClosedAppRestoreEvidenceParticipant(repository: evidenceRepository)
        let performanceRecorder = performanceTraceRecorder
        let telemetry = AgentStudioIPCAgentAuthorizationTelemetry(performanceTraceRecorder: performanceRecorder)
        // Intake and catalog construction run off MainActor; the app only reads
        // the CLI file and its cursor uses the existing application-local writer.
        // swiftlint:disable:next no_task_detached
        paneCLIOutboxDrainTask = Task.detached(priority: .utility) {
            let drain = await PaneCLIOutboxDrain.makeAndDrainForLaunch(
                storeURL: storeURL, readiness: readiness, clock: ContinuousClock(),
                makeDrain: {
                    let drain = try PaneCLIOutboxDrain(
                        admission: noticeAdmission, sqliteAccess: sqliteAccess,
                        expectedChannel: channel, performanceTraceRecorder: performanceRecorder, ingestion: ingestion,
                        restoreEvidence: restoreEvidence,
                        paneExists: { try await datastore.persistedPaneIds(workspaceId: workspaceId).contains($0) },
                        refusalProbe: { reason in
                            telemetry.recordOfflineNoticeRefusal(reason: reason)
                        })
                    return drain
                },
                reportSink: { report in
                    guard report.hasWork else { return }
                    appLogger.info(
                        "Offline outbox admitted \(report.admittedEntryCount, privacy: .public) refused \(report.refusedEntryCount, privacy: .public) malformed \(report.malformedEntryCount, privacy: .public) retryable \(report.retryableEntryCount, privacy: .public)"
                    )
                })
            if drain == nil { appLogger.warning("Offline outbox intake unavailable") }
            return drain
        }
    }

    /// The owner composition is built with the IPC server, not on the first-frame
    /// or terminal paths. Existing bindings remain available for lazy restoration.
    private func prepareAppIPCSessionsPaneContext(
        datastore: WorkspaceSQLiteDatastoreActor
    ) async -> SessionsPaneContextComposition? {
        if let existing = appIPCSessionsPaneContextComposition { return existing }
        let statusAtom = atomStore.sessionStatus
        let viewedMailbox = atomStore.sessionsPaneViewedMailbox
        let applyMeasurement = SessionStatusApplyMeasurement()
        let traceRecorder = performanceTraceRecorder
        let messageActions = PaneContextMessageActionRunner.make(
            store: store, editorPreference: atomStore.editorPreference, dispatcher: commandDispatcherForBoot())
        let composition = SessionsPaneContextComposition.make(
            inputs: .init(
                datastore: datastore,
                directory: atomStore.core.workspacePaneGraph.paneContextMembershipDirectory,
                workspaceId: store.identityAtom.workspaceId,
                clock: ContinuousClock(), wallNow: { Date() },
                limits: .init(
                    maximumPendingPerPane: AppPolicies.Sessions.maximumPendingIngestionPerPane,
                    maximumPendingGlobal: AppPolicies.Sessions.maximumPendingIngestionGlobal
                ),
                // Ingestion statistics carry a raw pane UUID, which the OTLP scrub
                // rules exclude. Counts reach no sink until a scrubbed probe exists.
                paneViewedMailbox: viewedMailbox,
                presentationAtom: atomStore.paneContextPresentation,
                statusReconciliation: workspaceSurfaceCoordinator?.paneStatusReconciliation,
                performanceTraceRecorder: traceRecorder,
                ingestionProbe: { _ in },
                statusSink: { batch in
                    let began = ContinuousClock.now
                    statusAtom.apply(batch)
                    applyMeasurement.recordHeldDuration(began.duration(to: ContinuousClock.now))
                },
                statusApplyMeasurement: applyMeasurement,
                statusApplyProbe: { snapshot in
                    traceRecorder?.recordDuration(
                        .sessionsStatusApply, duration: snapshot.heldDuration,
                        attributes: [
                            "agentstudio.sessions.computed_count": .int(snapshot.counts.computed),
                            "agentstudio.sessions.equal_suppressed_count": .int(snapshot.counts.suppressed),
                            "agentstudio.sessions.coalesced_count": .int(snapshot.counts.coalesced),
                            "agentstudio.sessions.batch_size": .int(snapshot.batchSize),
                            "agentstudio.sessions.main_actor_total_ms": .double(
                                AgentStudioPerformanceTraceRecorder.milliseconds(from: snapshot.totalHeldDuration)),
                            "agentstudio.sessions.main_actor_max_ms": .double(
                                AgentStudioPerformanceTraceRecorder.milliseconds(from: snapshot.maximumHeldDuration)),
                        ])
                },
                activityClock: paneActivityClock,
                resumedSessionStartSink: terminalActivityRouter?.resumedSessionStartSink,
                terminalLeaderReader: appIPCTerminalLeaderReader,
                processChainReader: appIPCProcessChainReader,
                messageActionRunner: { await messageActions.run($0) })
        )
        guard !Task.isCancelled else {
            await composition.shutdown()
            return nil
        }
        workspaceSurfaceCoordinator?.sessionsPaneViewedMailbox = viewedMailbox
        workspaceSurfaceCoordinator?.sessionsIngestion = composition.ingestion
        workspaceSurfaceCoordinator?.paneContextService = composition.paneContextService
        let ingestion = composition.ingestion
        appIPCPaneContextUIAdapter = PaneContextUIAdapter(
            service: composition.paneContextService,
            readLiveSession: { pane in
                guard let result = try? await ingestion.readSessionStatus(paneId: pane.uuid),
                    case .live(let summary) = result
                else { return nil }
                return summary
            })
        appIPCSessionsPaneContextComposition = composition
        if let bindings = appPaneContextPopoverBindings { await bindings.serviceDidChange().value }
        return composition
    }

    private func finishAppIPCSessionsPaneContext() async {
        guard let composition = appIPCSessionsPaneContextComposition else { return }
        appIPCSessionsPaneContextComposition = nil
        workspaceSurfaceCoordinator?.sessionsIngestion = nil
        workspaceSurfaceCoordinator?.paneContextService = nil
        appIPCPaneContextUIAdapter = nil
        if let bindings = appPaneContextPopoverBindings { await bindings.serviceDidChange().value }
        await composition.shutdown()
    }

    /// Ends IPC ingress and nothing else. No durable write happens here and
    /// nothing waits for one, so this runs before the workspace flush: it
    /// closes the window in which a late `command.execute` or Bridge open could
    /// mutate state the flush has already written. The escrow file only names
    /// the socket, so it is retired here too.
    func stopAcceptingAppIPCConnections() async {
        await restoreResumeReadiness.shutdown()
        if !launchRestoreObservationState.didComplete {
            recordAppIPCStart(unavailable: .restoreBoundsUnavailable)
        }
        let initializationTask = appIPCInitializationTask
        initializationTask?.cancel()
        await initializationTask?.value
        appIPCInitializationTask = nil
        retireDebugCredentialEscrow()
        appIPCServer?.stopAcceptingConnections()
    }

    /// The durable half, which runs after the workspace flush. It writes
    /// through the same serialized workspace datastore actor the offline outbox
    /// drain admits through, so the outbox drain is cancelled and joined before
    /// this waits on anything else. In-flight connection handlers are joined
    /// next, before the
    /// credential drain: a handler mid-request can still enqueue persistence
    /// work (`auth.login`'s `schedulePersistence` call, for one), and the
    /// drain only waits for what is already queued when it starts. Joining
    /// first is what makes every handler-originated write visible to this
    /// drain, not an afterthought to it.
    ///
    /// Requires `stopAcceptingAppIPCConnections()` to have already run:
    /// `joinConnectionHandlers()`'s own precondition is that callers close
    /// connections first, which is what unblocks a handler parked on the
    /// socket. This does not re-call `stopAcceptingConnections()` as a
    /// safety net — it queues new credential persistence via
    /// `beginGracefulShutdownAndSnapshotUnsavedCredentials()`, and nothing
    /// after this point drains it.
    func drainAppIPCCredentialPersistence() async {
        let outboxDrainTask = paneCLIOutboxDrainTask
        outboxDrainTask?.cancel()
        paneCLIOutboxDrainTask = nil
        _ = await outboxDrainTask?.value
        guard let server = appIPCServer else {
            appIPCPrincipalRegistry?.shutdown()
            await finishAppIPCSessionsPaneContext()
            appLogger.info("App IPC shutdown completed without a published server or durable drain")
            return
        }
        await server.joinConnectionHandlers()
        await appIPCNativeRequestBroker?.stop()
        appIPCNativeRequestBroker = nil
        await appIPCHumanApprovalPort?.finishPublishing()
        appIPCHumanApprovalPort = nil
        let result = await server.drainCredentialPersistence()
        appIPCServer = nil
        await finishAppIPCSessionsPaneContext()
        if result.failedOperationCount > 0 {
            appLogger.warning(
                "App IPC credential persistence drain completed with \(result.failedOperationCount) failures"
            )
        }
    }

    private func makeAppIPCServer(
        sessionsComposition: SessionsPaneContextComposition,
        datastore: WorkspaceSQLiteDatastoreActor,
        approvalPort: AgentStudioIPCHumanApprovalPort
    ) async throws -> (server: AgentStudioAppIPCServer, socketURL: URL)? {
        let runtimeId = appIPCRuntimeID!
        let accessMode = Self.appIPCAccessMode()
        let paths = appIPCPaths!
        let windowLifecycleReader = WorkspaceWindowLifecycleReader(lifecycleStore: windowLifecycleStore)
        guard mainWindowController?.acceptsIPCCommands == true else {
            throw AppIPCLayoutError(reason: .noActiveWindow)
        }
        let commandPort = AgentStudioIPCCommandAdapter(
            workspaceId: store.identityAtom.workspaceId,
            channel: appIPCServerChannel,
            targetAuthorizer: WorkspaceDurableTargetAuthorizationPort(workspaceStore: store),
            shellCommandHandler: self,
            commandDispatcher: commandDispatcherForBoot()
        )
        let commandCatalogProjectionInputs = commandPort.commandCatalogProjectionInputs()
        let paneClaimDirectory = atomStore.core.workspacePaneGraph.paneContextMembershipDirectory
        let layoutPort = makeAppIPCLayoutPort(windowLifecycleReader: windowLifecycleReader)
        let recoveryPort = AgentStudioIPCRecoveryAdapter(
            surfaceCoordinator: workspaceSurfaceCoordinator,
            workspaceActionExecutor: executor,
            resumeCandidateStore: PaneResumeCandidateStore(datastore: datastore),
            resolveColdResume: makeColdResumePlanResolution())
        let nativeRequests = makeNativeRequestBroker(
            sessionsComposition: sessionsComposition, directory: paneClaimDirectory)
        let ports = AgentStudioAppIPCPorts(
            queryPort: makeAppIPCQueryPort(
                runtimeId: runtimeId, accessMode: accessMode, windowLifecycleReader: windowLifecycleReader,
                recoveryPort: recoveryPort),
            layoutPort: layoutPort,
            runtimePort: AgentStudioIPCRuntimeAdapter(
                workspaceStore: store,
                runtimeRegistry: workspaceSurfaceCoordinator.runtimeRegistry,
                commandDispatcher: workspaceSurfaceCoordinator
            ),
            bridgePort: AgentStudioIPCBridgeAdapter(
                workspaceStore: store,
                viewRegistry: viewRegistry,
                actionExecutor: executor
            ),
            commandPort: commandPort,
            uiPresentationPort: AgentStudioIPCUIPresentationAdapter(
                presenter: self,
                targetAuthorizer: WorkspaceDurableTargetAuthorizationPort(workspaceStore: store)
            ),
            windowRenderPort: AgentStudioIPCWindowRenderAdapter(
                owner: self, rendersDirectory: paths.rootDirectory.appendingPathComponent("renders", isDirectory: true)),
            sidebarPort: AgentStudioIPCSidebarAdapter(
                repoPrefs: atomStore.repoExplorerSidebarPrefs,
                sidebarState: atomStore.core.workspaceSidebarState
            ),
            sessionsPort: sessionsComposition.liveSessionsAdapter,
            permissionApprovalPort: approvalPort,
            ownPaneScopePort: WorkspaceOwnPaneScopePort(
                workspaceStore: store, performanceTraceRecorder: performanceTraceRecorder),
            agentAuthorizationTelemetry: AgentStudioIPCAgentAuthorizationTelemetry(
                performanceTraceRecorder: performanceTraceRecorder),
            paneContextPort: sessionsComposition.paneContextIPCAdapter,
            paneClaimAdmission: .init(membershipRefusal: { [paneClaimDirectory] claim in
                switch paneClaimDirectory.claimMembership(paneId: claim.paneId, workspaceId: claim.workspaceId) {
                case .live: nil
                case .paneNotFound: .paneNotFound
                case .paneRetired: .paneRetired
                case .otherWorkspace: .otherWorkspace
                }
            }),
            actionControlPort: AgentStudioIPCActionControlAdapter(layout: layoutPort, recovery: recoveryPort),
            nativeRequestsPort: nativeRequests
        )
        let eventBroker = IPCEventBroker()
        guard
            let registry = try await makeAppIPCMethodRegistry(
                runtimeId: runtimeId,
                ports: ports,
                eventBroker: eventBroker,
                commandCatalogProjectionInputs: commandCatalogProjectionInputs
            )
        else { return nil }
        let service = AgentStudioAppIPCService(
            configuration: AgentStudioAppIPCConfiguration(runtimeId: runtimeId, accessMode: accessMode),
            ports: ports,
            methodRegistry: registry,
            eventBroker: eventBroker
        )
        appIPCNativeRequestBroker = nativeRequests
        return (
            AgentStudioAppIPCServer(
                service: service,
                paths: paths,
                channel: appIPCServerChannel,
                principalRegistry: appIPCPrincipalRegistry,
                credentialContinuityPort: appIPCContinuityRepository,
                cliStoreReadThroughPort: AppCLIStoreReadThroughReader(
                    storeURL: paths.cliStoreURL, expectedChannel: cliStoreChannel, datastore: datastore),
                actionApprovalObserver: approvalPort
            ),
            paths.socketURL
        )
    }

    private func makeAppIPCLayoutPort(
        windowLifecycleReader: WorkspaceWindowLifecycleReader
    ) -> AgentStudioIPCLayoutAdapter {
        AgentStudioIPCLayoutAdapter(
            workspaceStore: store,
            windowLifecycleReader: windowLifecycleReader,
            paneFocusControl: self,
            workspaceActionExecutor: executor,
            drawerBrowserShows: DrawerBrowserShows(
                notices: PaneContextDrawerBrowserNotices(service: { [weak self] in
                    self?.workspaceSurfaceCoordinator?.paneContextService
                })))
    }

    private func makeAppIPCQueryPort(
        runtimeId: UUID, accessMode: IPCAccessMode, windowLifecycleReader: WorkspaceWindowLifecycleReader,
        recoveryPort: AgentStudioIPCRecoveryAdapter
    ) -> AgentStudioIPCQueryAdapter {
        AgentStudioIPCQueryAdapter(
            runtimeId: runtimeId, accessMode: accessMode, appVersion: Self.appIPCAppVersion(), workspaceStore: store,
            paneActivityTime: atomStore.core.paneActivityTime, windowLifecycleReader: windowLifecycleReader,
            recoveryAdapter: recoveryPort)
    }

    private func makeNativeRequestBroker(
        sessionsComposition: SessionsPaneContextComposition, directory: PaneContextMembershipDirectory
    ) -> NativeRequestBroker {
        let association = NativeRequestPaneAssociationResolver(
            directory: directory, workspaceId: store.identityAtom.workspaceId,
            terminalLeaders: sessionsComposition.terminalLeaders, processes: appIPCProcessChainReader,
            ingestion: sessionsComposition.ingestion)
        return NativeRequestBroker(
            service: sessionsComposition.paneContextService, processes: appIPCProcessChainReader,
            association: { provider, conversation, principal, peer in
                await association.resolve(
                    provider: provider, conversation: conversation, principal: principal, peer: peer)
            })
    }

    private static let preferredTimedGrantDurationDefaultsKey = "agentApprovals.preferredTimedGrantDurationSeconds"

    func makeAgentApprovalToolbarActions() -> AgentApprovalToolbarActions {
        let defaultsKey = Self.preferredTimedGrantDurationDefaultsKey
        return AgentApprovalToolbarActions(
            submitDecision: { [weak self] requestId, decision in
                guard let port = self?.appIPCHumanApprovalPort else { return }
                Task { await port.submitDecision(requestId: requestId, decision: decision) }
            },
            revokeGrant: { [weak self] grantId in
                guard let port = self?.appIPCHumanApprovalPort else { return }
                Task { await port.revokeGrant(grantId: grantId) }
            },
            dismissAllNotices: { [weak self] in
                guard let port = self?.appIPCHumanApprovalPort else { return }
                Task { await port.dismissAllNotices() }
            },
            goToPane: { [weak self] target in
                self?.commandDispatcherForBoot().dispatch(.focusPane, target: target, targetType: .pane)
            },
            paneExists: { [weak self] target in self?.store?.paneAtom.pane(target) != nil },
            loadPreferredGrantWindow: {
                let stored = UserDefaults.standard.integer(forKey: defaultsKey)
                return IPCActionTimedGrantPolicy.windowOption(forDurationSeconds: stored)
                    ?? IPCActionTimedGrantPolicy.defaultWindow
            },
            savePreferredGrantWindow: { option in
                UserDefaults.standard.set(option.durationSeconds, forKey: defaultsKey)
            },
            submitNativeRequest: { [weak self] id, draft in
                guard let port = self?.appIPCHumanApprovalPort else { return }
                Task { await port.submitNativeRequest(id: id, draft: draft) }
            },
            goToNativeRequestPane: { [weak self] id, pane in
                guard let port = self?.appIPCHumanApprovalPort else { return }
                Task { [weak self] in
                    guard await port.nativeRequestBelongsToPane(id: id, pane: pane) else { return }
                    self?.commandDispatcherForBoot().dispatch(.focusPane, target: pane, targetType: .pane)
                }
            })
    }

    private func makeAppIPCMethodRegistry(
        runtimeId: UUID,
        ports: AgentStudioAppIPCPorts,
        eventBroker: IPCEventBroker,
        commandCatalogProjectionInputs: AppIPCCommandCatalogProjectionInputs
    ) async throws -> AppIPCMethodRegistry? {
        let channel = appIPCServerChannel
        let recognizedCommands = commandCatalogProjectionInputs.recognizedCommands
        let builderInputs = AppIPCDescriptorCatalogBuildInputs(
            builtInCatalogInputs: Self.appIPCBuiltInMethodCatalogInputs(),
            channel: channel,
            commandCatalogProjectionInputs: commandCatalogProjectionInputs
        )
        let descriptorComposition = try await AppIPCDescriptorCatalogBuilder.buildOffMain(inputs: builderInputs)
        // The deferred initializer reports cancellation after this closure returns.
        guard !Task.isCancelled else { return nil }
        guard appIPCServer == nil else { return nil }

        var registrations = try AppIPCBuiltInMethodRegistrations.make(
            inputs: .init(
                catalog: descriptorComposition.builtInCatalog,
                runtimeId: runtimeId,
                ports: ports,
                eventBroker: eventBroker
            )
        )
        registrations += try AppIPCCommandMethodRegistrations.make(
            composition: descriptorComposition.commandComposition,
            port: ports.commandPort
        )
        return try AppIPCMethodRegistry(
            registrations: registrations,
            recognizedCommands: recognizedCommands,
            channel: channel,
            capabilitiesComposition: descriptorComposition.systemCapabilities
        )
    }

    private static func appIPCAppVersion() -> String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private static func appIPCBuiltInMethodCatalogInputs() -> IPCBuiltInMethodCatalogInputs {
        IPCBuiltInMethodCatalogInputs(
            relationships: IPCBuiltInMethodRelationshipInputs(
                paneFocus: .appCommand(identifier: AppCommand.focusPane.rawValue),
                paneClose: .appCommand(identifier: AppCommand.closePane.rawValue),
                drawerToggle: .appCommand(identifier: AppCommand.toggleDrawer.rawValue),
                drawerAddPane: .appCommand(identifier: AppCommand.addDrawerPane.rawValue),
                drawerBrowse: .appCommand(identifier: AppCommand.showDrawerBrowser.rawValue),
                bridgeDiffLoad: .appCommand(identifier: AppCommand.showBridgeReview.rawValue),
                bridgeFileViewOpen: .appCommand(identifier: AppCommand.showBridgeFiles.rawValue)
            ),
            examples: .init(illustrativeIdentifier: UUIDv7.generate())
        )
    }

    /// The channel this build serves. Composition reads `appIPCServerChannel`,
    /// which starts from this value.
    static func compiledAppIPCChannel() -> AgentStudioIPCChannel {
        #if DEBUG
            return .debug
        #else
            switch AppDataPaths.ReleaseChannel.current {
            case .stable:
                return .stable
            case .beta:
                return .beta
            }
        #endif
    }

    private var cliStoreChannel: CLIStoreChannel {
        switch appIPCServerChannel {
        case .stable: .stable
        case .beta: .beta
        case .debug: .debug
        }
    }

    private static func appIPCAccessMode() -> IPCAccessMode {
        #if DEBUG
            if ProcessInfo.processInfo.environment["AGENTSTUDIO_IPC_UNSAFE_NO_AUTH"] == "1" {
                return .unsafeDebug
            }
        #endif
        return .agentStudioOnly
    }

    private static func appIPCDebugCredentialEscrowURL() -> URL? {
        #if DEBUG
            guard
                let rawPath = ProcessInfo.processInfo
                    .environment[IPCDebugCredentialEscrowDocument.environmentVariableName]?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                !rawPath.isEmpty
            else {
                return nil
            }

            return URL(fileURLWithPath: NSString(string: rawPath).expandingTildeInPath)
                .standardizedFileURL
        #else
            return nil
        #endif
    }

    private static func appIPCSocketDirectory() -> URL? {
        #if DEBUG
            guard
                let rawPath = ProcessInfo.processInfo.environment["AGENTSTUDIO_IPC_SOCKET_DIR"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                !rawPath.isEmpty
            else {
                return nil
            }

            return URL(fileURLWithPath: NSString(string: rawPath).expandingTildeInPath)
                .standardizedFileURL
        #else
            return nil
        #endif
    }
}

extension AppDelegate {
    func focusPane(_ paneId: UUID) async throws {
        guard let controller = mainWindowController, controller.acceptsIPCCommands,
            let focusControl = controller.makePaneFocusAppControl(store: store)
        else {
            throw AppIPCLayoutError(reason: .noActiveWindow)
        }
        try await focusControl.focusPane(paneId)
    }
}
