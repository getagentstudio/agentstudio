import AgentStudioAppIPC
import AgentStudioIPCTransport
import AgentStudioProgrammaticControl

extension NativeRequestBroker: AppIPCNativeRequestsPort {
    func reportSessionEvent(
        _ params: IPCNativeSessionEventParams, principal: IPCPrincipal, peerProcess: AppIPCPeerProcess?
    ) async throws -> IPCNativeSessionEventResult {
        try await report(params, principal: principal, peer: peerProcess)
    }

    func askRequest(
        _ params: IPCNativeRequestAskParams, principal: IPCPrincipal, peerProcess: AppIPCPeerProcess?,
        connectionEndCause: @escaping @Sendable () -> AppIPCConnectionEndCause
    ) async throws -> IPCPaneAskOutcome {
        try await ask(params, principal: principal, peer: peerProcess, connectionEndCause: connectionEndCause)
    }
}
