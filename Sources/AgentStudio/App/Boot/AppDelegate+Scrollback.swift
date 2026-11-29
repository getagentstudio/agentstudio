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
        let hasLiveHook: @Sendable (PaneId) async -> Bool = { paneId in
            let activeGeneration = try? await sessionsAccess.read { database in
                try SessionsRepositoryStorage.currentBindingGeneration(paneId: paneId.uuid, in: database)
            }
            return activeGeneration != nil
        }
        workspaceSurfaceCoordinator.scrollbackSnapshotter = ScrollbackSnapshotter(
            clock: ContinuousClock(), store: scrollback, performanceRecorder: performanceTraceRecorder,
            inventory: { await backend.discoverSessionInventory() },
            paneBindings: { try await datastore.scrollbackPaneBindings(workspaceID: workspaceID) },
            capture: { await backend.captureHistory($0) },
            captureResumeCandidate: { binding, wrapperPID in
                try await candidates.capture(binding, wrapperPID: wrapperPID, hasLiveHook: hasLiveHook)
            },
            prepareFleetResumeCapture: {
                let activeHooks = try await sessionsAccess.read { database in
                    let paneIDs = try SessionsRepositoryStorage.activeBindingPaneIDs(in: database)
                    return Set(paneIDs.map(PaneId.init(existingUUID:)))
                }
                let snapshot = try await candidates.prepareCapture(activeHooks: activeHooks)
                return { binding, wrapperPID in
                    try await candidates.capture(
                        binding, wrapperPID: wrapperPID, snapshot: snapshot, hasLiveHook: hasLiveHook)
                }
            },
            resumeCandidates: candidates, delay: .taskSleep)
    }
}
