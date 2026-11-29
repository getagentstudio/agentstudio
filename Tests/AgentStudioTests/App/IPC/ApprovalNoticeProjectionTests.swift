import AgentStudioAppIPC
import AgentStudioInfrastructure
import Testing

@testable import AgentStudio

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
}
