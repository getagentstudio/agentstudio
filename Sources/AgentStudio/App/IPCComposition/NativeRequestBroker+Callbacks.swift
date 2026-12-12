import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation

extension NativeRequestBroker {
    func ask(
        _ params: IPCNativeRequestAskParams, principal: IPCPrincipal, peer: AppIPCPeerProcess?,
        connectionEndCause _: @escaping @Sendable () -> AppIPCConnectionEndCause
    ) async throws -> IPCPaneAskOutcome {
        let (session, observed) = try origin(
            provider: params.provider.identifier, conversation: params.conversationId,
            principal: principal, peer: peer)
        let remaining = params.deadline.timeIntervalSince(wallNow())
        guard session.provider == "claude-code", remaining > 0,
            remaining <= AppPolicies.NativeRequests.callbackMaximumWaitSeconds,
            callbacks[params.requestId] == nil
        else { return .handedBack }
        let matches = matchingTools(
            session: session, id: params.toolId, name: params.toolName, signature: params.toolSignature,
            turn: params.turnId)
        guard matches.count == 1, let tool = matches.first else { return .handedBack }
        let scope = CallbackScope(session: session, toolId: tool.id)
        guard !reservations.contains(scope),
            !callbacks.values.contains(where: { $0.session == session && $0.tool == tool }),
            callbacks.count + reservations.count < AppPolicies.PaneContext.maximumOpenAsks
        else { return .handedBack }
        reservations.insert(scope)
        defer { reservations.remove(scope) }
        let connectionId = UUIDv7.generate()
        guard
            await service.beginNativeRequestConnection(connectionId: connectionId, provider: session.provider)
                == .active
        else { throw AppIPCPaneContextError(reason: .unavailable) }
        let key = NativeRequestKey(
            connectionId: connectionId, provider: session.provider, conversationId: session.conversation,
            requestId: .callback(params.requestId))
        let pane = await association(session.provider, session.conversation, principal, peer)
        let result = await service.openNativeRequest(
            .init(
                key: key, body: params.body, reason: PaneContextIPCMapping.reason(params.reason),
                form: try PaneContextIPCMapping.form(params.form), paneAssociation: pane))
        let record: NativeRequestRecord
        switch result {
        case .created(let value): record = value
        default:
            _ = await service.interruptNativeRequestConnection(connectionId: connectionId)
            throw AppIPCPaneContextError(reason: .unavailable)
        }
        // Completion may have arrived during the storage await. Never reopen its answer capability.
        guard !stopped, observed.isCurrent(), tools[session]?[tool.id] == tool else {
            _ = await service.interruptNativeRequestConnection(connectionId: connectionId)
            return .withdrawn
        }
        let delay = delay
        let wait = Duration.seconds(max(0, params.deadline.timeIntervalSince(wallNow())))
        let expiry = Task { [weak self] in
            do { try await delay.wait(wait) } catch { return }
            await self?.expire(params.requestId, deadlineReached: true)
        }
        callbacks[params.requestId] = .init(session: session, tool: tool, key: key, expiry: expiry)
        let service = service
        let decision = await service.waitForNativeRequestDecision(id: record.id, key: key)
        if Task.isCancelled {
            await expire(params.requestId)
            return .handedBack
        }
        guard let active = callbacks[params.requestId], active.key == key, observed.isCurrent() else {
            return .withdrawn
        }
        switch decision {
        case .answer(let value): return .answered(value: PaneContextIPCMapping.answer(value))
        case .resolved: return .withdrawn
        case .interrupted: return .expired
        case .unavailable:
            await expire(params.requestId)
            throw AppIPCPaneContextError(reason: .unavailable)
        }
    }

    func expire(_ id: UUID, deadlineReached: Bool = false) async {
        guard let callback = callbacks.removeValue(forKey: id) else { return }
        callback.expiry.cancel()
        if !deadlineReached { await callback.expiry.value }
        // The reader may have cancelled this task. Settlement must still commit and be joined.
        let service = service
        let settlement = Task {
            await service.interruptNativeRequestConnection(connectionId: callback.key.connectionId)
        }
        _ = await settlement.value
    }
}
