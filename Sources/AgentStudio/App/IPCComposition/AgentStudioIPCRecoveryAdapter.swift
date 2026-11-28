import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioProgrammaticControl
import AgentStudioTerminal
import Foundation

@MainActor
struct AgentStudioIPCRecoveryAdapter {
    let surfaceCoordinator: WorkspaceSurfaceCoordinator
    let workspaceActionExecutor: WorkspaceActionExecutor
    let resumeCandidateStore: PaneResumeCandidateStore?
    let resolveColdResume: ColdResumePlanResolution?

    struct Discovery: Sendable {
        let state: IPCPaneRecoveryState
        let hasSavedScrollback: Bool?
        let detectedResumeLabel: String?
    }

    func paneRecoverySnapshot(_ paneId: UUID) async -> Discovery? {
        guard let target = surfaceCoordinator.explicitRecoveryTarget(paneId) else { return nil }
        let coordinator = surfaceCoordinator
        let state = await coordinator.observeRecoveryState(target)
        let paneIdentity = PaneId(existingUUID: paneId)
        let hasSavedScrollback: Bool?
        switch await coordinator.scrollbackStore?.load(paneId: paneIdentity) {
        case .present: hasSavedScrollback = true
        case .absent, .unreadable: hasSavedScrollback = false
        case nil: hasSavedScrollback = nil
        }
        let candidate = try? await resumeCandidateStore?.preferredCandidate(
            paneId: paneIdentity, sessionId: target.sessionId)
        guard coordinator.explicitRecoveryTarget(paneId) == target else { return nil }
        return Discovery(
            state: state,
            hasSavedScrollback: hasSavedScrollback,
            detectedResumeLabel: detectedResumeLabel(candidate?.invocation))
    }

    func preparePaneRestore(_ parameters: IPCPaneRestoreParams) async -> IPCPreparedAction {
        let workspace = surfaceCoordinator.store.programmaticControlSnapshot()
        let workspaceId = workspace.id
        guard parameters.workspaceId == nil || parameters.workspaceId == workspaceId else {
            return IPCPreparedAction(targets: []) { [.refused(reason: .targetNotFound)] }
        }

        let allRecoverable = parameters.paneIds.isEmpty
        let paneIds = allRecoverable ? workspace.panes.map(\.id) : parameters.paneIds
        var reviewed: [ReviewedPane] = []
        for paneId in paneIds {
            if let target = surfaceCoordinator.explicitRecoveryTarget(paneId) {
                let state = await surfaceCoordinator.observeRecoveryState(target)
                if !allRecoverable || Self.canRecover(state) {
                    let reviewedLegacy: ZmxIncompatibleSessionStop.VerifiedSession?
                    if state == .incompatibleDaemon, parameters.allowLiveDaemonStop {
                        reviewedLegacy = await surfaceCoordinator.reviewLegacyRecoveryTarget(target)
                    } else {
                        reviewedLegacy = nil
                    }
                    reviewed.append(.present(target, state, reviewedLegacy))
                }
            } else if !allRecoverable {
                reviewed.append(.missing(paneId))
            }
        }
        let frozen = reviewed
        let previews = frozen.compactMap { pane -> IPCReviewedActionTarget? in
            guard case .present(let target, let state, let legacy) = pane else { return nil }
            return IPCReviewedActionTarget(
                workspaceId: workspaceId,
                preview: .init(
                    method: "pane.restore", destination: target.paneId.uuidString,
                    summary: state == .incompatibleDaemon ? "Restart incompatible terminal" : "Restore terminal",
                    stopsLiveDaemon: legacy != nil))
        }
        return IPCPreparedAction(targets: previews) {
            await applyReviewedPanes(frozen, allowLiveDaemonStop: parameters.allowLiveDaemonStop)
        }
    }

    private enum ReviewedPane: Sendable {
        case missing(UUID)
        case present(
            ExplicitTerminalRecoveryTarget, IPCPaneRecoveryState, ZmxIncompatibleSessionStop.VerifiedSession?)
    }

    private func applyReviewedPanes(
        _ panes: [ReviewedPane], allowLiveDaemonStop: Bool
    ) async -> [IPCActionEntryOutcome] {
        var results: [IPCActionEntryOutcome] = []
        for pane in panes {
            switch pane {
            case .missing(let paneId):
                results.append(.skippedStale(targetId: paneId.uuidString, reason: .targetNotFound))
            case .present(let target, let state, let legacy):
                let result = await workspaceActionExecutor.executeExplicitTerminalAction(
                    unavailable: IPCActionEntryOutcome.failed(
                        reason: .executionFailed, detail: nil, paneId: target.paneId)
                ) { coordinator in
                    await coordinator.applyExplicitTerminalRecovery(
                        target, reviewedState: state, reviewedLegacy: legacy,
                        allowLiveDaemonStop: allowLiveDaemonStop, resolveColdResume: resolveColdResume)
                }
                results.append(result)
            }
        }
        return results
    }

    private static func canRecover(_ state: IPCPaneRecoveryState) -> Bool {
        switch state {
        case .healthy, .restoring, .failed: false
        case .missingSession, .staleSocket, .incompatibleDaemon: true
        }
    }

    private func detectedResumeLabel(_ invocation: ResumeInvocation?) -> String? {
        switch invocation {
        case .providerSession(let provider, _, _): provider.displayName
        case .detectedCommand(let tool, _, _): tool.rawValue
        case .cliLaunch, nil: nil
        }
    }
}

@MainActor
struct AgentStudioIPCActionControlAdapter: AppIPCActionControlPort {
    let layout: AgentStudioIPCLayoutAdapter
    let recovery: AgentStudioIPCRecoveryAdapter

    func preparePaneStart(_ parameters: IPCPaneStartParams) async -> IPCPreparedPaneStart {
        await layout.preparePaneStart(
            parameters, coordinator: recovery.surfaceCoordinator, executor: recovery.workspaceActionExecutor,
            resumeCandidateStore: recovery.resumeCandidateStore)
    }

    func preparePaneRestore(_ parameters: IPCPaneRestoreParams) async -> IPCPreparedAction {
        await recovery.preparePaneRestore(parameters)
    }
}
