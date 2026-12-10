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

    struct CandidateScan: Sendable {
        let candidates: [Candidate]
        let hasIncompleteObservation: Bool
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
        switch await origin(of: peer, credentialPaneId: credentialPaneId) {
        case .ordinary: return .credentialPane
        case .unavailable: return .ignored
        case .sharedAppServer(let serverEndpoint):
            let scan = await candidates(
                excluding: credentialPaneId, conversationId: conversationId, serverEndpoint: serverEndpoint)
            guard !scan.hasIncompleteObservation,
                let target = Self.select(scan.candidates, conversationId: conversationId, cwd: cwd),
                await isCurrent(target, serverEndpoint: serverEndpoint)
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
        switch await origin(of: peer, credentialPaneId: credentialPaneId) {
        case .ordinary:
            guard explicit == nil else {
                throw AppIPCPaneContextError(reason: .notOwnPane)
            }
            return credentialPaneId
        case .unavailable:
            // Origin could not be verified: fail closed instead of silently writing to the credential pane.
            throw AppIPCPaneContextError(reason: .remotePaneRequired)
        case .sharedAppServer(let serverEndpoint):
            guard let serverEndpoint else {
                throw AppIPCPaneContextError(reason: .remotePaneRequired)
            }
            let scan = await candidates(
                excluding: credentialPaneId, conversationId: conversationId, explicit: explicit,
                serverEndpoint: serverEndpoint)
            guard !scan.hasIncompleteObservation else {
                throw AppIPCPaneContextError(reason: .remotePaneRequired)
            }
            let target =
                explicit == nil
                ? conversationId.flatMap { Self.select(scan.candidates, conversationId: $0, cwd: nil) }
                : scan.candidates.first
            guard let target, await isCurrent(target, serverEndpoint: serverEndpoint)
            else { throw AppIPCPaneContextError(reason: .remotePaneRequired) }
            return target.paneId
        }
    }

    @concurrent
    nonisolated func matchesForegroundConversation(paneId: UUID, conversationId: String) async -> Bool {
        guard directory.contains(paneID: paneId, inWorkspace: workspaceId),
            case .found(let session) = await terminalLeaders.observeTerminalSessionID(for: paneId),
            case .found(let leader) = await terminalLeaders.observeTerminalLeader(for: session),
            case .clients(let clients) = processes.codexRemoteClientsObservation(in: leader)
        else { return false }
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

    @concurrent
    nonisolated func origin(of peer: AppIPCPeerProcess?, credentialPaneId: UUID) async -> CodexIPCProcessOrigin {
        let boundary: (session: ZmxSessionID, leader: ZmxProcessIncarnation)?
        if case .found(let session) = await terminalLeaders.observeTerminalSessionID(for: credentialPaneId),
            case .found(let leader) = await terminalLeaders.observeTerminalLeader(for: session)
        {
            boundary = (session, leader)
        } else {
            boundary = nil
        }
        let observed = processes.codexOrigin(
            peer: peer.map { .init(pid: $0.pid, pidVersion: $0.pidVersion) }, terminalLeader: boundary?.leader)
        guard case .ordinary = observed, let boundary else { return observed }
        guard directory.contains(paneID: credentialPaneId, inWorkspace: workspaceId),
            await terminalLeaders.observeTerminalSessionID(for: credentialPaneId) == .found(boundary.session),
            await terminalLeaders.observeTerminalLeader(for: boundary.session) == .found(boundary.leader),
            directory.contains(paneID: credentialPaneId, inWorkspace: workspaceId)
        else { return .unavailable }
        return observed
    }

    private static func matchingClients(
        _ clients: [CodexRemoteClient], serverEndpoint: String?
    ) -> [CodexRemoteClient] {
        guard let serverEndpoint else { return [] }
        return clients.filter { $0.remoteEndpoint == serverEndpoint }
    }

    private func candidates(
        excluding credentialPaneId: UUID, conversationId: String?, explicit: UUID? = nil, serverEndpoint: String?
    ) async -> CandidateScan {
        guard directory.contains(paneID: credentialPaneId, inWorkspace: workspaceId),
            serverEndpoint != nil
        else { return .init(candidates: [], hasIncompleteObservation: false) }
        let paneIds = explicit.map { [$0] } ?? directory.currentOwners().map { $0.paneId.uuid }
        var result: [Candidate] = []
        var incomplete = false
        for paneId in paneIds where paneId != credentialPaneId {
            guard directory.contains(paneID: paneId, inWorkspace: workspaceId) else { continue }
            let session: ZmxSessionID
            switch await terminalLeaders.observeTerminalSessionID(for: paneId) {
            case .found(let value): session = value
            case .absent: continue
            case .unreadable:
                incomplete = true
                continue
            }
            let leader: ZmxProcessIncarnation
            switch await terminalLeaders.observeTerminalLeader(for: session) {
            case .found(let value): leader = value
            case .absent: continue
            case .unreadable:
                incomplete = true
                continue
            }
            let rawClients: [CodexRemoteClient]
            switch processes.codexRemoteClientsObservation(in: leader) {
            case .clients(let observed):
                rawClients = observed
            case .incomplete:
                incomplete = true
                continue
            }
            let clients = Self.matchingClients(rawClients, serverEndpoint: serverEndpoint)
            guard !clients.isEmpty else { continue }
            let binding: SessionsBindingRecord?
            if let conversationId, clients.contains(where: { $0.conversationId == nil }) {
                do {
                    binding = try await ingestion.bindingForProviderConversation(
                        paneId: paneId, providerIdentifier: "codex", providerConversationId: conversationId)
                } catch {
                    incomplete = true
                    continue
                }
            } else {
                binding = nil
            }
            result.append(
                .init(paneId: paneId, leader: leader, clients: clients, hasLiveBinding: binding?.status == .active))
        }
        return .init(candidates: result, hasIncompleteObservation: incomplete)
    }

    private func isCurrent(_ candidate: Candidate, serverEndpoint: String?) async -> Bool {
        guard directory.contains(paneID: candidate.paneId, inWorkspace: workspaceId),
            case .found(let session) = await terminalLeaders.observeTerminalSessionID(for: candidate.paneId),
            case .found(let leader) = await terminalLeaders.observeTerminalLeader(for: session),
            leader == candidate.leader,
            case .clients(let rawClients) = processes.codexRemoteClientsObservation(in: candidate.leader)
        else { return false }
        return directory.contains(paneID: candidate.paneId, inWorkspace: workspaceId)
            && Self.matchingClients(rawClients, serverEndpoint: serverEndpoint) == candidate.clients
    }
}
