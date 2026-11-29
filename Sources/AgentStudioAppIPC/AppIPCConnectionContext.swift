import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

package enum AppIPCConnectionEndCause: Equatable, Sendable {
    case eof
    case error
    case stopping
}

package struct AppIPCConnectionContext: Sendable {
    package let contextId: UUID
    package let peerProcess: AppIPCPeerProcess?
    package let channel: AgentStudioIPCChannel
    package let authenticatedContext: AgentStudioIPCAuthenticatedContext?
    package let actionApprovalBroker: ActionApprovalBroker?
    private let timedGrantLedger: IPCTimedGrantLedger?
    let actionPolicy: AppIPCActionPolicy?
    var actionAuthorization: AppIPCActionAuthorization?
    package var principal: IPCPrincipal? { requestPrincipal ?? authenticatedContext?.principal }
    private let requestPrincipal: IPCPrincipal?
    package let paneClaimAdmission: AppIPCPaneClaimAdmission?
    private let runtimeId: UUID?
    package let replyEnvelopeOverheadBytes: Int
    private let authenticateConnection: @Sendable (IPCAuthLoginParams) async throws -> IPCAuthStatusResult
    private let claimLocalConnection: @Sendable (IPCClaimLocalSessionParams) async throws -> IPCAuthStatusResult
    private let readAuthenticationStatus: @Sendable () -> IPCAuthStatusResult
    package let eventSubscriber: any IPCEventSubscriber
    private let readConnectionEndCause: @Sendable () -> AppIPCConnectionEndCause

    package var connectionEndCause: AppIPCConnectionEndCause { readConnectionEndCause() }

    package init(
        contextId: UUID,
        channel: AgentStudioIPCChannel,
        authenticatedContext: AgentStudioIPCAuthenticatedContext?,
        authenticate: @escaping @Sendable (IPCAuthLoginParams) async throws -> IPCAuthStatusResult,
        authenticationStatus: @escaping @Sendable () -> IPCAuthStatusResult,
        eventSubscriber: any IPCEventSubscriber,
        connectionEndCause: @escaping @Sendable () -> AppIPCConnectionEndCause = { .eof },
        replyEnvelopeOverheadBytes: Int = 0,
        paneClaimAdmission: AppIPCPaneClaimAdmission? = nil,
        runtimeId: UUID? = nil,
        requestPrincipal: IPCPrincipal? = nil,
        peerProcess: AppIPCPeerProcess? = nil,
        claimLocalSession: @escaping @Sendable (IPCClaimLocalSessionParams) async throws -> IPCAuthStatusResult = { _ in
            throw AppIPCTypedMethodRegistrationError.authenticationRequired
        },
        actionApprovalBroker: ActionApprovalBroker? = nil,
        timedGrantLedger: IPCTimedGrantLedger? = nil,
        actionPolicy: AppIPCActionPolicy? = nil
    ) {
        self.requestPrincipal = requestPrincipal
        self.peerProcess = peerProcess
        self.paneClaimAdmission = paneClaimAdmission
        self.runtimeId = runtimeId
        self.contextId = contextId
        self.replyEnvelopeOverheadBytes = replyEnvelopeOverheadBytes
        self.channel = channel
        self.authenticatedContext = authenticatedContext
        self.authenticateConnection = authenticate
        self.claimLocalConnection = claimLocalSession
        self.actionApprovalBroker = actionApprovalBroker
        self.timedGrantLedger = timedGrantLedger
        self.actionPolicy = actionPolicy
        self.readAuthenticationStatus = authenticationStatus
        self.eventSubscriber = eventSubscriber
        self.readConnectionEndCause = connectionEndCause
    }

    func admittingClaim(parameters: Data, intent: IPCCallIntent) throws -> Self {
        guard principal == nil else { return self }
        guard let paneClaimAdmission, let runtimeId else {
            throw AppIPCTypedMethodRegistrationError.authenticationRequired
        }
        let principal = try paneClaimAdmission.admit(
            parameters: parameters, intent: intent, runtimeId: runtimeId, contextId: contextId)
        return Self(
            contextId: contextId, channel: channel, authenticatedContext: nil,
            authenticate: authenticateConnection, authenticationStatus: readAuthenticationStatus,
            eventSubscriber: eventSubscriber, connectionEndCause: readConnectionEndCause,
            replyEnvelopeOverheadBytes: replyEnvelopeOverheadBytes,
            paneClaimAdmission: paneClaimAdmission, runtimeId: runtimeId, requestPrincipal: principal,
            peerProcess: peerProcess, claimLocalSession: claimLocalConnection,
            actionApprovalBroker: actionApprovalBroker, timedGrantLedger: timedGrantLedger,
            actionPolicy: actionPolicy)
    }

    package func revalidatePaneClaim() throws {
        guard case .paneClaim(let paneId, let workspaceId)? = principal?.kind else { return }
        guard let paneClaimAdmission else { throw AppIPCPaneClaimError(reason: .intentRequiresToken) }
        try paneClaimAdmission.validate(.init(paneId: paneId, workspaceId: workspaceId))
    }

    package func authenticate(_ parameters: IPCAuthLoginParams) async throws -> IPCAuthStatusResult {
        try await authenticateConnection(parameters)
    }

    package func claimLocalSession(_ parameters: IPCClaimLocalSessionParams) async throws -> IPCAuthStatusResult {
        try await claimLocalConnection(parameters)
    }

    package func authenticationStatus() -> IPCAuthStatusResult {
        readAuthenticationStatus()
    }

    package var actionRequester: ActionApprovalBroker.Requester? {
        guard let principal else { return nil }
        let originPaneId: UUID?
        switch principal.kind {
        case .spawnedPaneAgent(let boundPaneId, _): originPaneId = UUID(uuidString: boundPaneId)
        case .sameUIDLocal: originPaneId = principal.sessionGrant?.originPaneId
        case .automationClient, .futureMCPClient, .unsafeDebugClient, .paneClaim: return nil
        }
        let claim = principal.sessionClaim
        let label =
            claim.map { "Claimed \($0.displayLabel ?? $0.provider)" }
            ?? (originPaneId == nil ? "Local caller" : "Pane agent")
        return ActionApprovalBroker.Requester(
            claim: claim, originPaneId: originPaneId, sessionKey: principal.sessionGrant?.key,
            label: peerProcess.map { "\(label) · pid \($0.pid)" } ?? label)
    }

    package func hasActionGrant(workspaceIds: Set<UUID>) async -> Bool {
        guard let key = principal?.sessionGrant?.key, let timedGrantLedger else { return false }
        return await timedGrantLedger.hasActiveGrant(for: key, workspaceIds: workspaceIds)
    }

    package func publishApprovalPending(_ prompt: IPCApprovalPromptModel, timeoutSeconds: Int) async {
        let workspaceId: UUID?
        switch prompt.defaultScope {
        case .workspace(let id): workspaceId = id
        case .app: workspaceId = nil
        }
        let event = IPCActionApprovalPending(
            requestId: prompt.requestId, correlationId: prompt.correlationId,
            workspaceId: workspaceId, timeoutSeconds: timeoutSeconds)
        do {
            let notification = try JSONRPCNotification(
                method: IPCActionApprovalPending.methodName, params: JSONRPCCodec.encodeJSONValue(event))
            _ = try await eventSubscriber.deliver(JSONRPCCodec.encodeNotification(notification))
        } catch {
            // Connection output can end while the approval remains re-queryable.
        }
    }

    var ownPaneAssertion: AppIPCOwnPaneAssertion? {
        switch actionAuthorization {
        case .directOwnPane(let assertion): assertion
        case .direct, .approvedExplicitTarget: nil
        case nil: AppIPCOwnPaneAssertion(principal: principal)
        }
    }
}
