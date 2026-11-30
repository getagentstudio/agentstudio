import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSessions
import AgentStudioTerminal
import Foundation

/// Wire mapping only. Sessions owns the serialized binding and status decisions.
struct AgentStudioIPCSessionsAdapter: AppIPCSessionsPort {
    let ingestion: SessionsIngestion
    let now: @Sendable () -> Date
    let continuousNow: @Sendable () -> ContinuousClock.Instant
    let activityClock: PaneActivityClock?
    let processChainReader: any ProcessChainReading
    let codexRemoteAttribution: CodexRemotePaneAttribution?
    private let ownerPaneLookup: @Sendable (PaneId) -> PaneId?
    let performanceTraceRecorder: AgentStudioPerformanceTraceRecorder?
    private let resumedSessionStartSink: (@Sendable (UUID, String, String) async -> Void)?

    init(
        ingestion: SessionsIngestion, now: @escaping @Sendable () -> Date = { Date() },
        continuousNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        activityClock: PaneActivityClock? = nil,
        ownerPaneLookup: @escaping @Sendable (PaneId) -> PaneId? = { _ in nil },
        performanceTraceRecorder: AgentStudioPerformanceTraceRecorder? = nil,
        resumedSessionStartSink: (@Sendable (UUID, String, String) async -> Void)? = nil,
        processChainReader: any ProcessChainReading, codexRemoteAttribution: CodexRemotePaneAttribution? = nil
    ) {
        self.ingestion = ingestion
        self.now = now
        self.continuousNow = continuousNow
        self.activityClock = activityClock
        self.ownerPaneLookup = ownerPaneLookup
        self.performanceTraceRecorder = performanceTraceRecorder
        self.resumedSessionStartSink = resumedSessionStartSink
        self.processChainReader = processChainReader
        self.codexRemoteAttribution = codexRemoteAttribution
    }

    @concurrent
    nonisolated func recordProviderEvent(
        paneId: UUID, params: IPCSessionEventParams,
        provenance: IPCSessionEventProvenance, peerProcess: AppIPCPeerProcess? = nil
    ) async throws -> IPCSessionEventResult {
        guard provenance == .matchingPane else { throw AppIPCSessionsError(reason: .validationRejected) }
        guard !params.event.conversationId.isEmpty else { throw AppIPCSessionsError(reason: .validationRejected) }
        let routed: CodexRemotePaneAttribution.HookTarget
        if params.provider.identifier == "codex", let codexRemoteAttribution {
            routed = await codexRemoteAttribution.hookTarget(
                credentialPaneId: paneId, conversationId: params.event.conversationId,
                cwd: params.event.providerFields.cwd, peer: peerProcess)
        } else {
            routed = .credentialPane
        }
        let attributedPaneId: UUID
        let chain: @Sendable () -> ProcessChainObservation
        switch routed {
        case .ignored:
            return .init(paneId: paneId, disposition: .ignored, correlationId: params.correlationId)
        case .credentialPane:
            attributedPaneId = paneId
            chain = processChainObservation(peerProcess: peerProcess, providerIdentifier: params.provider.identifier)
        case .remote(let target):
            attributedPaneId = target.paneId
            chain = { .agentShell(shell: target.leader, shellParent: .other) }
        }
        let began = performanceTraceRecorder?.isEnabled == true ? ContinuousClock.now : nil
        defer {
            if let began {
                performanceTraceRecorder?.recordDuration(
                    .ipcSessionEvent,
                    duration: began.duration(to: ContinuousClock.now))
            }
        }
        let signal = try Self.providerSignal(for: params.event)
        let recordId = UUIDv7.generate()
        let admissionInstant = continuousNow()
        let hook = SessionsHookAdmission(
            paneId: attributedPaneId, providerIdentifier: params.provider.identifier,
            providerVersion: params.provider.version, sessionId: params.event.conversationId,
            eventName: signal.name, turnId: params.event.turnId,
            subject: params.event.toolId.map { .tool($0) } ?? params.event.subagentId.map { .subagent($0) } ?? .root,
            signal: signal, recordId: recordId, admissionInstant: admissionInstant,
            admittedAt: Date(timeIntervalSince1970: now().timeIntervalSince1970),
            ownerPaneId: ownerPaneLookup(.init(existingUUID: attributedPaneId))?.uuid,
            resumeHint: params.event.providerFields.resumeHint
                ?? Self.resumeHint(provider: params.provider.identifier, conversationId: params.event.conversationId),
            observeProcessChain: chain)
        do {
            let outcome = try await ingestion.submitHook(hook)
            if case .committed(let committed) = outcome,
                committed.disposition == .bound || committed.disposition == .applied
            {
                activityClock?.submit(
                    .init(
                        paneId: attributedPaneId, source: .hook,
                        orderingInstant: admissionInstant, wallTime: now()))
                if hook.eventName == .sessionStart {
                    await resumedSessionStartSink?(attributedPaneId, hook.providerIdentifier, hook.sessionId)
                }
            }
        } catch {
            if let capacityError = error as? SessionsRepositoryError {
                switch capacityError {
                case .paneQueueFull, .globalQueueFull:
                    await ingestion.recordRefusal(
                        paneId: attributedPaneId,
                        refusal: .init(reason: .queueFull, event: params.event.name.rawValue, at: now()))
                default: break
                }
            }
            throw Self.portError(from: error)
        }
        return .init(paneId: attributedPaneId, disposition: .admitted, correlationId: params.correlationId)
    }

    func processChainObservation(peerProcess: AppIPCPeerProcess?, providerIdentifier: String)
        -> @Sendable () -> ProcessChainObservation
    {
        let peer = peerProcess.map { ProcessChainPeer(pid: $0.pid, pidVersion: $0.pidVersion) }
        let reader = processChainReader
        return { reader.observe(peer: peer, provider: providerIdentifier) }
    }

    func recordRefusal(
        paneId: UUID, params: IPCSessionRefusalParams,
        provenance: IPCSessionEventProvenance
    ) async throws -> IPCSessionRefusalResult {
        guard provenance == .matchingPane else { throw AppIPCSessionsError(reason: .validationRejected) }
        let reason: AgentConnectionRefusalReason
        switch params.reason {
        case .noSessionId: reason = .noSessionId
        case .undecodablePayload: reason = .undecodablePayload
        }
        await ingestion.recordRefusal(
            paneId: paneId, refusal: .init(reason: reason, event: params.event, at: now()))
        return .init(paneId: paneId)
    }

    func readSessionState(
        paneId: UUID,
        params: IPCSessionQueryParams
    ) async throws -> IPCSessionQueryResult {
        let read: SessionsStatusReadResult
        do { read = try await ingestion.readSessionStatus(paneId: paneId) } catch { throw Self.portError(from: error) }
        let refusal = await ingestion.lastRefusal(paneId: paneId).map { value in
            let reason = Self.wireRefusal(value.reason)
            let intent = Self.wireIntent(value.intent)
            return IPCSessionLastRefusal(
                reason: reason, event: value.event, at: value.at, intent: intent, count: value.count)
        }
        switch read {
        case .unbound:
            return IPCSessionQueryResult(paneId: paneId, sourceHealth: .unbound, session: nil, lastRefusal: refusal)
        case .live(let summary):
            return IPCSessionQueryResult(
                paneId: paneId, sourceHealth: .live, session: PaneContextIPCMapping.session(summary),
                lastRefusal: refusal)
        case .ended(let summary):
            return IPCSessionQueryResult(
                paneId: paneId, sourceHealth: .ended, session: PaneContextIPCMapping.session(summary),
                lastRefusal: refusal)
        }
    }
    static func portError(from error: any Error) -> any Error {
        guard let repositoryError = error as? SessionsRepositoryError else { return error }
        switch repositoryError {
        case .paneQueueFull, .globalQueueFull:
            return AppIPCSessionsError(reason: .queueFull)
        case .ingestionFinished:
            return AppIPCSessionsError(reason: .ingestionUnavailable)
        default: return AppIPCSessionsError(reason: .validationRejected)
        }
    }
}
