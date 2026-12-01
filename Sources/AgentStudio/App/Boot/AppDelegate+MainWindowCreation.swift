import AgentStudioBridge
import AgentStudioCore
import AgentStudioEditorChooser
import AgentStudioInfrastructure
import AgentStudioRepoExplorer
import AgentStudioSessions
import AppKit

struct AppDelegateMainWindowCreationDependencies {
    let store: WorkspaceStore
    let repoCache: RepoCacheAtom
    let octiconLoader: OcticonLoader
    let commandDispatcher: any AppCommandDispatching
    let resolveCommandCapabilities: RepoExplorerCommandCapabilityResolver
    let executionOwnerIdentities: @MainActor () -> CommandExecutionOwnerIdentities
    let synchronizeRuntimeFocus: @MainActor (UUID?) -> Void
    let executor: WorkspaceActionExecutor
    let workspaceSurfaceCoordinator: WorkspaceSurfaceCoordinator
    let applicationLifecycleMonitor: ApplicationLifecycleMonitor
    let appLifecycleStore: AppLifecycleAtom
    let viewRegistry: ViewRegistry
    let bridgePaneAttendance: BridgePaneAttendanceAtom
    let editorChooser: EditorChooserState
    let repoExplorerSidebarPrefs: RepoExplorerSidebarPrefsAtom
    let performanceTraceRecorder: AgentStudioPerformanceTraceRecorder
    let closeTransitionCoordinator: PaneCloseTransitionCoordinator
    var paneContextReaders: PaneContextUIReaders?
    var sessionsPaneViewedMailbox: SessionsPaneViewedMailbox?
}

@MainActor
extension AppDelegate {
    func mainWindowCreationMissingDependencyNames() -> [String] {
        var missingDependencies: [String] = []
        if store == nil { missingDependencies.append("store") }
        if executor == nil { missingDependencies.append("executor") }
        if workspaceSurfaceCoordinator == nil { missingDependencies.append("workspaceSurfaceCoordinator") }
        if applicationLifecycleMonitor == nil { missingDependencies.append("applicationLifecycleMonitor") }
        if appLifecycleStore == nil { missingDependencies.append("appLifecycleStore") }
        if viewRegistry == nil { missingDependencies.append("viewRegistry") }
        if atomStore == nil { missingDependencies.append("atomStore") }
        if performanceTraceRecorder == nil { missingDependencies.append("performanceTraceRecorder") }
        if closeTransitionCoordinator == nil { missingDependencies.append("closeTransitionCoordinator") }
        return missingDependencies
    }

    func mainWindowCreationDependencies(caller: StaticString) -> AppDelegateMainWindowCreationDependencies? {
        guard
            let store,
            let executor,
            let workspaceSurfaceCoordinator,
            let applicationLifecycleMonitor,
            let appLifecycleStore,
            let viewRegistry,
            let atomStore,
            let performanceTraceRecorder,
            let closeTransitionCoordinator
        else {
            let callerDescription = String(describing: caller)
            let missingDependencySummary = mainWindowCreationMissingDependencyNames().joined(separator: ",")
            appLogger.warning(
                "Skipping main window creation from \(callerDescription, privacy: .public); missing dependencies: \(missingDependencySummary, privacy: .public)"
            )
            RestoreTrace.log(
                "mainWindow creation skipped caller=\(callerDescription) missingDependencies=\(missingDependencySummary)"
            )
            startupTraceRecorder.recordAppStartup(
                "app.main_window.creation.skipped",
                phase: "main_window",
                outcome: "dependencies_unavailable",
                attributes: [
                    "agentstudio.app.main_window.caller": .string(callerDescription),
                    "agentstudio.app.main_window.missing_dependencies": .string(missingDependencySummary),
                ]
            )
            return nil
        }

        return AppDelegateMainWindowCreationDependencies(
            store: store,
            repoCache: atomStore.core.repoCache,
            octiconLoader: octiconLoader,
            commandDispatcher: commandDispatcherForBoot(),
            resolveCommandCapabilities: commandDispatcherForBoot().repoExplorerCommandPresentationSnapshot,
            executionOwnerIdentities: commandDispatcherForBoot().executionOwnerIdentities,
            synchronizeRuntimeFocus: { [weak surfaceManager = terminalLookupForBoot()] in
                surfaceManager?.syncFocus(activeSurfaceId: $0)
            },
            executor: executor,
            workspaceSurfaceCoordinator: workspaceSurfaceCoordinator,
            applicationLifecycleMonitor: applicationLifecycleMonitor,
            appLifecycleStore: appLifecycleStore,
            viewRegistry: viewRegistry,
            bridgePaneAttendance: atomStore.bridgePaneAttendance,
            editorChooser: atomStore.editorChooser,
            repoExplorerSidebarPrefs: atomStore.repoExplorerSidebarPrefs,
            performanceTraceRecorder: performanceTraceRecorder,
            closeTransitionCoordinator: closeTransitionCoordinator,
            paneContextReaders: makePaneContextUIReaders(),
            sessionsPaneViewedMailbox: atomStore.sessionsPaneViewedMailbox
        )
    }

    func makePaneContextUIReaders() -> PaneContextUIReaders {
        let atomStore = atomStore!
        let bindings: PaneContextPopoverHostBindings
        if let existing = appPaneContextPopoverBindings {
            bindings = existing
        } else {
            let graph = atomStore.core.workspacePaneGraph
            let activity = atomStore.core.paneActivityTime
            let status = atomStore.sessionStatus
            let presentation = atomStore.paneContextPresentation
            bindings = PaneContextPopoverHostBindings(
                clock: ContinuousClock(), wallNow: Date.init,
                readSource: { pane in
                    .init(
                        structuralFacts: graph.paneStructuralFacts(pane.uuid), title: graph.paneRawTitle(pane.uuid),
                        note: graph.paneRawNote(pane.uuid), session: status.value(for: pane),
                        display: presentation.value(for: pane), activity: activity.value(for: pane.uuid))
                },
                serviceProvider: { [weak self] in self?.appIPCPaneContextUIAdapter },
                performanceTraceRecorder: performanceTraceRecorder)
            appPaneContextPopoverBindings = bindings
        }
        return PaneContextUIReaders(
            sessionStatus: atomStore.sessionStatus, presentation: atomStore.paneContextPresentation,
            pane: { atomStore.core.workspacePane.pane($0.uuid) },
            readSessionStatus: { [weak self] paneId in
                guard let ingestion = self?.appIPCSessionsPaneContextComposition?.ingestion else { return .unbound }
                return try await ingestion.readSessionStatus(paneId: paneId.uuid)
            }, popoverBindings: bindings, performanceTraceRecorder: performanceTraceRecorder)
    }

    func makeMainWindowController(dependencies: AppDelegateMainWindowCreationDependencies) -> MainWindowController {
        let workspaceSurfaceCoordinator = dependencies.workspaceSurfaceCoordinator
        let workspaceWindowId = UUID()
        let tabBarAdapter = TabBarAdapter(
            store: dependencies.store,
            repoCache: dependencies.repoCache,
            performanceTraceRecorder: dependencies.performanceTraceRecorder
        )
        let mainWindowController = MainWindowController(
            workspaceWindowId: workspaceWindowId,
            store: dependencies.store,
            octiconLoader: dependencies.octiconLoader,
            paneContextReaders: dependencies.paneContextReaders,
            agentApprovalToolbarActions: makeAgentApprovalToolbarActions(),
            workspaceActionExecutor: dependencies.executor,
            runtimeCommandDispatcher: dependencies.workspaceSurfaceCoordinator,
            commandDispatcher: dependencies.commandDispatcher,
            resolveCommandCapabilities: dependencies.resolveCommandCapabilities,
            executionOwnerIdentities: dependencies.executionOwnerIdentities,
            synchronizeRuntimeFocus: dependencies.synchronizeRuntimeFocus,
            applicationLifecycleMonitor: dependencies.applicationLifecycleMonitor,
            appLifecycleStore: dependencies.appLifecycleStore,
            tabBarAdapter: tabBarAdapter,
            viewRegistry: dependencies.viewRegistry,
            bridgePaneAttendance: dependencies.bridgePaneAttendance,
            editorChooser: dependencies.editorChooser,
            sessionsPaneViewedMailbox: dependencies.sessionsPaneViewedMailbox,
            repoExplorerSidebarPrefs: dependencies.repoExplorerSidebarPrefs,
            bridgeAttendanceSnapshot: { paneId in
                dependencies.bridgePaneAttendance.ordinal(for: paneId)
            },
            performanceTraceRecorder: dependencies.performanceTraceRecorder,
            onPerformanceProofReadback: { [weak self] readback in
                self?.receiveSidebarPerformanceProofReadback(readback)
            },
            onRepositoryFactUpdateProgressPresented: { [weak self] repoID, attemptID in
                self?.acknowledgePresentedRepositoryFactUpdate(repoId: repoID, attemptId: attemptID)
            },
            closeTransitionCoordinator: dependencies.closeTransitionCoordinator
        )
        workspaceSurfaceCoordinator.startBridgePaneActivityObservation()
        workspaceSurfaceCoordinator.bindPullRequestDemand(
            toOwningWindowId: workspaceWindowId
        )
        workspaceSurfaceCoordinator.bindRendererVisibility(
            toOwningWindowId: workspaceWindowId
        )
        return mainWindowController
    }

    private func receiveSidebarPerformanceProofReadback(
        _ readback: RepoExplorerPerformanceProofReadback
    ) {
        #if DEBUG
            sidebarPerformanceProofSession?.receive(readback)
        #else
            _ = readback
        #endif
    }
}
