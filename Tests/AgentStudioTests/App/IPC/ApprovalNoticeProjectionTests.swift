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
