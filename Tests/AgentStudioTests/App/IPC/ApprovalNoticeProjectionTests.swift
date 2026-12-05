import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation
import Testing

@testable import AgentStudio
@testable import AgentStudioAppIPC

@Suite("IPC approval notice projection")
struct ApprovalNoticeProjectionTests {
    @Test("Cancelling approval preserves the request identity and names the cancellation")
    func cancelledApprovalProjectsNotice() {
        let requestId = UUIDv7.generate()
        let correlationId = UUIDv7.generate()
        let notice = AgentStudioIPCApprovalProjection.notice(
            .cancelled(requestId: requestId, correlationId: correlationId))
        #expect(notice.id == requestId)
        #expect(notice.correlationId == correlationId)
        #expect(notice.title == "Approval cancelled")
    }

    @Test("Failed pane start and action entry receipts project a failed notice outcome")
    func failedReceiptProjectsFailedOutcome() throws {
        let startPayload = try JSONDecoder().decode(
            JSONValue.self, from: JSONEncoder().encode(IPCPaneStartResult.failed(reason: .executionFailed)))
        let startNotice = AgentStudioIPCApprovalProjection.notice(
            .receipt(
                .init(
                    requestId: UUIDv7.generate(), correlationId: UUIDv7.generate(), result: startPayload,
                    grantExpiresAt: nil, sessionGrantToken: nil)))
        #expect(startNotice.outcome == .failed)

        let entriesPayload = try JSONDecoder().decode(
            JSONValue.self,
            from: JSONEncoder().encode([
                IPCActionEntryOutcome.failed(reason: .executionFailed, detail: "exit 1", paneId: nil)
            ]))
        let entriesNotice = AgentStudioIPCApprovalProjection.notice(
            .receipt(
                .init(
                    requestId: UUIDv7.generate(), correlationId: UUIDv7.generate(), result: entriesPayload,
                    grantExpiresAt: nil, sessionGrantToken: nil)))
        #expect(entriesNotice.outcome == .failed)

        let uncertainPayload = try JSONDecoder().decode(
            JSONValue.self, from: JSONEncoder().encode(IPCPaneStartResult.uncertain(paneId: UUIDv7.generate())))
        let uncertainNotice = AgentStudioIPCApprovalProjection.notice(
            .receipt(
                .init(
                    requestId: UUIDv7.generate(), correlationId: UUIDv7.generate(), result: uncertainPayload,
                    grantExpiresAt: nil, sessionGrantToken: nil)))
        #expect(uncertainNotice.outcome == .other)
        let updates = ApprovalPresentationUpdates()
        updates.settle(uncertainNotice, outcome: .receipt)
        #expect(updates.currentSnapshot.recentNotices.first?.outcome == .other)
    }

    @Test(
        "Timed grant history uses the actual decision despite misleading result prose",
        arguments: IPCActionTimedGrantPolicy.WindowOption.allCases)
    func approvedWindowProjectsTypedDuration(window: IPCActionTimedGrantPolicy.WindowOption) async {
        let updates = ApprovalPresentationUpdates()
        defer { updates.finish() }
        let requestId = UUIDv7.generate()
        let workspaceId = UUIDv7.generate()
        let prompt = SidebarPendingApprovalPresentation(
            requestId: requestId, requesterLabel: "Claimed codex · pid 123",
            defaultScope: .workspace(workspaceId), offersWholeAppScope: false, actions: [])
        updates.replacePending([prompt])
        #expect(
            updates.beginDecision(
                requestId: requestId,
                decision: .allowForWindow(
                    durationSeconds: window.durationSeconds,
                    scope: .workspace(workspaceId))))
        updates.settle(
            .init(
                id: requestId, correlationId: UUIDv7.generate(), title: "Action completed",
                entries: ["Previous operation ran for 1 hour", "Waited 30 min"], outcome: .approved),
            outcome: .receipt)

        let snapshot = updates.currentSnapshot
        #expect(snapshot.recentNotices.first?.grantedWindowDurationSeconds == window.durationSeconds)
        let resolved = await ApprovalsPopoverModel.prepare(snapshot)
        #expect(resolved.resolved.first?.outcomeBadge == "Allowed · \(window.shortLabel)")
    }

    @Test("Once and unreviewed receipts never infer a timed grant from result text")
    func proseCannotInventTimedGrant() async {
        let updates = ApprovalPresentationUpdates()
        defer { updates.finish() }
        let requestId = UUIDv7.generate()
        updates.replacePending([
            .init(
                requestId: requestId, requesterLabel: "Claimed codex · pid 123",
                defaultScope: .app, offersWholeAppScope: false, actions: [])
        ])
        #expect(updates.beginDecision(requestId: requestId, decision: .approveOnce))
        for id in [requestId, UUIDv7.generate()] {
            updates.settle(
                .init(
                    id: id, correlationId: UUIDv7.generate(), title: "Action completed",
                    entries: ["Allowed for 1 hour (workspace)"], outcome: .approved),
                outcome: .receipt)
        }
        let snapshot = updates.currentSnapshot
        #expect(snapshot.recentNotices.allSatisfy { $0.grantedWindowDurationSeconds == nil })
        let resolved = await ApprovalsPopoverModel.prepare(snapshot)
        #expect(resolved.resolved.map(\.outcomeBadge) == ["Allowed", "Allowed"])
    }

    @Test("Pending approval projection preserves caller session ID and origin pane ID")
    func pendingApprovalProjectsCallerIdentity() {
        let originPaneId = UUIDv7.generate()
        let now = Date()
        let prompt = IPCApprovalPromptModel(
            requestId: UUIDv7.generate(), correlationId: UUIDv7.generate(),
            requesterLabel: "Claimed agy · pid 42",
            requesterClaim: .init(provider: "agy", sessionId: "agy-conv-123"),
            originPaneId: originPaneId,
            defaultScope: .workspace(UUIDv7.generate()), offersWholeAppScope: false,
            actions: [
                .init(
                    method: "terminal.send", destination: "Pane /tmp/demo · 1234ABCD",
                    summary: IPCApprovalPreviewText.terminalInput("echo hi\n"), stopsLiveDaemon: false,
                    targetPaneId: UUIDv7.generate(), workspaceName: "Default Workspace")
            ],
            createdAt: now, expiresAt: now.addingTimeInterval(120))
        let projected = AgentStudioIPCApprovalProjection.pendingApproval(prompt)
        #expect(projected.callerSessionId == "agy-conv-123")
        #expect(projected.originPaneId == originPaneId)
        #expect(projected.actions.first?.workspaceName == "Default Workspace")
    }
}
