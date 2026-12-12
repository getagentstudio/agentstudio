import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import AgentStudioSessions
import Foundation

/// Pane association needs a current binding plus independent process evidence. Global requests need neither.
struct NativeRequestPaneAssociationResolver: Sendable {
    let directory: PaneContextMembershipDirectory
    let workspaceId: UUID
    let terminalLeaders: any PaneTerminalLeaderReading
    let processes: any ProcessChainReading
    let ingestion: SessionsIngestion

    func resolve(provider: String, conversation: String, principal: IPCPrincipal, peer: AppIPCPeerProcess?) async
        -> NativeRequestPaneAssociation?
    {
        var candidates: [NativeRequestPaneAssociation] = []
        for owner in directory.currentOwners() {
            let pane = owner.paneId.uuid
            guard
                let binding = try? await ingestion.bindingForProviderConversation(
                    paneId: pane, providerIdentifier: provider, providerConversationId: conversation),
                binding.status == .active,
                directory.contains(paneID: pane, inWorkspace: workspaceId),
                case .found(let terminal) = await terminalLeaders.observeTerminalSessionID(for: pane),
                case .found(let leader) = await terminalLeaders.observeTerminalLeader(for: terminal)
            else { continue }
            let verified: Bool
            if case .spawnedPaneAgent(let bound, _) = principal.kind, UUID(uuidString: bound) == pane {
                verified = processes.observe(
                    peer: peer.map { .init(pid: $0.pid, pidVersion: $0.pidVersion) }, provider: provider
                )
                .isMainEligible(terminalLeader: leader)
            } else if provider == "codex",
                case .clients(let clients) = processes.codexRemoteClientsObservation(in: leader)
            {
                verified = clients.contains { $0.conversationId?.lowercased() == conversation.lowercased() }
            } else {
                verified = false
            }
            guard verified,
                await terminalLeaders.observeTerminalLeader(for: terminal) == .found(leader),
                directory.contains(paneID: pane, inWorkspace: workspaceId),
                let current = try? await ingestion.bindingForProviderConversation(
                    paneId: pane, providerIdentifier: provider, providerConversationId: conversation),
                current == binding
            else { continue }
            candidates.append(.init(paneId: owner.paneId, bindingGeneration: binding.bindingGenerationId))
        }
        return candidates.count == 1 ? candidates.first : nil
    }
}
