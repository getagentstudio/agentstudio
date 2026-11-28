import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioSessions
import AgentStudioTerminal
import Foundation

extension AppDelegate {
    func captureScrollbackForTermination() async {
        guard let snapshotter = workspaceSurfaceCoordinator?.scrollbackSnapshotter else { return }
        await captureScrollbackBeforeSurfaceShutdown(
            snapshotter: snapshotter, budget: AppPolicies.Restore.quitCaptureBudget,
            shutdown: { await snapshotter.shutdown() })
    }

    func installScrollbackSnapshotter(using backend: ZmxBackend) {
        guard let datastore = workspaceSQLiteDatastore else { return }
        let workspaceID = store.identityAtom.workspaceId
        let scrollback = scrollbackStore
        let candidates = PaneResumeCandidateStore(datastore: datastore)
        let sessionsAccess = WorkspaceSessionsSQLiteAccess(datastore: datastore)
        workspaceSurfaceCoordinator.scrollbackSnapshotter = ScrollbackSnapshotter(
            clock: ContinuousClock(), store: scrollback, performanceRecorder: performanceTraceRecorder,
            inventory: { await backend.discoverSessionInventory() },
            paneBindings: { try await datastore.scrollbackPaneBindings(workspaceID: workspaceID) },
            capture: { await backend.captureHistory($0) },
            captureResumeCandidate: { binding, wrapperPID in
                try await candidates.capture(binding, wrapperPID: wrapperPID) { paneId in
                    let activeGeneration = try? await sessionsAccess.read { database in
                        try SessionsRepositoryStorage.currentBindingGeneration(paneId: paneId.uuid, in: database)
                    }
                    return activeGeneration != nil
                }
            },
            resumeCandidates: candidates, delay: .taskSleep)
    }
}
