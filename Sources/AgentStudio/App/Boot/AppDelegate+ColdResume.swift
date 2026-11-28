import AgentStudioCore
import AgentStudioTerminal
import Foundation

struct ColdResumePlanRequest: Sendable {
    let paneID: PaneId
    let plan: TerminalColdRestorePlan
    let inventory: ZmxSessionInventory
}

extension AppDelegate {
    func retireColdResumePane(_ paneID: UUID) async {
        await installedWorkspacePreparedContentMountOwners.coordinator.retireAwaitingResumeReadiness(
            .init(existingUUID: paneID))
    }

    func makeColdResumePlanResolution() -> ColdResumePlanResolution {
        let readiness = restoreResumeReadiness
        let launchBoot = restoreLaunchBoot
        let candidates = workspaceSQLiteDatastore.map(PaneResumeCandidateStore.init(datastore:))
        return { [weak self] paneID, plan, inventory in
            await Self.resolveColdResumePlan(
                request: .init(paneID: paneID, plan: plan, inventory: inventory),
                readiness: readiness, launchBoot: launchBoot, candidates: candidates,
                decision: { [weak self] finalRead in await self?.coldResumeDecision(needsFinalRead: finalRead) })
        }
    }

    @concurrent nonisolated static func resolveColdResumePlan<ResumeClock: Clock<Duration>>(
        request: ColdResumePlanRequest,
        readiness: RestoreResumeReadiness<ResumeClock>,
        launchBoot: TerminalRestoreLaunchBoot?,
        candidates: PaneResumeCandidateStore? = nil,
        decision: @MainActor @Sendable (Bool) async -> ColdRestoreResumeDecision?
    ) async -> TerminalColdRestorePlan {
        let readState = await readiness.wait(paneId: request.paneID.uuid)
        guard let owner = await decision(readState == .ready && launchBoot?.isSameBoot == true) else {
            return TerminalColdRestorePlanBuilder.applyingUncheckedAgentStateNotice(to: request.plan)
        }
        let result = await owner.resolve(
            paneId: request.paneID.uuid, sessionId: request.plan.sessionID,
            readiness: readState, launchBoot: launchBoot, inventory: request.inventory)
        let plan = result.applying(to: request.plan)
        // The existing verdict distinguishes no hook binding from an observed
        // provider exit or unverifiable provider history. Only the former
        // delegates to the built-in candidate ladder.
        guard case .knownExited = result.evidence, result.endedMain == nil, result.reportEvidence == nil,
            let candidate = try? await candidates?.preferredCandidate(paneId: request.paneID, sessionId: plan.sessionID)
        else { return plan }
        return TerminalColdRestorePlanBuilder.applyingStoredResume(candidate, to: plan)
    }

    private func coldResumeDecision(needsFinalRead: Bool) async -> ColdRestoreResumeDecision? {
        guard let ingestion = appIPCSessionsPaneContextComposition?.ingestion,
            let reportRepository = restoreReportEvidenceRepository
        else { return nil }
        let storeURL = appIPCPaths?.cliStoreURL
        let task = paneCLIOutboxDrainTask
        let drain = needsFinalRead ? await task?.value : nil
        return .init(
            ingestion: ingestion, reportRepository: reportRepository, drain: drain, storeURL: storeURL,
            performanceTraceRecorder: performanceTraceRecorder)
    }
}
