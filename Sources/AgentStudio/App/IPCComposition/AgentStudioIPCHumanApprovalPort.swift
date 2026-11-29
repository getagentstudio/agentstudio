import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation
import Synchronization

@MainActor
final class AgentStudioIPCHumanApprovalPort: AppIPCPermissionApprovalPort, AppIPCActionApprovalObserver {
    private nonisolated let updates = ApprovalPresentationUpdates()
    private weak var server: AgentStudioAppIPCServer?
    private weak var presentation: AgentApprovalPresentationAtom?
    private var publicationTask: Task<Void, Never>?

    nonisolated func decision(for _: PermissionRecord, requester _: IPCPrincipal) -> ApprovalPolicyDecision {
        .ask
    }

    func startPublishing(
        server: AgentStudioAppIPCServer, presentation: AgentApprovalPresentationAtom
    ) {
        precondition(publicationTask == nil)
        self.server = server
        self.presentation = presentation
        publicationTask = Task { [updates] in
            await updates.publishSnapshots { [weak presentation] snapshot in presentation?.apply(snapshot) }
        }
    }

    func finishPublishing() async {
        server = nil
        updates.finish()
        await publicationTask?.value
        publicationTask = nil
        presentation?.apply(.empty)
        presentation = nil
    }

    func submitDecision(requestId: UUID, decision: IPCApprovalDecision) async {
        guard let broker = server?.actionApprovalBroker else { return }
        // A prompt can settle while the user is interacting with its card.
        _ = try? await broker.resolve(requestId: requestId, decision: decision)
    }

    func revokeGrant(grantId: UUID) async {
        await server?.revokeTimedActionGrant(grantId: grantId)
    }

    @concurrent
    nonisolated func dismissAllNotices() async {
        updates.clearNotices()
    }

    nonisolated func pendingApprovalsDidChange(_ approvals: [IPCApprovalPromptModel]) {
        updates.replacePending(approvals.map(AgentStudioIPCApprovalProjection.pendingApproval))
    }

    nonisolated func activeGrantsDidChange(_ grants: [IPCTimedSessionGrant]) {
        updates.replaceGrants(grants.map(AgentStudioIPCApprovalProjection.activeGrant))
    }

    nonisolated func actionDidSettle(_ settlement: ActionApprovalBroker.Settlement) {
        updates.append(AgentStudioIPCApprovalProjection.notice(settlement))
    }
}

/// The broker and ledger publish full values from independent actor lanes.
/// Keep their latest values and bounded settled notices together before waking the UI.
final class ApprovalPresentationUpdates: Sendable {
    private struct State {
        var pending: [SidebarPendingApprovalPresentation] = []
        var grants: [SidebarActiveGrantPresentation] = []
        var notices: [SidebarActionNotice] = []

        var snapshot: SidebarApprovalAttentionSnapshot {
            .init(pendingApprovals: pending, activeGrants: grants, recentNotices: notices)
        }
    }

    private let state = Mutex(State())
    private let pendingPublication = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func replacePending(_ approvals: [SidebarPendingApprovalPresentation]) {
        state.withLock { $0.pending = approvals }
        pendingPublication.continuation.yield(())
    }

    func replaceGrants(_ grants: [SidebarActiveGrantPresentation]) {
        state.withLock { $0.grants = grants }
        pendingPublication.continuation.yield(())
    }

    func append(_ notice: SidebarActionNotice) {
        state.withLock {
            $0.notices.insert(notice, at: 0)
            if $0.notices.count > AppPolicies.PaneContext.maximumUnreadNotices { $0.notices.removeLast() }
        }
        pendingPublication.continuation.yield(())
    }

    func clearNotices() {
        state.withLock { $0.notices.removeAll() }
        pendingPublication.continuation.yield(())
    }

    @concurrent
    nonisolated func publishSnapshots(_ apply: @MainActor @Sendable (SidebarApprovalAttentionSnapshot) -> Void) async {
        var published = SidebarApprovalAttentionSnapshot.empty
        for await _ in pendingPublication.stream {
            let snapshot = state.withLock { $0.snapshot }
            guard published != snapshot else { continue }
            published = snapshot
            await apply(snapshot)
        }
    }

    func finish() {
        pendingPublication.continuation.finish()
    }
}
