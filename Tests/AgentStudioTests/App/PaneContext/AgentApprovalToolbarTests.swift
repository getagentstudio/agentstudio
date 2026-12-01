import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import AgentStudioTestSupport
import AppKit
import SwiftUI
import Testing

@testable import AgentStudio

@MainActor
@Suite("Native agent approvals toolbar", .serialized)
struct AgentApprovalToolbarTests {
    private let toolbarId = "agentApprovalsToolbarControl"

    @Test("Spot 1 preserves its width and disables pressing the idle flag")
    func idleFlagCannotOpenAndKeepsItsSlot() async throws {
        let presentation = AgentApprovalPresentationAtom()
        let request = makeRequest()
        let prepared = await model(requests: [request])
        try await withToolbar(presentation) { native in
            let flag = try #require(native.find(toolbarId) as? AccessibilityPressBridgeView)
            let idleWidth = flag.frame.width
            #expect(idleWidth > 0)
            #expect(flag.accessibilityValue() == nil)
            #expect(!flag.isAccessibilityEnabled())
            #expect(!flag.accessibilityPerformPress())
            native.layout()
            #expect(native.find("agent-approvals.popover") == nil)

            presentation.apply(prepared)
            native.layout()
            let activeFlag = try #require(native.find(toolbarId) as? AccessibilityPressBridgeView)
            #expect(activeFlag.frame.width == idleWidth)
            #expect(activeFlag.accessibilityValue() as? String == "1")
            #expect(activeFlag.isAccessibilityEnabled())
            try native.press(toolbarId)
            native.layout()
            #expect(native.find("agent-approvals.popover") != nil)
        }
    }

    @Test("The inline timed approval offers direct approve, deny and workspace grant")
    func inlineDecisionButtonsSubmitReviewedScope() async throws {
        let request = makeRequest()
        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(await model(requests: [request]))
        var submissions: [IPCApprovalDecision] = []
        try await withToolbar(
            presentation, actions: makeActions(submit: { _, decision in submissions.append(decision) })
        ) { native in
            try native.press(toolbarId)
            native.layout()
            try native.press(control(.approveOnce, request))
            try native.press(control(.allowForWindow, request))
            try native.press(control(.deny, request))
            guard case .workspace(let workspaceId) = request.defaultScope else { return }
            #expect(
                submissions == [
                    .approveOnce, .allowForWindow(durationSeconds: 300, scope: .workspace(workspaceId)),
                    .deny(reason: nil),
                ])
        }
    }

    @Test("New resolved rows resize the open panel without erasing its reason, scope or detail state")
    func livePublicationPreservesDraft() async throws {
        let request = makeRequest()
        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(await model(requests: [request]))
        let notice = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Approval denied",
            createdAt: .now)
        let updated = await model(requests: [request], notices: [notice])
        var submissions: [IPCApprovalDecision] = []
        try await withToolbar(
            presentation, actions: makeActions(submit: { _, decision in submissions.append(decision) })
        ) { native in
            try native.press(toolbarId)
            native.layout()
            try native.typeText(placeholder: "", value: "Wait for review")
            try native.press(control(.allWorkspaces, request))
            native.layout()
            let panel = try #require(native.find("agent-approvals.popover") as? NSView)
            let openingHeight = panel.bounds.height

            presentation.apply(updated)
            native.layout()

            #expect(native.find("agent-approvals.detail") != nil)
            #expect(
                panel.bounds.height > openingHeight
                    || panel.bounds.height == AppStyles.Components.PaneContext.popoverMaximumHeight)
            try native.press(control(.deny, request))
            try native.press(control(.allowForWindow, request))
            #expect(
                submissions == [
                    .deny(reason: "Wait for review"), .allowForWindow(durationSeconds: 300, scope: .app),
                ])
        }
    }

    @Test(
        "Opening Approvals shows the reading pane automatically with the full safe shell preview and closes on close button"
    )
    func detailsOpenAutomaticallyWithFullPreview() async throws {
        let input = String(repeating: "printf \"hello\" | cat -n; ", count: 12) + "printf 'the tail'\n"
        let request = makeRequest(input: input)
        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(await model(requests: [request]))
        try await withToolbar(presentation) { native in
            try native.press(toolbarId)
            native.layout()
            native.layout()
            let preview = try #require(native.find("agent-approvals.full-preview.0") as? NSView)
            #expect(preview.accessibilityLabel() == String(input.dropLast()) + "\\n")
            #expect(preview.enclosingScrollView != nil)
            try native.press(AgentApprovalControl.closeDetails.presentation.identifier)
            native.layout()
            #expect(native.find("agent-approvals.full-preview.0") == nil)
        }
    }

    @Test(
        "Prepared resolved notices preserve outcome, structured metadata, and highlighted shell preview off MainActor")
    func resolvedNoticePreparesCodeAndOutcome() async {
        let notice = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Send terminal input",
            entries: ["Allowed for 5 minutes (workspace)", "Action completed"], createdAt: .now,
            outcome: .approved, caller: "Claimed codex · pid 123", target: "Build Logs (1234ABCD)",
            method: "terminal.send", commandSummary: IPCApprovalPreviewText.terminalInput("printf 'ok'\n"))
        let prepared = await model(notices: [notice])
        #expect(prepared.orderedSelections == [.resolved(notice.id)])
        #expect(prepared.resolved.first?.outcome == .approved)
        #expect(prepared.resolved.first?.code != nil)
        #expect(prepared.resolved.first?.fullPreviewLabel == "printf 'ok'\\n")
    }

    @Test("Resolved notices alone keep Spot 1 clickable so users can reopen settlement notices")
    func resolvedOnlyNoticesKeepSpotOneEnabled() async throws {
        let presentation = AgentApprovalPresentationAtom()
        let notice = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Restored Build Logs",
            entries: ["Approved once"], createdAt: .now, outcome: .approved)
        let prepared = await model(notices: [notice])
        #expect(prepared.hasContent)
        #expect(prepared.badge == nil)
        presentation.apply(prepared)
        var cleared = false
        try await withToolbar(presentation, actions: makeActions(clear: { cleared = true })) { native in
            let flag = try #require(native.find(toolbarId) as? AccessibilityPressBridgeView)
            #expect(flag.accessibilityValue() == nil)
            #expect(flag.isAccessibilityEnabled())
            try native.press(toolbarId)
            native.layout()
            #expect(native.find("agent-approvals.popover") != nil)
            try native.press(AgentApprovalControl.dismissAllNotices.presentation.identifier)
            #expect(cleared)
        }
    }

    @Test("A grant alone enables Spot 1 and Revoke reaches the matching grant")
    func activeGrantUsesFlagAndNativeRevoke() async throws {
        let presentation = AgentApprovalPresentationAtom()
        let grant = SidebarActiveGrantPresentation(
            grantId: UUIDv7.generate(), requesterLabel: "Claimed codex · pid 123", scope: .workspace(UUIDv7.generate()),
            grantedAt: .now, expiresAt: Date().addingTimeInterval(300), workspaceName: "Build Logs")
        let notice = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Restored Build Logs",
            entries: ["Approved once"], createdAt: .now)
        let prepared = await model(grants: [grant], notices: [notice])
        #expect(prepared.grants.first?.title == "5-min grant · Workspace: Build Logs")
        presentation.apply(prepared)
        var revoked: UUID?
        var cleared = false
        try await withToolbar(
            presentation, actions: makeActions(revoke: { revoked = $0 }, clear: { cleared = true })
        ) { native in
            let flag = try #require(native.find(toolbarId) as? AccessibilityPressBridgeView)
            #expect(flag.accessibilityValue() as? String == "5m")
            try native.press(toolbarId)
            native.layout()
            try native.press(AgentApprovalControl.revoke.presentation.identifier(in: grant.grantId.uuidString))
            try native.press(AgentApprovalControl.dismissAllNotices.presentation.identifier)
            #expect(revoked == grant.grantId)
            #expect(cleared)
        }
    }

    @Test("The shell display recognizes tokens without dropping their original characters")
    func highlightsShellWithoutRewritingIt() {
        let shell = #"printf -v "x | y" | cat -n >> 'out file'"#
        let tokens = ApprovalShellHighlight.tokens(shell)
        #expect(tokens.map(\.text).joined() == shell)
        #expect(tokens.filter { $0.kind == .command }.map(\.text) == ["printf", "cat"])
        #expect(tokens.filter { $0.kind == .quoted }.map(\.text) == [#""x | y""#, "'out file'"])
        #expect(tokens.filter { $0.kind == .flag }.map(\.text) == ["-v", "-n"])
        #expect(tokens.filter { $0.kind == .shellOperator }.map(\.text) == ["|", ">>"])
    }

    @Test("A finished or idle presentation does not schedule countdown wakes")
    func deadlineClockStopsWhenNoTimeoutRemains() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let grant = SidebarActiveGrantPresentation(
            grantId: UUIDv7.generate(), requesterLabel: "Claimed codex · pid 123", scope: .app,
            grantedAt: now, expiresAt: now.addingTimeInterval(2))
        let prepared = await model(grants: [grant])
        let clock = TestPushClock()
        var labels: [String] = []
        await prepared.timing.publish(
            clock: clock, wallNow: { now },
            apply: { update in
                if let remaining = update.remaining[grant.grantId] {
                    labels.append(remaining)
                    clock.advance(by: .seconds(1))
                }
            })
        #expect(labels == ["2s", "1s", "0s"])

        var idleUpdates: [ApprovalsTimeLabels] = []
        await ApprovalsPopoverModel.empty.timing.publish(
            clock: clock, wallNow: { now }, apply: { idleUpdates.append($0) })
        #expect(idleUpdates == [.empty])
    }

    private func makeRequest(input: String = "printf 'ok'\n") -> SidebarPendingApprovalPresentation {
        let now = Date()
        return .init(
            requestId: UUIDv7.generate(), requesterLabel: "Claimed codex · pid 123",
            defaultScope: .workspace(UUIDv7.generate()), offersWholeAppScope: true,
            actions: [
                .init(
                    method: "terminal.send", destination: "Build Logs (1234ABCD)",
                    summary: IPCApprovalPreviewText.terminalInput(input), targetPaneId: UUIDv7.generate())
            ], createdAt: now, expiresAt: now.addingTimeInterval(120))
    }

    private func model(
        requests: [SidebarPendingApprovalPresentation] = [],
        grants: [SidebarActiveGrantPresentation] = [],
        notices: [SidebarActionNotice] = []
    ) async -> ApprovalsPopoverModel {
        await ApprovalsPopoverModel.prepare(
            .init(pendingApprovals: requests, activeGrants: grants, recentNotices: notices))
    }

    private func control(_ action: AgentApprovalControl, _ request: SidebarPendingApprovalPresentation) -> String {
        action.presentation.identifier(in: request.requestId.uuidString)
    }

    private func makeActions(
        submit: @escaping @MainActor (UUID, IPCApprovalDecision) -> Void = { _, _ in },
        revoke: @escaping @MainActor (UUID) -> Void = { _ in },
        clear: @escaping @MainActor () -> Void = {}
    ) -> AgentApprovalToolbarActions {
        .init(submitDecision: submit, revokeGrant: revoke, dismissAllNotices: clear)
    }

    private func withToolbar(
        _ presentation: AgentApprovalPresentationAtom, actions: AgentApprovalToolbarActions? = nil,
        _ check: (PaneContextNativePopoverWindow) throws -> Void
    ) async throws {
        let root = AgentApprovalToolbarControl(
            presentation: presentation, actions: actions ?? makeActions(), octiconLoader: makeTestOcticonLoader())
        let native = PaneContextNativePopoverWindow(preparedRoot: AnyView(root), viewportWidth: 840)
        do {
            try check(native)
        } catch {
            try? await native.close()
            throw error
        }
        try await native.close()
    }
}
