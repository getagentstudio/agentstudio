import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation

/// Provider connections and callbacks are capabilities. Core remains the request state owner.
actor NativeRequestBroker {
    typealias Association =
        @Sendable (String, String, IPCPrincipal, AppIPCPeerProcess?) async -> NativeRequestPaneAssociation?
    struct Session: Hashable, Sendable {
        let provider: String
        let conversation: String
        let pid: Int32
        let startSeconds: UInt64
        let startMicroseconds: UInt64
    }
    struct Tool: Equatable, Sendable {
        let id: String
        let name: String
        let signature: String
        let turn: String?
    }
    struct Callback {
        let session: Session
        let tool: Tool
        let key: NativeRequestKey
        let expiry: Task<Void, Never>
    }
    struct CallbackScope: Hashable {
        let session: Session
        let toolId: String
    }

    let service: PaneContextService
    let processes: any ProcessChainReading
    let association: Association
    let delay: AsyncDelay
    let wallNow: @Sendable () -> Date
    var tools: [Session: [String: Tool]] = [:]
    var callbacks: [UUID: Callback] = [:]
    var codex: [String: CodexNativeRequestConnection] = [:]
    var stopped = false
    var reservations: Set<CallbackScope> = []
    var endedTurns: [Session: Set<String>] = [:]
    var completedTools: [Session: Set<String>] = [:]

    init(
        service: PaneContextService, processes: any ProcessChainReading,
        association: @escaping Association = { _, _, _, _ in nil },
        clock: (any Clock<Duration> & Sendable)? = nil,
        wallNow: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.service = service
        self.processes = processes
        self.association = association
        delay = clock.map(AsyncDelay.clock) ?? .taskSleep
        self.wallNow = wallNow
    }

    func origin(provider: String, conversation: String, principal: IPCPrincipal, peer: AppIPCPeerProcess?)
        throws -> (Session, NativeProviderProcessOrigin)
    {
        guard !stopped, !conversation.isEmpty, conversation.utf8.count <= 512,
            principal.sessionClaim?.provider == provider, principal.sessionClaim?.sessionId == conversation,
            let observed = processes.nativeProviderOrigin(
                peer: peer.map { .init(pid: $0.pid, pidVersion: $0.pidVersion) }, provider: provider)
        else { throw AuthorizationError(reason: .unauthorized) }
        return (
            .init(
                provider: provider, conversation: conversation, pid: observed.process.pid,
                startSeconds: observed.process.startSeconds, startMicroseconds: observed.process.startMicroseconds),
            observed
        )
    }

    func report(
        _ params: IPCNativeSessionEventParams, principal: IPCPrincipal, peer: AppIPCPeerProcess?
    ) async throws -> IPCNativeSessionEventResult {
        let (session, observed) = try origin(
            provider: params.provider.identifier, conversation: params.event.conversationId,
            principal: principal, peer: peer)
        let event = params.event
        if session.provider == "codex" {
            if let path = Self.codexSocketPath(observed: observed.endpoint, reported: params.codexSocketPath) {
                let identity = "\(session.pid):\(session.startSeconds):\(session.startMicroseconds):\(path)"
                if event.name == .sessionEnd {
                    // Session end only reaches the exact process/endpoint connection that already exists.
                    // It never starts, attaches, or resumes one.
                    await codex[identity]?.endConversation(session.conversation)
                    return .init(disposition: .accepted, correlationId: params.correlationId)
                }
                let connection: CodexNativeRequestConnection
                if let existing = codex[identity], await existing.isUsable() {
                    connection = existing
                } else {
                    await codex[identity]?.stop()
                    let associate = association
                    connection = CodexNativeRequestConnection(
                        service: service, origin: observed, socketPath: path,
                        association: { thread in await associate("codex", thread, principal, peer) })
                    codex[identity] = connection
                }
                await connection.attach(thread: session.conversation)
            }
        } else if session.provider == "claude-code" {
            if event.name != .sessionEnd, let reported = event.turnId,
                endedTurns[session]?.contains(reported) == true
            {
                return .init(disposition: .ignored, correlationId: params.correlationId)
            }
            switch event.name {
            case .toolActivity, .question:
                if let id = event.toolId, let name = event.toolName, let signature = params.toolSignature,
                    completedTools[session]?.contains(id) != true
                {
                    tools[session, default: [:]][id] = .init(
                        id: id, name: name, signature: signature, turn: event.turnId)
                }
            case .toolCompleted, .toolFailed:
                if let id = event.toolId { completedTools[session, default: []].insert(id) }
                let matching: [Tool]
                if let id = event.toolId, let tool = tools[session]?[id],
                    event.toolName == nil || event.toolName == tool.name
                {
                    // Native tool identity survives updatedInput adding the human's answers.
                    matching = [tool]
                } else {
                    matching = matchingTools(
                        session: session, id: nil, name: event.toolName,
                        signature: params.toolSignature, turn: event.turnId)
                }
                if matching.count == 1, let tool = matching.first {
                    await resolve(session: session, tool: tool)
                    tools[session]?.removeValue(forKey: tool.id)
                }
            case .turnDone, .turnAbort, .turnFailed, .sessionEnd:
                if let turn = event.turnId { endedTurns[session, default: []].insert(turn) }
                let active = callbacks.filter {
                    $0.value.session == session && (event.name == .sessionEnd || $0.value.tool.turn == event.turnId)
                }
                for (id, callback) in active {
                    callbacks.removeValue(forKey: id)
                    callback.expiry.cancel()
                    await callback.expiry.value
                    _ = await service.resolveNativeRequest(key: callback.key)
                }
                if event.name == .sessionEnd {
                    tools.removeValue(forKey: session)
                    completedTools.removeValue(forKey: session)
                    endedTurns.removeValue(forKey: session)
                } else {
                    tools[session] = tools[session]?.filter { $0.value.turn != event.turnId }
                }
            case .turnStart:
                // Hooks can arrive out of order. The native turn ID scopes tools; a late start cannot erase them.
                break
            default: break
            }
        }
        return .init(disposition: .accepted, correlationId: params.correlationId)
    }

    /// A reported path is only a candidate. The transport independently checks the actual socket peer.
    static func codexSocketPath(observed: String?, reported: String?) -> String? {
        for candidate in [observed, reported].compactMap({ $0 }) {
            let path = candidate.hasPrefix("unix://") ? String(candidate.dropFirst(7)) : candidate
            if path.hasPrefix("/"), !path.contains("\0"), path.utf8.count < 104 { return path }
        }
        return nil
    }

    func matchingTools(session: Session, id: String?, name: String?, signature: String?, turn: String? = nil) -> [Tool]
    {
        guard let name, let signature else { return [] }
        return (tools[session] ?? [:]).values.filter {
            $0.name == name && $0.signature == signature && $0.turn == turn && (id == nil || $0.id == id)
        }
    }

    func resolve(session: Session, tool: Tool) async {
        let active = callbacks.filter { $0.value.session == session && $0.value.tool == tool }
        for (id, callback) in active {
            callbacks.removeValue(forKey: id)
            callback.expiry.cancel()
            await callback.expiry.value
            _ = await service.resolveNativeRequest(key: callback.key)
        }
    }

    func stop() async {
        stopped = true
        let connections = Array(codex.values)
        codex.removeAll()
        for connection in connections { await connection.stop() }
        let active = callbacks.values
        callbacks.removeAll()
        tools.removeAll()
        for callback in active {
            callback.expiry.cancel()
            await callback.expiry.value
            _ = await service.interruptNativeRequestConnection(connectionId: callback.key.connectionId)
        }
    }
}
