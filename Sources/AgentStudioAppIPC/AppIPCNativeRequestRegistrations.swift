import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

/// Wire-only boundary for native provider facts and native callback asks. App
/// composition maps it to the existing pane context service.
///
/// Registration has already resolved the app target and checked that the
/// authenticated principal carries one session claim for the same known
/// provider and conversation. That is not process proof: the live port must
/// verify the actual native provider process incarnation and ancestry before
/// any effect, and owns connection discovery, native API subscriptions,
/// correlation and any pane association. It must not infer a pane from a
/// working directory, focus or credential.
package protocol AppIPCNativeRequestsPort: Sendable {
    func reportSessionEvent(
        _ params: IPCNativeSessionEventParams, principal: IPCPrincipal, peerProcess: AppIPCPeerProcess?
    ) async throws -> IPCNativeSessionEventResult

    /// Waits beside the connection reader. EOF or cancellation retires the
    /// request; only an app submission delivered to this callback is
    /// `.answered`, and no other outcome may be read as allow.
    func askRequest(
        _ params: IPCNativeRequestAskParams, principal: IPCPrincipal, peerProcess: AppIPCPeerProcess?,
        connectionEndCause: @escaping @Sendable () -> AppIPCConnectionEndCause
    ) async throws -> IPCPaneAskOutcome
}

/// Composition without a live port refuses with the documented `unavailable`
/// reason. It never records, accepts or answers anything.
package struct UnavailableAppIPCNativeRequestsPort: AppIPCNativeRequestsPort {
    package init() {}

    package func reportSessionEvent(
        _ params: IPCNativeSessionEventParams, principal: IPCPrincipal, peerProcess: AppIPCPeerProcess?
    ) async throws -> IPCNativeSessionEventResult {
        throw AppIPCPaneContextError(reason: .unavailable)
    }

    package func askRequest(
        _ params: IPCNativeRequestAskParams, principal: IPCPrincipal, peerProcess: AppIPCPeerProcess?,
        connectionEndCause: @escaping @Sendable () -> AppIPCConnectionEndCause
    ) async throws -> IPCPaneAskOutcome {
        throw AppIPCPaneContextError(reason: .unavailable)
    }
}

extension AppIPCBuiltInMethodRegistrations {
    static func nativeRequestRegistrations(inputs: AppIPCBuiltInRegistrationInputs) throws
        -> [AnyAppIPCMethodRegistration]
    {
        let descriptors = inputs.catalog.nativeRequests
        let port = inputs.ports.nativeRequestsPort
        return try [
            AppIPCTypedMethodRegistration(
                descriptorRepresentations: try inputs.descriptorRepresentations(for: descriptors.sessionEvent),
                correlation: .required(\.correlationId),
                resolveTarget: { parameters, context, _ in
                    _ = try AppIPCNativeRequestSupport.claimedPrincipal(
                        context: context, provider: parameters.provider,
                        conversationId: parameters.event.conversationId)
                    return AppIPCNativeRequestSupport.appTarget(parameters)
                },
                connectionHandler: { parameters, context, _ in
                    let principal = try AppIPCNativeRequestSupport.claimedPrincipal(
                        context: context, provider: parameters.provider,
                        conversationId: parameters.event.conversationId)
                    let result = try await port.reportSessionEvent(
                        parameters, principal: principal, peerProcess: context.peerProcess)
                    guard result.correlationId == parameters.correlationId else {
                        throw AppIPCPaneContextError(reason: .internalError)
                    }
                    return result
                },
                execution: .inline
            ).erase(),
            AppIPCTypedMethodRegistration(
                descriptorRepresentations: try inputs.descriptorRepresentations(for: descriptors.requestAsk),
                correlation: .required(\.correlationId),
                resolveTarget: { parameters, context, _ in
                    try AppIPCNativeRequestSupport.validateCallbackIdentity(parameters.requestId)
                    _ = try AppIPCNativeRequestSupport.claimedPrincipal(
                        context: context, provider: parameters.provider, conversationId: parameters.conversationId)
                    return AppIPCNativeRequestSupport.appTarget(parameters)
                },
                connectionHandler: { parameters, context, _ in
                    let principal = try AppIPCNativeRequestSupport.claimedPrincipal(
                        context: context, provider: parameters.provider, conversationId: parameters.conversationId)
                    return try await port.askRequest(
                        parameters, principal: principal, peerProcess: context.peerProcess,
                        connectionEndCause: { context.connectionEndCause })
                },
                execution: .waitsBesideReader
            ).erase(),
        ]
    }
}

enum AppIPCNativeRequestSupport {
    /// The caller's own session claim must name exactly this known provider and
    /// conversation. A pane claim never reaches a native method.
    static func claimedPrincipal(
        context: AppIPCConnectionContext, provider: IPCSessionProviderIdentity, conversationId: String
    ) throws -> IPCPrincipal {
        guard let principal = context.principal else {
            throw AppIPCTypedMethodRegistrationError.authenticationRequired
        }
        if case .paneClaim = principal.kind { throw AppIPCPaneClaimError(reason: .intentRequiresToken) }
        guard IPCNativeSessionProvider.isKnown(provider.identifier) else {
            throw AppIPCPaneContextError(reason: .invalidField, field: "provider.identifier")
        }
        guard !isBlank(conversationId) else {
            throw AppIPCPaneContextError(reason: .invalidField, field: "conversationId")
        }
        guard let claim = principal.sessionClaim, !isBlank(claim.provider), !isBlank(claim.sessionId),
            claim.provider == provider.identifier, claim.sessionId == conversationId
        else {
            throw AuthorizationError(reason: .unauthorized)
        }
        return principal
    }

    /// A native callback identity is the invocation's own UUIDv7.
    static func validateCallbackIdentity(_ requestId: UUID) throws {
        guard requestId.uuid.6 >> 4 == 7 else {
            throw AppIPCPaneContextError(reason: .invalidField, field: "requestId")
        }
    }

    static func appTarget<Parameters: Sendable>(_ parameters: Parameters) -> AppIPCTargetResolution<Parameters> {
        AppIPCTargetResolution(parameters: parameters, canonicalHandle: nil, target: .app, resolvedPaneIds: [])
    }

    private static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
