import AgentStudioCore
import AgentStudioInfrastructure
import Foundation

extension WorkspaceSurfaceCoordinator {
    @concurrent nonisolated static func observeExplicitTerminalHandoff(
        _ observer: ColdStartObserver, directory: URL, sessionId: ZmxSessionID, attemptId: ColdRestoreAttemptID
    ) async -> ColdStartOutcome {
        guard let bootId = try? await WorkspaceUndoJournalClock.current().bootID else {
            return .unobservable(.identityUnverifiable)
        }
        let socketPath = directory.appendingPathComponent(sessionId.rawValue).path
        return await withTaskGroup(of: ColdStartOutcome.self) { group in
            group.addTask {
                await observer.observeColdStart(
                    zmxDirectory: directory, socketPath: socketPath, bootID: bootId, attemptID: attemptId)
            }
            group.addTask {
                do {
                    try await AsyncDelay.taskSleep.wait(AppPolicies.Restore.resumeReadinessDeadline)
                } catch {
                    return .unobservable(.identityUnverifiable)
                }
                await observer.cancel()
                return .unobservable(.identityUnverifiable)
            }
            let result = await group.next() ?? .unobservable(.identityUnverifiable)
            group.cancelAll()
            return result
        }
    }
}
