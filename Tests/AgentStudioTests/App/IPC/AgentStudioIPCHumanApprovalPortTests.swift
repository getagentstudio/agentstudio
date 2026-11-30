import AgentStudioCore
import AgentStudioInfrastructure
import Foundation
import Testing

@testable import AgentStudio

@MainActor
@Suite("Human approval presentation publication", .serialized)
struct AgentStudioIPCHumanApprovalPortTests {
    @Test("Dismissing notices preserves pending approvals and active grants and publishes the next notice")
    func noticeDismissalPreservesLiveAccess() async {
        let updates = ApprovalPresentationUpdates()
        let prompt = SidebarPendingApprovalPresentation(
            requestId: UUIDv7.generate(), requesterLabel: "Claimed codex · pid 123", defaultScope: .app,
            offersWholeAppScope: false, actions: [])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let grant = SidebarActiveGrantPresentation(
            grantId: UUIDv7.generate(), requesterLabel: prompt.requesterLabel, scope: .app,
            grantedAt: now, expiresAt: now.addingTimeInterval(300))
        let dismissed = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Approval cancelled")
        let subsequent = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Started Build Logs")

        updates.replacePending([prompt])
        updates.replaceGrants([grant])
        updates.settle(dismissed)
        updates.clearNotices()
        updates.settle(subsequent)
        updates.finish()

        let presentation = AgentApprovalPresentationAtom()
        await updates.publishSnapshots { presentation.apply($0) }

        #expect(presentation.snapshot.requests.map(\.id) == [prompt.requestId])
        #expect(presentation.snapshot.grants.map(\.id) == [grant.grantId])
        #expect(presentation.snapshot.resolved.map(\.id) == [subsequent.id])
    }
}
