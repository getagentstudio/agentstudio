import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioInfrastructure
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

    func paneRecoverySnapshots(for paneIds: [UUID]) async -> [UUID: Discovery] {
        let coordinator = surfaceCoordinator
        let configuration = coordinator.sessionConfig
        let scrollback = coordinator.scrollbackStore
        var observations: [UUID: ExplicitTerminalRecoveryObservation] = [:]
        for paneId in paneIds {
            observations[paneId] = coordinator.captureRecoveryObservation(for: paneId)
        }
        guard !observations.isEmpty else { return [:] }
        let resolved = await Self.resolveRecoverySnapshots(
            observations, configuration: configuration, scrollback: scrollback, candidates: resumeCandidateStore)

        guard coordinator.sessionConfig.zmxPath == configuration.zmxPath,
            coordinator.sessionConfig.zmxDir == configuration.zmxDir,
            coordinator.scrollbackStore === scrollback
        else { return [:] }
        // Whole-batch revalidation. No individual result returns to MainActor.
        var current: [UUID: Discovery] = [:]
        for (paneId, discovery) in resolved
        where coordinator.captureRecoveryObservation(for: paneId) == observations[paneId] {
            current[paneId] = discovery
        }
        return current
    }

    @concurrent nonisolated private static func resolveRecoverySnapshots(
        _ observations: [UUID: ExplicitTerminalRecoveryObservation], configuration: SessionConfiguration,
        scrollback: ScrollbackStore?, candidates: PaneResumeCandidateStore?
    ) async -> [UUID: Discovery] {
        let backend = ZmxBackend(configuration: configuration)
        let bindings = observations.mapValues { observation in
            ScrollbackPaneBinding(
                paneID: PaneId(existingUUID: observation.target.paneId), sessionID: observation.target.sessionId)
        }
        async let preferred: [ScrollbackPaneBinding: PaneResumeRecord] =
            (try? await candidates?.preferredCandidates(for: Set(bindings.values))) ?? [:]
        let inspected = await withTaskGroup(
            of: InspectedRecovery.self, returning: [InspectedRecovery].self
        ) { group in
            var remaining = observations.values.makeIterator()
            func addNextObservation() {
                guard !Task.isCancelled, let observation = remaining.next() else { return }
                group.addTask {
                    await inspectRecovery(observation, backend: backend, scrollback: scrollback)
                }
            }
            for _ in 0..<min(observations.count, AppPolicies.Restore.maximumConcurrentIdentityObservations) {
                addNextObservation()
            }
            var results: [InspectedRecovery] = []
            results.reserveCapacity(observations.count)
            while let result = await group.next() {
                results.append(result)
                addNextObservation()
            }
            return results
        }
        let records = await preferred
        return Dictionary(
            uniqueKeysWithValues: inspected.map { result in
                let candidate = bindings[result.paneId].flatMap { records[$0] }
                return (
                    result.paneId,
                    Discovery(
                        state: result.state, hasSavedScrollback: result.hasSavedScrollback,
                        detectedResumeLabel: detectedResumeLabel(candidate?.invocation))
                )
            })
    }

    private struct InspectedRecovery: Sendable {
        let paneId: UUID
        let state: IPCPaneRecoveryState
        let hasSavedScrollback: Bool?
    }

    @concurrent nonisolated private static func inspectRecovery(
        _ observation: ExplicitTerminalRecoveryObservation, backend: ZmxBackend?, scrollback: ScrollbackStore?
    ) async -> InspectedRecovery {
        async let state = observation.resolve(using: backend)
        let hasSavedScrollback: Bool?
        switch await scrollback?.load(paneId: PaneId(existingUUID: observation.target.paneId)) {
        case .present: hasSavedScrollback = true
        case .absent, .unreadable: hasSavedScrollback = false
        case nil: hasSavedScrollback = nil
        }
        let resolvedState = await state
        return InspectedRecovery(
            paneId: observation.target.paneId, state: resolvedState, hasSavedScrollback: hasSavedScrollback)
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
        let names = surfaceCoordinator.store.programmaticControlTargetNames(
            paneIds: paneIds, workspaceIds: [workspaceId])
        let previews = frozen.compactMap { pane -> IPCReviewedActionTarget? in
            guard case .present(let target, let state, let legacy) = pane else { return nil }
            return IPCReviewedActionTarget(
                workspaceId: workspaceId, targetId: target.paneId,
                preview: .init(
                    method: "pane.restore",
                    destination: IPCApprovalPreviewText.destination(
                        "Pane", title: names.panes[target.paneId], id: target.paneId),
                    summary: state == .incompatibleDaemon ? "Restart incompatible terminal" : "Restore terminal",
                    stopsLiveDaemon: legacy != nil, targetPaneId: target.paneId,
                    workspaceName: names.workspaces[workspaceId]))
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

    nonisolated private static func detectedResumeLabel(_ invocation: ResumeInvocation?) -> String? {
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
