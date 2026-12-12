import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import Foundation
import Synchronization

@MainActor
final class AgentStudioIPCHumanApprovalPort: AppIPCPermissionApprovalPort, AppIPCActionApprovalObserver {
    private nonisolated let updates = ApprovalPresentationUpdates()
    private weak var server: AgentStudioAppIPCServer?
    private weak var presentation: AgentApprovalPresentationAtom?
    private var publicationTask: Task<Void, Never>?
    private var nativePublicationTask: Task<Void, Never>?
    private var nativeService: PaneContextService?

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
            await updates.publishSnapshots { [weak presentation] snapshot in
                presentation?.apply(snapshot)
            }
        }
    }

    func finishPublishing() async {
        server = nil
        nativePublicationTask?.cancel()
        await nativePublicationTask?.value
        nativePublicationTask = nil
        nativeService = nil
        updates.finish()
        await publicationTask?.value
        publicationTask = nil
        presentation?.apply(.empty)
        presentation = nil
    }

    func submitDecision(requestId: UUID, decision: IPCApprovalDecision) async {
        guard let broker = server?.actionApprovalBroker else { return }
        await Self.resolve(broker, updates: updates, requestId: requestId, decision: decision)
    }

    func startNativeRequestPublishing(service: PaneContextService) {
        precondition(nativePublicationTask == nil)
        nativeService = service
        nativePublicationTask = Task { [updates] in
            await Self.publishNativeRequests(service: service, updates: updates)
        }
    }

    func submitNativeRequest(id: UUID, draft: AskFormDraft) async {
        guard let nativeService else { return }
        if case .unavailable(let failure) = await NativeRequestUIProjection.submit(
            service: nativeService, id: id, draft: draft)
        {
            await updates.replaceNativeRequests(.unavailable(failure))
        }
    }

    func nativeRequestBelongsToPane(id: UUID, pane: UUID) async -> Bool {
        guard let nativeService else { return false }
        return await Self.nativeRequestBelongsToPane(service: nativeService, id: id, pane: pane)
    }

    @concurrent
    private nonisolated static func nativeRequestBelongsToPane(service: PaneContextService, id: UUID, pane: UUID) async
        -> Bool
    {
        guard case .available(let snapshot) = await service.nativeRequests(for: .init(existingUUID: pane)) else {
            return false
        }
        return snapshot.pending.contains { $0.id.uuid == id }
    }

    @concurrent
    private nonisolated static func publishNativeRequests(
        service: PaneContextService, updates: ApprovalPresentationUpdates
    ) async {
        let stream = await service.nativeRequestSnapshots()
        for await snapshot in stream {
            guard !Task.isCancelled else { return }
            await updates.replaceNativeRequests(snapshot)
        }
    }

    func revokeGrant(grantId: UUID) async {
        guard let server else { return }
        await Self.revoke(server, updates: updates, grantId: grantId)
    }

    @concurrent
    private nonisolated static func resolve(
        _ broker: ActionApprovalBroker, updates: ApprovalPresentationUpdates, requestId: UUID,
        decision: IPCApprovalDecision
    ) async {
        guard updates.beginDecision(requestId: requestId, decision: decision) else { return }
        if (try? await broker.resolve(requestId: requestId, decision: decision)) != decision {
            updates.discardDecision(requestId)
        }
    }

    @concurrent
    private nonisolated static func revoke(
        _ server: AgentStudioAppIPCServer, updates: ApprovalPresentationUpdates, grantId: UUID
    ) async {
        guard let grant = updates.grantToRevoke(grantId) else { return }
        let revoked = await server.revokeTimedActionGrant(grantId: grantId)
        updates.finishRevocation(grant, revoked: revoked)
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
        let outcome: ApprovalPresentationUpdates.SettlementOutcome
        switch settlement {
        case .receipt: outcome = .receipt
        case .failed(_, _, .approvalDenied): outcome = .denied
        case .cancelled: outcome = .cancelled
        case .failed: outcome = .failed
        }
        updates.settle(AgentStudioIPCApprovalProjection.notice(settlement), outcome: outcome)
    }
}

/// The broker and ledger publish full values from independent actor lanes.
/// Keep their latest values and bounded settled notices together before waking the UI.
final class ApprovalPresentationUpdates: Sendable {
    enum SettlementOutcome { case receipt, denied, cancelled, failed, other }

    private struct State {
        var pending: [SidebarPendingApprovalPresentation] = []
        var grants: [SidebarActiveGrantPresentation] = []
        var notices: [SidebarActionNotice] = []
        var decisions: [UUID: (SidebarPendingApprovalPresentation, IPCApprovalDecision)] = [:]
        var revoking: Set<UUID> = []
        var nativeRequests: [NativeRequestRowModel] = []
        var nativeRevision: UInt64?

        mutating func append(_ notice: SidebarActionNotice) {
            notices.insert(notice, at: 0)
            if notices.count > AppPolicies.PaneContext.maximumUnreadNotices { notices.removeLast() }
        }

        var snapshot: SidebarApprovalAttentionSnapshot {
            .init(
                pendingApprovals: pending, activeGrants: grants, recentNotices: notices, nativeRequests: nativeRequests)
        }
    }

    private let state = Mutex(State())
    private let pendingPublication = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    @concurrent
    nonisolated func replaceNativeRequests(_ outcome: NativeRequestSnapshotOutcome) async {
        let revision: UInt64?
        let prepared: [NativeRequestRowModel]?
        switch outcome {
        case .available(let snapshot):
            revision = snapshot.revision
            prepared = await NativeRequestUIProjection.rows(snapshot)
        case .unavailable:
            revision = nil
            prepared = nil
        }
        let changed = state.withLock { state in
            if let revision, let previous = state.nativeRevision, revision < previous { return false }
            let rows = prepared ?? state.nativeRequests.map { $0.unavailable() }
            if let revision { state.nativeRevision = revision }
            guard rows != state.nativeRequests else { return false }
            state.nativeRequests = rows
            return true
        }
        if changed { pendingPublication.continuation.yield(()) }
    }

    func replacePending(_ approvals: [SidebarPendingApprovalPresentation]) {
        state.withLock { $0.pending = approvals }
        pendingPublication.continuation.yield(())
    }

    func replaceGrants(_ grants: [SidebarActiveGrantPresentation]) {
        state.withLock { state in
            state.grants = grants.map { grant in
                let workspaceName =
                    state.grants.first { $0.grantId == grant.grantId }?.workspaceName
                    ?? state.decisions.values.first { $0.0.defaultScope == grant.scope }?.0.actions.first?.workspaceName
                return SidebarActiveGrantPresentation(
                    grantId: grant.grantId, requesterLabel: grant.requesterLabel, scope: grant.scope,
                    grantedAt: grant.grantedAt, expiresAt: grant.expiresAt, workspaceName: workspaceName)
            }
        }
        pendingPublication.continuation.yield(())
    }

    func beginDecision(requestId: UUID, decision: IPCApprovalDecision) -> Bool {
        state.withLock { state in
            guard state.decisions[requestId] == nil,
                let request = state.pending.first(where: { $0.requestId == requestId })
            else { return false }
            state.decisions[requestId] = (request, decision)
            return true
        }
    }

    func discardDecision(_ requestId: UUID) {
        state.withLock { _ = $0.decisions.removeValue(forKey: requestId) }
    }

    func grantToRevoke(_ grantId: UUID) -> SidebarActiveGrantPresentation? {
        state.withLock { state in
            guard let grant = state.grants.first(where: { $0.grantId == grantId }),
                state.revoking.insert(grantId).inserted
            else { return nil }
            return grant
        }
    }

    func finishRevocation(_ grant: SidebarActiveGrantPresentation, revoked: Bool) {
        let now = Date()
        state.withLock { state in
            state.revoking.remove(grant.grantId)
            guard revoked else { return }
            let scopeLabel: String =
                switch grant.scope {
                case .app: "All workspaces"
                case .workspace(let id): "Workspace: \(grant.workspaceName ?? String(id.uuidString.suffix(8)))"
                }
            let duration = IPCActionTimedGrantPolicy.windowOption(
                forGrantInterval: grant.expiresAt.timeIntervalSince(grant.grantedAt))
            state.append(
                .init(
                    id: grant.grantId, correlationId: grant.grantId,
                    title: "\(duration.grantPrefix) grant · \(scopeLabel)",
                    entries: ["Revoked"], createdAt: now, outcome: .revoked, caller: grant.requesterLabel,
                    target: scopeLabel))
        }
        pendingPublication.continuation.yield(())
    }

    func settle(_ notice: SidebarActionNotice, outcome: SettlementOutcome = .other) {
        let now = Date()
        state.withLock { state in
            let review = state.decisions.removeValue(forKey: notice.id)
            let request = review?.0 ?? state.pending.first { $0.requestId == notice.id }
            let preview = request?.actions.first
            let title = preview.map { ApprovalsPopoverModel.resolvedActionTitle($0) } ?? notice.title
            let resolution = review.flatMap { Self.resolution($0.1, outcome: outcome) } ?? notice.title
            var entries = notice.entries
            if resolution != notice.title, notice.entries.isEmpty { entries.insert(notice.title, at: 0) }
            if title != resolution { entries.insert(resolution, at: 0) }
            let noticeOutcome: SidebarActionNotice.Outcome =
                switch outcome {
                case .receipt: notice.outcome
                case .denied: .denied
                case .cancelled: .cancelled
                case .failed: .failed
                case .other: notice.outcome
                }
            let grantedWindowDurationSeconds: Int?
            if case .receipt = outcome, case .allowForWindow(let seconds, _)? = review?.1 {
                grantedWindowDurationSeconds = seconds
            } else {
                grantedWindowDurationSeconds = nil
            }
            state.append(
                .init(
                    id: notice.id, correlationId: notice.correlationId, title: title, entries: entries, createdAt: now,
                    outcome: noticeOutcome, caller: request?.requesterLabel, target: preview?.destination,
                    method: preview?.method, commandSummary: preview?.summary, targetPaneId: preview?.targetPaneId,
                    grantedWindowDurationSeconds: grantedWindowDurationSeconds))
        }
        pendingPublication.continuation.yield(())
    }

    private static func resolution(_ decision: IPCApprovalDecision, outcome: SettlementOutcome) -> String? {
        switch (decision, outcome) {
        case (.approveOnce, .receipt): return "Approved once"
        case (.allowForWindow(let seconds, .workspace), .receipt):
            let phrase =
                IPCActionTimedGrantPolicy.windowOption(forDurationSeconds: seconds)?.durationPhrase
                ?? "\(seconds) seconds"
            return "Allowed for \(phrase) (workspace)"
        case (.allowForWindow(let seconds, .app), .receipt):
            let phrase =
                IPCActionTimedGrantPolicy.windowOption(forDurationSeconds: seconds)?.durationPhrase
                ?? "\(seconds) seconds"
            return "Allowed for \(phrase) (all workspaces)"
        case (.deny(let reason), .denied): return reason.map { "Denied · \($0)" } ?? "Denied"
        default: return nil
        }
    }

    var currentSnapshot: SidebarApprovalAttentionSnapshot {
        state.withLock { $0.snapshot }
    }

    func clearNotices() {
        state.withLock { $0.notices.removeAll() }
        pendingPublication.continuation.yield(())
    }

    @concurrent
    nonisolated func publishSnapshots(_ apply: @MainActor @Sendable (ApprovalsPopoverModel) -> Void) async {
        var published = SidebarApprovalAttentionSnapshot.empty
        for await _ in pendingPublication.stream {
            let snapshot = state.withLock { $0.snapshot }
            guard published != snapshot else { continue }
            published = snapshot
            await apply(ApprovalsPopoverModel.prepare(snapshot))
        }
    }

    func finish() {
        pendingPublication.continuation.finish()
    }
}
