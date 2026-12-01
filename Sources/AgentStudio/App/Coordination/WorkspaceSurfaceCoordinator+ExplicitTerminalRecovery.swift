import AgentStudioCore
import AgentStudioProgrammaticControl
import AgentStudioTerminal
import Foundation

struct ExplicitTerminalRecoveryTarget: Equatable, Sendable {
    let paneId: UUID
    let workspaceId: UUID
    let tabId: UUID
    let sessionId: ZmxSessionID
}

struct ExplicitTerminalRecoveryObservation: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case restoring
        case probe(recordedIncompatible: Bool)
    }

    let target: ExplicitTerminalRecoveryTarget
    let state: State

    @concurrent nonisolated func resolve(using backend: ZmxBackend?) async -> IPCPaneRecoveryState {
        guard let backend else { return .failed }
        guard case .probe(let recordedIncompatible) = state else { return .restoring }
        do {
            let identity = try await backend.observeSessionIdentity(target.sessionId)
            return identity == nil ? .missingSession : .healthy
        } catch let error as ZmxSessionControlFailure {
            switch error {
            case .connectionRefused: return .staleSocket
            case .unsupportedProtocolVersion: return .incompatibleDaemon
            default: return recordedIncompatible ? .incompatibleDaemon : .failed
            }
        } catch {
            return recordedIncompatible ? .incompatibleDaemon : .failed
        }
    }
}

@MainActor
extension WorkspaceSurfaceCoordinator {
    func explicitRecoveryTarget(_ paneId: UUID) -> ExplicitTerminalRecoveryTarget? {
        guard let pane = store.paneAtom.pane(paneId), pane.residency == .active,
            pane.provider == .zmx, let sessionId = pane.terminalState?.zmxSessionID,
            let tab = store.tabLayoutAtom.tabContaining(paneId: pane.parentPaneId ?? pane.id)
        else { return nil }
        return .init(paneId: paneId, workspaceId: store.identityAtom.workspaceId, tabId: tab.id, sessionId: sessionId)
    }

    func observeRecoveryState(_ target: ExplicitTerminalRecoveryTarget) async -> IPCPaneRecoveryState {
        guard let observation = captureRecoveryObservation(for: target.paneId), observation.target == target
        else { return .failed }
        return await observation.resolve(using: ZmxBackend(configuration: sessionConfig))
    }

    func captureRecoveryObservation(for paneId: UUID) -> ExplicitTerminalRecoveryObservation? {
        guard let target = explicitRecoveryTarget(paneId) else { return nil }
        if incompatibleTerminalRestartTasksByPaneID[paneId] != nil
            || coldStartObservationTasksByPaneID[paneId] != nil
        {
            return .init(target: target, state: .restoring)
        }
        let recordedProtocol = store.cachedTerminalSessionProtocolVersion(target.sessionId)
        let recordedIncompatible =
            incompatibleTerminalPlansByPaneID[paneId] != nil
            || recordedProtocol.map { $0 != ZmxProtocol.version } == true
        return .init(target: target, state: .probe(recordedIncompatible: recordedIncompatible))
    }

    func reviewLegacyRecoveryTarget(
        _ target: ExplicitTerminalRecoveryTarget
    ) async -> ZmxIncompatibleSessionStop.VerifiedSession? {
        let live = try? await ZmxIncompatibleSessionStop.verifiedSession(
            sessionID: target.sessionId, directory: sessionConfig.zmxDir)
        return explicitRecoveryTarget(target.paneId) == target ? live : nil
    }

    func applyExplicitTerminalRecovery(
        _ target: ExplicitTerminalRecoveryTarget, reviewedState: IPCPaneRecoveryState,
        reviewedLegacy: ZmxIncompatibleSessionStop.VerifiedSession?,
        allowLiveDaemonStop: Bool, resolveColdResume: ColdResumePlanResolution?
    ) async -> IPCActionEntryOutcome {
        let paneId = target.paneId
        let state = await observeRecoveryState(target)
        guard state == reviewedState, explicitRecoveryTarget(paneId) == target else {
            return .skippedStale(targetId: paneId.uuidString, reason: .targetStale)
        }
        switch state {
        case .healthy:
            if let pane = store.paneAtom.pane(paneId) { publishRestorePhase(.settled, for: pane) }
            return .alreadyHealthy(paneId: paneId)
        case .incompatibleDaemon:
            guard allowLiveDaemonStop else {
                return .failed(reason: .liveDaemonStopNotConfirmed, detail: nil, paneId: paneId)
            }
            guard let reviewedLegacy else {
                return .failed(reason: .executionFailed, detail: "Daemon identity unavailable", paneId: paneId)
            }
            return await restartReviewedLegacyTerminal(
                target, review: reviewedLegacy, resolveColdResume: resolveColdResume)
        case .restoring:
            return .skippedStale(targetId: paneId.uuidString, reason: .targetStale)
        case .failed:
            return .failed(reason: .executionFailed, detail: nil, paneId: paneId)
        case .missingSession, .staleSocket:
            return await restoreMissingTerminal(target, state: state, resolveColdResume: resolveColdResume)
        }
    }

    private func restoreMissingTerminal(
        _ target: ExplicitTerminalRecoveryTarget, state: IPCPaneRecoveryState,
        restarted: Bool = false, resolveColdResume: ColdResumePlanResolution?
    ) async -> IPCActionEntryOutcome {
        let paneId = target.paneId
        guard let pane = store.paneAtom.pane(paneId), let scrollbackStore,
            let backend = ZmxBackend(configuration: sessionConfig)
        else { return .failed(reason: .executionFailed, detail: nil, paneId: paneId) }

        let resolver = TerminalRestoreKindResolver(
            sessionConfiguration: sessionConfig, scrollbackStore: scrollbackStore, store: store)
        guard case .cold(let originalPlan) = await resolver.resolveRestoreKind(for: pane) else {
            return .skippedStale(targetId: paneId.uuidString, reason: .targetStale)
        }

        let paneIdentity = PaneId(existingUUID: paneId)
        let inventory = await backend.discoverSessionInventory()
        let plan = await resolveColdResume?(paneIdentity, originalPlan, inventory) ?? originalPlan
        guard await observeRecoveryState(target) == state, explicitRecoveryTarget(paneId) == target else {
            return .skippedStale(targetId: paneId.uuidString, reason: .targetStale)
        }

        return await mountExplicitRecovery(target, pane: pane, plan: plan, restarted: restarted)
    }

    private func restartReviewedLegacyTerminal(
        _ target: ExplicitTerminalRecoveryTarget, review: ZmxIncompatibleSessionStop.VerifiedSession,
        resolveColdResume: ColdResumePlanResolution?
    ) async -> IPCActionEntryOutcome {
        let paneId = target.paneId
        guard incompatibleTerminalRestartTasksByPaneID[paneId] == nil, let pane = store.paneAtom.pane(paneId) else {
            return .skippedStale(targetId: paneId.uuidString, reason: .targetStale)
        }
        publishRestorePhase(.restoring, for: pane)

        var stopFailure: (any Error)?
        let stopTask = Task { @MainActor [self] in
            do {
                try await captureAndStopReviewedLegacyTerminal(target, review: review)
            } catch {
                stopFailure = error
            }
        }
        incompatibleTerminalRestartTasksByPaneID[paneId] = stopTask
        await stopTask.value
        incompatibleTerminalRestartTasksByPaneID.removeValue(forKey: paneId)
        if let stopFailure {
            if explicitRecoveryTarget(paneId) == target { publishRestorePhase(.restoreFailed, for: pane) }
            if (stopFailure as? ZmxSessionControlFailure) == .identityMismatch {
                return .skippedStale(targetId: paneId.uuidString, reason: .targetStale)
            }
            return .uncertain(reason: .executionUncertain, detail: "Daemon stop did not settle", paneId: paneId)
        }
        let stoppedState = await observeRecoveryState(target)
        guard stoppedState == .missingSession || stoppedState == .staleSocket, explicitRecoveryTarget(paneId) == target
        else {
            if explicitRecoveryTarget(paneId) == target { publishRestorePhase(.restoreFailed, for: pane) }
            return .uncertain(reason: .executionUncertain, detail: "Daemon stopped", paneId: paneId)
        }

        let outcome = await restoreMissingTerminal(
            target, state: stoppedState, restarted: true, resolveColdResume: resolveColdResume)
        if case .skippedStale = outcome {
            if explicitRecoveryTarget(paneId) == target { publishRestorePhase(.restoreFailed, for: pane) }
            return .uncertain(reason: .executionUncertain, detail: "Daemon stopped", paneId: paneId)
        }
        return outcome
    }

    private func mountExplicitRecovery(
        _ target: ExplicitTerminalRecoveryTarget, pane: Pane, plan: TerminalColdRestorePlan, restarted: Bool
    ) async -> IPCActionEntryOutcome {
        let paneId = target.paneId
        guard let router = terminalActivityRouter,
            terminalSurfaceCreationAuthority(for: pane) != nil,
            !windowLifecycleStore.terminalContainerBounds.isEmpty
        else {
            publishRestorePhase(.restoreFailed, for: pane)
            return .failed(reason: .executionFailed, detail: nil, paneId: paneId)
        }
        let marker = await TerminalRecoveryOutcomeMarker.reserve()
        let outcome = await mountObservedRecovery(
            target, pane: pane, plan: plan, restarted: restarted, marker: marker, router: router)
        await marker?.discard()
        return outcome
    }

    private func mountObservedRecovery(
        _ target: ExplicitTerminalRecoveryTarget, pane: Pane, plan: TerminalColdRestorePlan, restarted: Bool,
        marker: TerminalRecoveryOutcomeMarker?, router: TerminalActivityRouter
    ) async -> IPCActionEntryOutcome {
        let paneId = target.paneId
        guard explicitRecoveryTarget(paneId) == target else {
            return .skippedStale(targetId: paneId.uuidString, reason: .targetStale)
        }
        publishRestorePhase(.restoring, for: pane)
        let generation = allocateRestoreGeneration()
        let acknowledgment = await router.armRestorePhase(
            paneID: paneId, restoreGeneration: generation, resumeInvocation: plan.resume)
        guard acknowledgment == .armed, explicitRecoveryTarget(paneId) == target,
            terminalSurfaceCreationAuthority(for: pane) != nil
        else {
            if explicitRecoveryTarget(paneId) == target { publishRestorePhase(.restoreFailed, for: pane) }
            return .skippedStale(targetId: paneId.uuidString, reason: .targetStale)
        }

        teardownView(for: paneId)
        let observer = ColdStartObserver()
        coldStartAttachExitBinding.register(paneID: paneId, observer: observer)
        defer { coldStartAttachExitBinding.unregister(paneID: paneId) }
        pendingRestorePhaseLatchesByPaneID[paneId] = generation
        incompatibleTerminalPlansByPaneID.removeValue(forKey: paneId)
        let observedPlan = marker.map { plan.recordingOutcome(at: $0.file) } ?? plan
        coldRestartPlansByPaneID[paneId] = .init(plan: observedPlan, observationOwner: .caller)
        guard createViewForContentUsingCurrentGeometry(pane: pane, treatAsRestoredSessionStart: true) != nil,
            let surfaceId = viewRegistry.terminalView(for: paneId)?.surfaceId
        else {
            // A later native retry has no IPC observer or marker directory.
            coldRestartPlansByPaneID[paneId] = .init(plan: plan, observationOwner: .coordinator)
            publishRestorePhase(.restoreFailed, for: pane)
            return .uncertain(reason: .executionUncertain, detail: nil, paneId: paneId)
        }

        let outcome = await Self.observeExplicitTerminalHandoff(
            observer, directory: plan.zmxDirectory, sessionId: plan.sessionID, attemptId: plan.attemptID)
        if explicitRecoveryTarget(paneId) == target, viewRegistry.terminalView(for: paneId)?.surfaceId == surfaceId {
            publishRestorePhase(outcome.restorePresentationPhase, for: pane)
        }
        switch outcome {
        case .handedOff:
            // The shell publishes the marker before the observed final exec.
            guard let observed = await marker?.read(), explicitRecoveryTarget(paneId) == target else {
                return .uncertain(reason: .executionUncertain, detail: nil, paneId: paneId)
            }
            let tool = observed.resumedTool?.rawValue
            return restarted
                ? .restarted(paneId: paneId, scrollbackReplayed: observed.scrollbackReplayed, resumedTool: tool)
                : .restored(paneId: paneId, scrollbackReplayed: observed.scrollbackReplayed, resumedTool: tool)
        case .failed:
            return .failed(reason: .executionFailed, detail: nil, paneId: paneId)
        case .unobservable:
            return .uncertain(reason: .executionUncertain, detail: nil, paneId: paneId)
        }
    }
}
