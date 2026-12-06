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
        case activeGrantNoTiming = "active-grant-no-timing"
        case resolvedDuration = "resolved-30m"

        var preferredWindow: IPCActionTimedGrantPolicy.WindowOption {
            self == .pendingThirtyMinutes ? .thirtyMinutes : .fiveMinutes
        }

        // The direct 440 pt panel bypasses the popover's on-open preference loader.
        static var directPanelCases: [Self] { allCases.filter { $0 != .pendingThirtyMinutes } }
    }

    @Test(
        "Capture original mounted native Approvals frames for visual review",
        .enabled(if: ProcessInfo.processInfo.environment["AGENTSTUDIO_UI_ROUND_OUTPUT_DIR"] != nil),
        arguments: ApprovalFrame.allCases, [false, true])
    func renderApprovalFrames(scene: ApprovalFrame, roomy: Bool) async throws {
        try await captureApprovalFrame(
            scene: scene, width: roomy ? 560 : 480,
            name: "approval-\(scene.rawValue)-\(roomy ? "roomy" : "narrow")", usesTrigger: true)
    }

    @Test(
        "Capture 440 pt mounted native Approvals frames for card geometry review",
        .enabled(if: ProcessInfo.processInfo.environment["AGENTSTUDIO_UI_ROUND_OUTPUT_DIR"] != nil),
        arguments: ApprovalFrame.directPanelCases)
    func renderApproval440Frames(scene: ApprovalFrame) async throws {
        try await captureApprovalFrame(
            scene: scene, width: 440, name: "approval-\(scene.rawValue)-440", usesTrigger: false)
    }

    private func captureApprovalFrame(scene: ApprovalFrame, width: CGFloat, name: String, usesTrigger: Bool)
        async throws
    {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let fixture = approvalFrameSnapshot(scene: scene)
        let model = await ApprovalsPopoverModel.prepare(fixture)
        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(model)
        var actions = AgentApprovalToolbarActions(
            submitDecision: { _, _ in }, revokeGrant: { _ in }, dismissAllNotices: {})
        actions.paneExists = { _ in true }
        actions.loadPreferredGrantWindow = { scene.preferredWindow }
        let initialLabels: ApprovalsTimeLabels
        if scene == .activeGrantNoTiming {
            initialLabels = .empty
        } else {
            initialLabels = try await firstPublishedLabels(for: model)
        }
        let toolbar = AgentApprovalToolbarControl(
            presentation: presentation, actions: actions, octiconLoader: makeTestOcticonLoader(),
            initialLabels: initialLabels)
        let directPanel = !usesTrigger || scene == .activeGrantNoTiming
        let root =
            directPanel
            ? AnyView(toolbar.approvalPanel(primaryWidth: width, height: .fixed(576))) : AnyView(toolbar)
        let native = PaneContextNativePopoverWindow(preparedRoot: root, viewportWidth: width == 560 ? 2200 : 840)
        native.window.appearance = NSAppearance(named: .darkAqua)
        do {
            if !directPanel { try native.press("agentApprovalsToolbarControl") }
            native.layout()
            let panel = try #require(native.find("agent-approvals.popover") as? NSView)
            let split = try #require(native.find("agent-approvals.detail.split") as? NSView)
            split.window?.appearance = NSAppearance(named: .darkAqua)
            try applyLocalView(split)
            #expect(
                abs(panel.bounds.width - width) <= 1,
                "Actual primary width: \(panel.bounds.width) pt")
            try verifyApprovalFrame(scene, fixture: fixture, native: native)

            try save(split, name: name, opaqueBackground: .windowBackgroundColor)
            let metadata: [String: Any] = [
                "captureMethod": "mounted native AppKit test-helper cacheDisplay (not compositor capture)",
                "timingCoverage": scene == .activeGrantNoTiming
                    ? "unpublished value rendered directly without the popover timing task"
                    : "actual ApprovalsPopoverModel.Timing.publish first value injected before mounting",
                "primaryWidth": panel.bounds.width,
                "requestedWidth": width,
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
        case .activeGrant, .activeGrantNoTiming:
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
        let panel = try #require(native.find("agent-approvals.popover") as? NSView)
        let panelFrame = try #require(panel.window).convertToScreen(panel.convert(panel.bounds, to: nil))
        let rightInset = AppStyles.Components.PopoverPanel.contentPadding + AppStyles.General.Spacing.loose
        switch scene {
        case .pendingFiveMinutes, .pendingThirtyMinutes:
            let request = try #require(fixture.pendingApprovals.first)
            let title = try #require(
                native.find("agent-approvals.row-title." + request.requestId.uuidString)
                    as? any NSAccessibilityProtocol)
            let dismiss = try #require(
                native.find(
                    AgentApprovalControl.dismissRequest.presentation.identifier(in: request.requestId.uuidString))
                    as? any NSAccessibilityProtocol)
            #expect(abs(title.accessibilityFrame().midY - dismiss.accessibilityFrame().midY) <= 3)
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
            let menu = try #require(
                native.find(review.allowForWindow.identifier(in: request.requestId.uuidString) + ".menu")
                    as? any NSAccessibilityProtocol)
            #expect(abs(panelFrame.maxX - menu.accessibilityFrame().maxX - rightInset) <= 2)
        case .activeGrant, .activeGrantNoTiming:
            let grant = try #require(fixture.activeGrants.first)
            let title = try #require(
                native.find("agent-approvals.row-title." + grant.grantId.uuidString)
                    as? any NSAccessibilityProtocol)
            let revoke = try #require(
                native.find(AgentApprovalControl.revoke.presentation.identifier(in: grant.grantId.uuidString))
                    as? any NSAccessibilityProtocol)
            #expect(abs(title.accessibilityFrame().midY - revoke.accessibilityFrame().midY) <= 3)
            if scene == .activeGrantNoTiming {
                #expect(!native.labels().contains { $0.contains("—") || $0.hasSuffix(" left") })
            } else {
                #expect(native.labels().contains { $0.hasSuffix(" left") })
            }
        case .resolvedDuration:
            for (notice, expectedLabel) in zip(fixture.recentNotices, ["Allowed · 30m", "Allowed"]) {
                let badge = try #require(
                    native.find("agent-approvals.outcome-badge." + notice.id.uuidString) as? any NSAccessibilityProtocol
                )
                let title = try #require(
                    native.find("agent-approvals.row-title." + notice.id.uuidString)
                        as? any NSAccessibilityProtocol)
                #expect(badge.accessibilityLabel() == expectedLabel)
                #expect(abs(title.accessibilityFrame().midY - badge.accessibilityFrame().midY) <= 3)
                #expect(native.labels().contains(expectedLabel))
            }
        }
    }

    private func firstPublishedLabels(for model: ApprovalsPopoverModel) async throws -> ApprovalsTimeLabels {
        let now = Date()
        let clock = TestPushClock()
        let remaining = model.timing.deadlines.values.map { $0.timeIntervalSince(now) }.max() ?? 0
        let finishAfter = Int64(max(1, ceil(remaining) + 1))
        var first: ApprovalsTimeLabels?
        await model.timing.publish(
            clock: clock, wallNow: { now },
            apply: { labels in
                if first == nil {
                    first = labels
                    clock.advance(by: .seconds(finishAfter))
                }
            })
        return try #require(first, "Timing owner ended before its first publication")
    }
}
