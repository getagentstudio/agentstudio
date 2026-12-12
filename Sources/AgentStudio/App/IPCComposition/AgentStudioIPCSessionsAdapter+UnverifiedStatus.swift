import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSessions
import Foundation

extension AgentStudioIPCSessionsAdapter {
    @concurrent
    nonisolated func recordUnverifiedStatus(
        paneId: UUID, params: IPCSessionStatusParams, peerProcess: AppIPCPeerProcess? = nil,
        revalidateClaim: @escaping @Sendable () throws -> Void
    ) async throws -> IPCSessionEventResult {
        if case .hook(_, let provider, _) = params.report,
            provider.identifier == "codex", let codexRemoteAttribution,
            await codexRemoteAttribution.origin(of: peerProcess, credentialPaneId: paneId) != .ordinary
        {
            try revalidateClaim()
            return .init(paneId: paneId, disposition: .ignored, correlationId: params.correlationId)
        }
        let began = performanceTraceRecorder?.isEnabled == true ? ContinuousClock.now : nil
        defer {
            if let began {
                performanceTraceRecorder?.recordDuration(
                    .ipcSessionEvent, duration: began.duration(to: ContinuousClock.now))
            }
        }
        let hook = try unverifiedHookAdmission(
            paneId: paneId, params: params, peerProcess: peerProcess, revalidateClaim: revalidateClaim)
        let instant = hook?.admissionInstant ?? continuousNow()
        let at = hook?.admittedAt ?? now()
        let reason: AgentConnectionRefusalReason
        let eventName: String?
        switch params.report {
        case .refusal(let refusal):
            reason = Self.domainRefusal(refusal)
            eventName = nil
        case .hook(let event, _, _):
            reason = .credentialNotRecognized
            eventName = event.name.rawValue
        }
        do {
            let outcome = try await ingestion.recordUnverifiedStatus(
                paneId: paneId, hook: hook,
                refusal: .init(reason: reason, event: eventName, at: at, intent: .status),
                remainsPresent: { (try? revalidateClaim()) != nil })
            try revalidateClaim()
            // Like the verified path's bound/applied rule: only a hook that takes effect moves activity.
            switch outcome {
            case .hookApplied:
                activityClock?.submit(.init(paneId: paneId, source: .hook, orderingInstant: instant, wallTime: at))
            case .hookAcceptedWithoutStatus, .notAccepted, .refusalRecorded: break
            }
        } catch { throw Self.portError(from: error) }
        return .init(paneId: paneId, disposition: .admitted, correlationId: params.correlationId)
    }

    private func unverifiedHookAdmission(
        paneId: UUID, params: IPCSessionStatusParams, peerProcess: AppIPCPeerProcess?,
        revalidateClaim: @Sendable () throws -> Void
    ) throws -> SessionsHookAdmission? {
        switch params.report {
        case .refusal:
            try revalidateClaim()
            return nil
        case .hook(let event, let provider, let providerSessionId):
            try revalidateClaim()
            guard !providerSessionId.isEmpty, event.conversationId == providerSessionId else {
                throw AppIPCSessionsError(reason: .validationRejected)
            }
            let signal = try Self.providerSignal(for: event)
            let instant = continuousNow()
            let at = now()
            return .init(
                paneId: paneId, providerIdentifier: provider.identifier, providerVersion: provider.version,
                sessionId: providerSessionId, eventName: signal.name, turnId: event.turnId,
                signal: signal, recordId: UUIDv7.generate(), admissionInstant: instant, admittedAt: at,
                observeProcessChain: processChainObservation(
                    peerProcess: peerProcess, providerIdentifier: provider.identifier))
        }
    }

    static func domainRefusal(_ reason: IPCAgentConnectionRefusalReason) -> AgentConnectionRefusalReason {
        switch reason {
        case .credentialNotRecognized: .credentialNotRecognized
        case .paneNotFound: .paneNotFound
        case .paneRetired: .paneRetired
        case .otherWorkspace: .otherWorkspace
        case .intentRequiresToken: .intentRequiresToken
        case .noSessionId: .noSessionId
        case .undecodablePayload: .undecodablePayload
        case .queueFull: .queueFull
        case .appUnavailable: .appUnavailable
        case .deadlineExceeded: .deadlineExceeded
        case .orderingStoreUnavailable: .orderingStoreUnavailable
        }
    }

    static func wireRefusal(_ reason: AgentConnectionRefusalReason) -> IPCAgentConnectionRefusalReason {
        switch reason {
        case .credentialNotRecognized: .credentialNotRecognized
        case .paneNotFound: .paneNotFound
        case .paneRetired: .paneRetired
        case .otherWorkspace: .otherWorkspace
        case .intentRequiresToken: .intentRequiresToken
        case .noSessionId: .noSessionId
        case .undecodablePayload: .undecodablePayload
        case .queueFull: .queueFull
        case .appUnavailable: .appUnavailable
        case .deadlineExceeded: .deadlineExceeded
        case .orderingStoreUnavailable: .orderingStoreUnavailable
        }
    }

    static func wireIntent(_ intent: AgentCallIntent) -> IPCCallIntent {
        switch intent {
        case .status: .status
        case .identity: .identity
        case .message: .message
        case .read: .read
        case .control: .control
        }
    }
}
