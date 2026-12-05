import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestSupport
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AgentStudio

extension PaneContextUIRoundFramesTests {
    enum ApprovalFrame: String, CaseIterable {
        case pendingFiveMinutes = "pending-5m"
        case pendingThirtyMinutes = "pending-30m"
        case activeGrant = "active-grant"
        case resolvedDuration = "resolved-30m"

        var preferredWindow: IPCActionTimedGrantPolicy.WindowOption {
            self == .pendingThirtyMinutes ? .thirtyMinutes : .fiveMinutes
        }
    }

    @Test(
        "Capture original mounted native Approvals frames for visual review",
        .enabled(if: ProcessInfo.processInfo.environment["AGENTSTUDIO_UI_ROUND_OUTPUT_DIR"] != nil),
        arguments: ApprovalFrame.allCases, [false, true])
    func renderApprovalFrames(scene: ApprovalFrame, roomy: Bool) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let fixture = approvalFrameSnapshot(scene: scene)
        let model = await ApprovalsPopoverModel.prepare(fixture)
        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(model)
        var actions = AgentApprovalToolbarActions(
            submitDecision: { _, _ in }, revokeGrant: { _ in }, dismissAllNotices: {})
        actions.paneExists = { _ in true }
        actions.loadPreferredGrantWindow = { scene.preferredWindow }
        let toolbar = AgentApprovalToolbarControl(
            presentation: presentation, actions: actions, octiconLoader: makeTestOcticonLoader())
        let native = PaneContextNativePopoverWindow(preparedRoot: AnyView(toolbar), viewportWidth: roomy ? 2200 : 840)
        native.window.appearance = NSAppearance(named: .darkAqua)
        do {
            try native.press("agentApprovalsToolbarControl")
            native.layout()
            let panel = try #require(native.find("agent-approvals.popover") as? NSView)
            let split = try #require(native.find("agent-approvals.detail.split") as? NSView)
            split.window?.appearance = NSAppearance(named: .darkAqua)
            try applyLocalView(split)
            let expectedWidth =
                roomy
                ? AppStyles.Components.PaneContext.messagesPopoverMaximumWidth
                : AppStyles.Components.PaneContext.messagesPopoverIdealWidth
            #expect(
                abs(panel.bounds.width - expectedWidth) <= 1,
                "Actual primary width: \(panel.bounds.width) pt")
            try verifyApprovalFrame(scene, fixture: fixture, native: native)

            let name = "approval-\(scene.rawValue)-\(roomy ? "roomy" : "narrow")"
            try save(split, name: name, opaqueBackground: .windowBackgroundColor)
            let metadata: [String: Any] = [
                "captureMethod": "mounted native AppKit test-helper cacheDisplay (not compositor capture)",
                "timingCoverage": "instant capture; first asynchronous time-label publication not awaited",
                "primaryWidth": panel.bounds.width,
                "splitWidth": split.bounds.width,
                "splitHeight": split.bounds.height,
                "backingScale": split.window?.backingScaleFactor ?? 0,
                "presentingWidth": native.window.frame.width,
                "scene": scene.rawValue,
            ]
            try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appending(path: name + "-measurement.json"))
        } catch {
            try? await native.close()
            throw error
        }
        try await native.close()
    }

    private func approvalFrameSnapshot(scene: ApprovalFrame) -> SidebarApprovalAttentionSnapshot {
        let now = Date()
        let workspace = UUIDv7.generate()
        let caller = "Claimed codex · pid 123"
        let paneId = UUIDv7.generate()
        let origin = UUIDv7.generate()
        switch scene {
        case .pendingFiveMinutes, .pendingThirtyMinutes:
            let preview = SidebarApprovalActionPreview(
                method: "terminal.send", destination: "Pane /tmp/demo/build-logs · 1234ABCD",
                summary: IPCApprovalPreviewText.terminalInput("printf 'review fixture\\n'\n"),
                targetPaneId: paneId, workspaceName: "Default Workspace")
            let request = SidebarPendingApprovalPresentation(
                requestId: UUIDv7.generate(), requesterLabel: caller, defaultScope: .workspace(workspace),
                offersWholeAppScope: true, actions: [preview], createdAt: now.addingTimeInterval(-10),
                expiresAt: now.addingTimeInterval(120), callerSessionId: "review-fixture", originPaneId: origin)
            return .init(pendingApprovals: [request], activeGrants: [], recentNotices: [])
        case .activeGrant:
            let grant = SidebarActiveGrantPresentation(
                grantId: UUIDv7.generate(), requesterLabel: caller, scope: .workspace(workspace),
                grantedAt: now.addingTimeInterval(-30), expiresAt: now.addingTimeInterval(1770),
                workspaceName: "Default Workspace")
            return .init(pendingApprovals: [], activeGrants: [grant], recentNotices: [])
        case .resolvedDuration:
            let approved = SidebarActionNotice(
                id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Send terminal input",
                entries: ["Allowed for 30 minutes (workspace)", "Action completed"], createdAt: now,
                outcome: .approved, caller: caller, target: "Pane /tmp/demo/build-logs · 1234ABCD",
                targetPaneId: paneId, grantedWindowDurationSeconds: 1800)
            let once = SidebarActionNotice(
                id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Send terminal input",
                entries: ["Approved once", "Previous operation ran for 1 hour"], createdAt: now.addingTimeInterval(-25),
                outcome: .approved, caller: caller)
            return .init(pendingApprovals: [], activeGrants: [], recentNotices: [approved, once])
        }
    }

    private func verifyApprovalFrame(
        _ scene: ApprovalFrame, fixture: SidebarApprovalAttentionSnapshot, native: PaneContextNativePopoverWindow
    ) throws {
        switch scene {
        case .pendingFiveMinutes, .pendingThirtyMinutes:
            let request = try #require(fixture.pendingApprovals.first)
            let review = AgentApprovalControl.review(
                scope: request.requestId.uuidString,
                selectedWindow: scene.preferredWindow)
            let primary = try #require(
                native.find(review.allowForWindow.identifier(in: request.requestId.uuidString))
                    as? any NSAccessibilityProtocol)
            #expect(primary.accessibilityLabel() == review.allowForWindow.label)
            #expect(
                native.find(AgentApprovalControl.toCallerPane.presentation.identifier(in: request.requestId.uuidString))
                    != nil)
        case .activeGrant:
            let grant = try #require(fixture.activeGrants.first)
            #expect(
                native.find(AgentApprovalControl.revoke.presentation.identifier(in: grant.grantId.uuidString)) != nil)
        case .resolvedDuration:
            for (notice, expectedLabel) in zip(fixture.recentNotices, ["Allowed · 30m", "Allowed"]) {
                let badge = try #require(
                    native.find("agent-approvals.outcome-badge." + notice.id.uuidString) as? any NSAccessibilityProtocol
                )
                #expect(badge.accessibilityLabel() == expectedLabel)
                #expect(native.labels().contains(expectedLabel))
            }
        }
    }
}
