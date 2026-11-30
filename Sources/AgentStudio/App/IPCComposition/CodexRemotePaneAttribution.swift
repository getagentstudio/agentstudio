import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import AgentStudioSessions
import Foundation

/// Joins the existing membership directory, terminal leaders and Sessions bindings
/// on demand. The caller retains its credential and can never obtain a target token.
struct CodexRemotePaneAttribution: Sendable {
    struct Candidate: Sendable {
        let paneId: UUID
        let leader: ZmxProcessIncarnation
        let clients: [CodexRemoteClient]
        let hasLiveBinding: Bool
    }

    enum HookTarget: Sendable {
        case credentialPane
        case remote(Candidate)
        case ignored
    }

    let directory: PaneContextMembershipDirectory
    let workspaceId: UUID
    let terminalLeaders: any PaneTerminalLeaderReading
    let processes: any ProcessChainReading
    let ingestion: SessionsIngestion

    @concurrent
    nonisolated func hookTarget(
        credentialPaneId: UUID, conversationId: String, cwd: String?, peer: AppIPCPeerProcess?
    ) async -> HookTarget {
        switch origin(of: peer) {
        case .ordinary: return .credentialPane
        case .unavailable: return .ignored
        case .sharedAppServer:
            let candidates = await candidates(excluding: credentialPaneId, conversationId: conversationId)
            guard let target = Self.select(candidates, conversationId: conversationId, cwd: cwd),
                await isCurrent(target)
            else { return .ignored }
            return .remote(target)
        }
    }

    @concurrent
    nonisolated func writeTarget(
        credentialPaneId: UUID, handle: String, writer: IPCPaneWriterClaim?, peer: AppIPCPeerProcess?
    ) async throws -> UUID {
        let explicit = UUID(uuidString: handle)
        guard handle == "self" || explicit != nil else {
            throw AppIPCPaneContextError(reason: .invalidField, field: "pane")
        }
        let conversationId = writer?.provider == "codex" ? writer?.conversationId : nil
        switch origin(of: peer) {
        case .ordinary:
            guard explicit == nil else {
                throw AppIPCPaneContextError(reason: .notOwnPane)
            }
            return credentialPaneId
        case .unavailable:
            guard explicit == nil, conversationId == nil else {
                throw AppIPCPaneContextError(reason: .remotePaneRequired)
            }
            return credentialPaneId
        case .sharedAppServer:
            let candidates = await candidates(
                excluding: credentialPaneId, conversationId: conversationId, explicit: explicit)
            let target =
                explicit == nil
                ? conversationId.flatMap { Self.select(candidates, conversationId: $0, cwd: nil) }
                : candidates.first
            guard let target, await isCurrent(target)
            else { throw AppIPCPaneContextError(reason: .remotePaneRequired) }
            return target.paneId
        }
    }

    @concurrent
    nonisolated func matchesForegroundConversation(paneId: UUID, conversationId: String) async -> Bool {
        guard directory.contains(paneID: paneId, inWorkspace: workspaceId),
            let session = await terminalLeaders.terminalSessionID(for: paneId),
            let leader = await terminalLeaders.terminalLeader(for: session)
        else { return false }
        let clients = processes.codexRemoteClients(in: leader)
        let matches = clients.contains { $0.conversationId?.lowercased() == conversationId.lowercased() }
        return matches && directory.contains(paneID: paneId, inWorkspace: workspaceId)
    }

    static func select(_ candidates: [Candidate], conversationId: String, cwd: String?) -> Candidate? {
        let conversation = conversationId.lowercased()
        let exact = candidates.filter { candidate in
            candidate.clients.contains { $0.conversationId?.lowercased() == conversation }
                || (candidate.hasLiveBinding && candidate.clients.contains { $0.conversationId == nil })
        }
        if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
        guard let cwd, cwd.hasPrefix("/") else { return nil }
        let directory = (cwd as NSString).standardizingPath
        let matches = candidates.filter { candidate in
            candidate.clients.contains { client in
                guard client.conversationId == nil, let candidateDirectory = client.cwd else { return false }
                return (candidateDirectory as NSString).standardizingPath == directory
            }
        }
        return matches.count == 1 ? matches.first : nil
    }

    func origin(of peer: AppIPCPeerProcess?) -> CodexIPCProcessOrigin {
        processes.codexOrigin(peer: peer.map { .init(pid: $0.pid, pidVersion: $0.pidVersion) })
    }

    private func candidates(excluding credentialPaneId: UUID, conversationId: String?, explicit: UUID? = nil) async
        -> [Candidate]
    {
        guard directory.contains(paneID: credentialPaneId, inWorkspace: workspaceId) else { return [] }
        let paneIds = explicit.map { [$0] } ?? directory.currentOwners().map { $0.paneId.uuid }
        var result: [Candidate] = []
        for paneId in paneIds where paneId != credentialPaneId {
            guard directory.contains(paneID: paneId, inWorkspace: workspaceId),
                let session = await terminalLeaders.terminalSessionID(for: paneId),
                let leader = await terminalLeaders.terminalLeader(for: session)
            else { continue }
            let clients = processes.codexRemoteClients(in: leader)
            guard !clients.isEmpty else { continue }
            let binding =
                if let conversationId, clients.contains(where: { $0.conversationId == nil }) {
                    try? await ingestion.bindingForProviderConversation(
                        paneId: paneId, providerIdentifier: "codex", providerConversationId: conversationId)
                } else {
                    Optional<SessionsBindingRecord>.none
                }
            result.append(
                .init(paneId: paneId, leader: leader, clients: clients, hasLiveBinding: binding?.status == .active))
        }
        return result
    }

    private func isCurrent(_ candidate: Candidate) async -> Bool {
        guard directory.contains(paneID: candidate.paneId, inWorkspace: workspaceId),
            let session = await terminalLeaders.terminalSessionID(for: candidate.paneId),
            await terminalLeaders.terminalLeader(for: session) == candidate.leader
        else { return false }
        return directory.contains(paneID: candidate.paneId, inWorkspace: workspaceId)
            && processes.codexRemoteClients(in: candidate.leader) == candidate.clients
    }
}
