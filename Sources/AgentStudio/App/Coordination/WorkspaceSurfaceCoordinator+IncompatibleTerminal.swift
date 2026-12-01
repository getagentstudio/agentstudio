import AgentStudioCore
import AgentStudioTerminal
import Foundation

extension WorkspaceSurfaceCoordinator {
    /// Starts the native overlay's explicit Restart gesture.
    func beginRestartIncompatibleTerminal(paneID: UUID) {
        guard incompatibleTerminalRestartTasksByPaneID[paneID] == nil,
            let plan = incompatibleTerminalPlansByPaneID[paneID], let pane = store.paneAtom.pane(paneID)
        else { return }
        publishRestorePhase(.restoring, for: pane)
        incompatibleTerminalRestartTasksByPaneID[paneID] = Task { [weak self] in
            guard let self else { return }
            defer { incompatibleTerminalRestartTasksByPaneID.removeValue(forKey: paneID) }
            do {
                try await restartIncompatibleTerminal(paneID: paneID, plan: plan)
            } catch {
                if !Task.isCancelled { publishRestorePhase(.restoreFailed, for: pane) }
                let failureName = (error as? ZmxSessionControlFailure)?.rawValue ?? String(reflecting: type(of: error))
                Self.logger.error(
                    "Incompatible terminal restart could not finish; preserving notice: \(failureName, privacy: .public)"
                )
            }
        }
    }

    private func restartIncompatibleTerminal(paneID: UUID, plan: TerminalColdRestorePlan) async throws {
        guard let target = explicitRecoveryTarget(paneID), target.sessionId == plan.sessionID,
            let pane = store.paneAtom.pane(paneID)
        else { return }
        let reviewed = await reviewLegacyRecoveryTarget(target)
        if let reviewed {
            try await captureAndStopReviewedLegacyTerminal(target, review: reviewed)
        } else {
            // A daemon can exit while the notice is visible. The native retry
            // may still recover an independently confirmed dead session.
            guard let scrollbackStore else { throw ZmxSessionControlFailure.processUnverifiable }
            let resolver = TerminalRestoreKindResolver(
                sessionConfiguration: sessionConfig, scrollbackStore: scrollbackStore, store: store)
            guard case .cold = await resolver.resolveRestoreKind(for: pane) else {
                throw ZmxSessionControlFailure.processUnverifiable
            }
        }
        try Task.checkCancellation()
        guard explicitRecoveryTarget(paneID) == target else { return }
        let freshPlan = await rebuildNativeRestartPlan(for: pane, previous: plan)
        guard explicitRecoveryTarget(paneID) == target else { return }

        incompatibleTerminalPlansByPaneID.removeValue(forKey: paneID)
        coldRestartPlansByPaneID[paneID] = .init(plan: freshPlan, observationOwner: .coordinator)
        if createViewForRepair(for: pane) == nil {
            _ = registerTerminalPlaceholderIfNeeded(for: pane, mode: .failedToStart)
        }
    }

    func captureAndStopReviewedLegacyTerminal(
        _ target: ExplicitTerminalRecoveryTarget, review: ZmxIncompatibleSessionStop.VerifiedSession
    ) async throws {
        guard await reviewLegacyRecoveryTarget(target) == review else {
            throw ZmxSessionControlFailure.identityMismatch
        }
        guard let scrollbackSnapshotter else { throw ZmxSessionControlFailure.unavailable }
        let knownWrapperPid = await ZmxIncompatibleSessionStop.currentTerminalLeaderPID(for: review)
        guard explicitRecoveryTarget(target.paneId) == target else { throw ZmxSessionControlFailure.identityMismatch }
        await scrollbackSnapshotter.captureSinglePaneBeforeStop(
            paneId: PaneId(existingUUID: target.paneId), sessionId: target.sessionId, wrapperPID: knownWrapperPid)
        try Task.checkCancellation()
        guard explicitRecoveryTarget(target.paneId) == target else { throw ZmxSessionControlFailure.identityMismatch }
        try await ZmxIncompatibleSessionStop.stop(
            sessionID: target.sessionId, directory: sessionConfig.zmxDir,
            expectedIdentity: nil, expectedDaemon: review.daemon)
        try await store.recordTerminalSessionProtocolVersion(target.sessionId, version: ZmxProtocol.version)
    }

    private func rebuildNativeRestartPlan(for pane: Pane, previous: TerminalColdRestorePlan) async
        -> TerminalColdRestorePlan
    {
        guard let scrollbackStore else { return previous }
        let repositoryFolder = pane.repoId.flatMap { store.repositoryTopologyAtom.repo($0)?.repoPath }
        let fresh = await TerminalColdRestorePlanBuilder.buildPlan(
            pane: pane, sessionID: previous.sessionID,
            launchPaths: .init(
                zmxExecutablePath: previous.zmxExecutable.path, zmxDirectoryPath: previous.zmxDirectory.path,
                loginShellPath: previous.loginShell.path),
            repositoryMainFolder: repositoryFolder, scrollbackStore: scrollbackStore)
        return TerminalColdRestorePlan(
            zmxExecutable: fresh.zmxExecutable, zmxDirectory: fresh.zmxDirectory, sessionID: fresh.sessionID,
            loginShell: fresh.loginShell, folderCandidates: fresh.folderCandidates, notice: fresh.notice,
            replayFile: fresh.replayFile, resume: previous.resume, attemptID: fresh.attemptID)
    }
}
