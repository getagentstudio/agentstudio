import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import AppKit
import SwiftUI
import Testing

@testable import AgentStudio
@testable import AgentStudioAppIPC

@MainActor
@Suite("Native agent approvals toolbar", .serialized)
struct AgentApprovalToolbarTests {
    enum Review: CaseIterable, Sendable {
        case approveOnce
        case deny
        case workspaceGrant
        case appGrant
    }

    @Test("The toolbar popover sends the clicked decision for a pane-less request", arguments: Review.allCases)
    func popoverSubmitsScopedDecision(review: Review) throws {
        let workspaceId = UUIDv7.generate()
        let prompt = makePrompt(scope: .workspace(workspaceId), offersWholeAppScope: true)
        var submitted: (UUID, IPCApprovalDecision)?
        let card = popover(prompt) { requestId, decision in submitted = (requestId, decision) }

        try withMounted(card) { host in
            let control: AgentApprovalControl
            let expected: IPCApprovalDecision
            switch review {
            case .approveOnce:
                control = .approveOnce
                expected = .approveOnce
            case .deny:
                control = .deny
                expected = .deny(reason: nil)
            case .workspaceGrant:
                control = .allowForWindow
                expected = .allowForWindow(durationSeconds: 300, scope: .workspace(workspaceId))
            case .appGrant:
                try press(.allWorkspaces, in: host)
                control = .allowForWindow
                expected = .allowForWindow(durationSeconds: 300, scope: .app)
            }

            try press(control, in: host)

            let (requestId, decision) = try #require(submitted)
            #expect(requestId == prompt.requestId)
            #expect(decision == expected)
        }
    }

    @Test("A single-workspace request keeps the timed grant in that workspace")
    func singleWorkspaceDoesNotOfferAppScope() throws {
        let workspaceId = UUIDv7.generate()
        let prompt = makePrompt(scope: .workspace(workspaceId), offersWholeAppScope: false)
        var decision: IPCApprovalDecision?

        try withMounted(popover(prompt) { _, submitted in decision = submitted }) { host in
            #expect(button(.allWorkspaces, in: host) == nil)
            try press(.allowForWindow, in: host)
            #expect(decision == .allowForWindow(durationSeconds: 300, scope: .workspace(workspaceId)))
        }
    }

    @Test("The toolbar popover keeps the typed input and full launch visible in its scrollable layout")
    func popoverWrapsActionDetails() async throws {
        let paneId = UUIDv7.generate()
        let workspaceId = UUIDv7.generate()
        let terminalTail = "; printf 'approval-tail'"
        let terminal = IPCApprovalPreviewText.terminalInput(
            String(repeating: "long terminal input ", count: 160) + terminalTail + "\n")
        let argument = String(repeating: "long launch argument ", count: 8) + "last"
        let launch = await IPCApprovalPreviewText.paneLaunch(
            .command(executable: "/bin/sh", args: ["-c", argument]),
            argv: ["/bin/sh", "-c", argument], workingDirectory: "/tmp/Reviewed Project")
        let paneLabel = "Pane Build Logs · \(paneId.uuidString.suffix(8))"
        let workspaceLabel = "New tab in Workspace Reviewed Project · \(workspaceId.uuidString.suffix(8))"
        let prompt = SidebarPendingApprovalPresentation(
            requestId: UUIDv7.generate(), requesterLabel: "Claimed codex · pid 123",
            defaultScope: .workspace(workspaceId),
            offersWholeAppScope: false,
            actions: [
                .init(method: "terminal.send", destination: paneLabel, summary: terminal, stopsLiveDaemon: false),
                .init(method: "pane.start", destination: workspaceLabel, summary: launch, stopsLiveDaemon: false),
            ])

        var decision: IPCApprovalDecision?
        let card = popover(prompt) { _, submitted in decision = submitted }
        try withMounted(card) { host in

            let needsYou = try #require(label("agent-approvals.needs-you", in: host))
            #expect(needsYou.accessibilityLabel() == "Needs you, 1")
            let requester = try #require(label("agent-approvals.requester", in: host))
            #expect(requester.accessibilityLabel() == "Claimed codex · pid 123")
            let input = try #require(label("agent-approvals.action-summary.0", in: host))
            let pane = try #require(label("agent-approvals.action-destination.0", in: host))
            let command = try #require(label("agent-approvals.action-summary.1", in: host))
            let workspace = try #require(label("agent-approvals.action-destination.1", in: host))
            let scrollView = try #require(input.enclosingScrollView)
            let document = try #require(scrollView.documentView)
            #expect(input.accessibilityLabel() == "1. \(terminal)")
            #expect(input.accessibilityLabel()?.contains(terminalTail) == true)
            #expect(pane.accessibilityLabel() == paneLabel)
            #expect(command.accessibilityLabel() == "2. \(launch)")
            #expect(workspace.accessibilityLabel() == workspaceLabel)
            #expect(document.bounds.height > scrollView.contentView.bounds.height)
            #expect(scrollView.contentView.bounds.height <= AppStyles.Components.PaneContext.popoverMaximumHeight)
            #expect(input.bounds.width > 0)
            #expect(input.bounds.width <= AppStyles.Components.PaneContext.messagesPopoverIdealWidth)
            #expect(command.bounds.width > 0)
            #expect(command.bounds.width <= AppStyles.Components.PaneContext.messagesPopoverIdealWidth)
            let deny = try #require(button(.deny, in: host))
            #expect(deny.enclosingScrollView == nil)
            try press(.deny, in: host)
            #expect(decision == .deny(reason: nil))
        }
    }

    @Test("The toolbar bell reports its pending badge and highlights for active access")
    func toolbarShowsPendingCountAndActiveAccess() throws {
        let presentation = AgentApprovalPresentationAtom()
        let toolbar = AgentApprovalToolbarControl(presentation: presentation, actions: actions())
        let approval = makePrompt(scope: .app, offersWholeAppScope: true)

        try withMounted(toolbar) { host in
            let bell = try #require(find(identifier: "agentApprovalsToolbarControl", in: host))
            #expect(bell.accessibilityLabel() == "Agent approvals")
            #expect(bell.accessibilityValue() == nil)
            #expect(!bell.isAccessibilitySelected())
        }
        presentation.apply(
            .init(
                pendingApprovals: [approval, makePrompt(scope: .app, offersWholeAppScope: true)],
                activeGrants: [], recentNotices: []))
        try withMounted(toolbar) { host in
            let bell = try #require(find(identifier: "agentApprovalsToolbarControl", in: host))
            #expect(bell.accessibilityValue() as? String == "2 pending")
            #expect(!bell.isAccessibilitySelected())
        }
        presentation.apply(.init(pendingApprovals: [], activeGrants: [makeGrant()], recentNotices: []))
        try withMounted(toolbar) { host in
            let bell = try #require(find(identifier: "agentApprovalsToolbarControl", in: host))
            #expect(bell.accessibilityValue() == nil)
            #expect(bell.isAccessibilitySelected())
        }
    }

    @Test("The toolbar bell opens the native empty popover")
    func bellOpensPopover() async throws {
        let surface = PaneContextNativePopoverWindow(
            preparedRoot: AnyView(
                AgentApprovalToolbarControl(presentation: AgentApprovalPresentationAtom(), actions: actions())))
        do {
            try surface.press("agentApprovalsToolbarControl")
            surface.layout()
            let empty = try #require(surface.find("agent-approvals.empty") as? any NSAccessibilityProtocol)
            #expect(empty.accessibilityLabel() == "No notifications yet")
            #expect(surface.popoverWindow != nil)
            try await surface.close()
        } catch {
            try? await surface.close()
            throw error
        }
    }

    @Test("The same popover switches pending requests and keeps Revoke available")
    func requestSwitchAndRevoke() async throws {
        let first = makePrompt(scope: .app, offersWholeAppScope: true)
        let second = makePrompt(scope: .app, offersWholeAppScope: true)
        let grant = makeGrant()
        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(.init(pendingApprovals: [first, second], activeGrants: [grant], recentNotices: []))
        var approved: UUID?
        var revoked: UUID?
        let popup = AgentApprovalsPopover(
            presentation: presentation,
            actions: actions(submitDecision: { id, _ in approved = id }, revokeGrant: { id in revoked = id }))
        let surface = PaneContextNativePopoverWindow(preparedRoot: AnyView(popup), viewportWidth: 480, isCard: true)
        do {
            try surface.press("agent-approvals.request.2")
            surface.layout()
            try surface.press("agent-approvals.approve-once")
            #expect(approved == second.requestId)

            let grantId = grant.grantId.uuidString
            let active = try #require(surface.find("agent-approvals.active-access") as? NSView)
            #expect(active.accessibilityLabel() == "Active access, 1")
            let countdown = try #require(surface.find("agent-approvals.countdown.\(grantId)") as? NSView)
            #expect(countdown.accessibilityLabel()?.hasPrefix("Expires at ") == true)
            #expect(countdown.bounds.width > 0)
            let scope = surface.find("agent-approvals.grant-scope.\(grantId)") as? any NSAccessibilityProtocol
            #expect(scope?.accessibilityLabel() == "All workspaces")
            try surface.press("agent-approvals.revoke.\(grantId)")
            #expect(revoked == grant.grantId)
            try await surface.close()
        } catch {
            try? await surface.close()
            throw error
        }
    }

    @Test("Recent notices show readable batch outcomes and clear to the popover empty state")
    func noticesAreReadableAndDismissToEmpty() async throws {
        let requestId = UUIDv7.generate()
        let correlationId = UUIDv7.generate()
        let paneId = UUIDv7.generate()
        let entries: [IPCActionEntryOutcome] = [
            .applied(summary: "Sent input to Build Logs", createdPaneId: nil),
            .restored(paneId: paneId, scrollbackReplayed: true, resumedTool: "codex"),
            .skippedStale(targetId: paneId.uuidString, reason: .targetStale),
            .dependencySkipped(dependsOnStep: 3),
        ]
        let payload = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(entries))
        let notice = AgentStudioIPCApprovalProjection.notice(
            .receipt(
                .init(
                    requestId: requestId, correlationId: correlationId, result: payload,
                    grantExpiresAt: nil, sessionGrantToken: nil)))
        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(.init(pendingApprovals: [], activeGrants: [], recentNotices: [notice]))
        let surface = PaneContextNativePopoverWindow(
            preparedRoot: AnyView(
                AgentApprovalsPopover(
                    presentation: presentation, actions: actions(dismissAllNotices: { presentation.apply(.empty) }))),
            viewportWidth: 480, isCard: true)
        do {
            let noticeLabels = surface.labels()
            #expect(noticeLabels.contains("Recent, 1"))
            #expect(noticeLabels.contains("4 action results"))
            #expect(noticeLabels.contains("Step 1 · Applied · Sent input to Build Logs"))
            #expect(
                noticeLabels.contains(
                    "Step 2 · Restored · …\(paneId.uuidString.suffix(8)) · Scrollback replayed · Resumed codex"))
            #expect(noticeLabels.contains("Step 3 · Skipped stale · Target changed · …\(paneId.uuidString.suffix(8))"))
            #expect(noticeLabels.contains("Step 4 · Dependency skipped · Depends on step 3"))
            for identifier in [requestId, correlationId, paneId] {
                #expect(!noticeLabels.contains { $0.contains(identifier.uuidString) })
            }
            try surface.press("agent-approvals.dismiss-all-notices")
            surface.layout()
            let empty = try #require(surface.find("agent-approvals.empty") as? any NSAccessibilityProtocol)
            #expect(empty.accessibilityLabel() == "No notifications yet")
            #expect(surface.find("agent-approvals.dismiss-all-notices") == nil)
            try await surface.close()
        } catch {
            try? await surface.close()
            throw error
        }
    }

    @Test("The mounted approvals popover grows when Recent increases from one to three notices")
    func mountedPopoverGrowsWithRecentNotices() throws {
        let notices = ["Started Build Logs", "Started Spot 1 Node fixture", "Approval cancelled"].map { title in
            SidebarActionNotice(id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: title)
        }
        let presentation = AgentApprovalPresentationAtom()
        let grant = makeGrant()
        presentation.apply(.init(pendingApprovals: [], activeGrants: [grant], recentNotices: [notices[0]]))

        try withMounted(AgentApprovalsPopover(presentation: presentation, actions: actions())) { host in
            let panel = try #require(label("agent-approvals.popover", in: host))
            let initialHeight = panel.bounds.height
            try #require(initialHeight > 0)
            try #require(initialHeight < AppStyles.Components.PaneContext.popoverMaximumHeight)

            presentation.apply(.init(pendingApprovals: [], activeGrants: [grant], recentNotices: notices))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()

            let recent = try #require(label("agent-approvals.recent", in: host))
            try #require(recent.accessibilityLabel() == "Recent, 3")
            let updatedPanel = try #require(label("agent-approvals.popover", in: host))
            #expect(updatedPanel.bounds.height > initialHeight)
            #expect(updatedPanel.bounds.height <= AppStyles.Components.PaneContext.popoverMaximumHeight)
        }
    }

    private func popover(
        _ prompt: SidebarPendingApprovalPresentation,
        onDecision: @escaping @MainActor (UUID, IPCApprovalDecision) -> Void
    ) -> AgentApprovalsPopover {
        let atom = AgentApprovalPresentationAtom()
        atom.apply(.init(pendingApprovals: [prompt], activeGrants: [], recentNotices: []))
        return AgentApprovalsPopover(presentation: atom, actions: actions(submitDecision: onDecision))
    }

    private func actions(
        submitDecision: @escaping @MainActor (UUID, IPCApprovalDecision) -> Void = { _, _ in },
        revokeGrant: @escaping @MainActor (UUID) -> Void = { _ in },
        dismissAllNotices: @escaping @MainActor () -> Void = {}
    ) -> AgentApprovalToolbarActions {
        .init(submitDecision: submitDecision, revokeGrant: revokeGrant, dismissAllNotices: dismissAllNotices)
    }

    private func makeGrant() -> SidebarActiveGrantPresentation {
        let now = Date()
        return .init(
            grantId: UUIDv7.generate(), requesterLabel: "Claimed codex · pid 123", scope: .app,
            grantedAt: now, expiresAt: now.addingTimeInterval(300))
    }

    private func makePrompt(
        scope: SidebarApprovalScope, offersWholeAppScope: Bool
    ) -> SidebarPendingApprovalPresentation {
        SidebarPendingApprovalPresentation(
            requestId: UUIDv7.generate(), requesterLabel: "Claimed codex · pid 123", defaultScope: scope,
            offersWholeAppScope: offersWholeAppScope,
            actions: [
                .init(method: "pane.restore", destination: "Pane A", summary: "Restore pane", stopsLiveDaemon: true)
            ])
    }

    private func withMounted<Content: View>(_ content: Content, assertions: (NSView) throws -> Void) throws {
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(x: 0, y: 0, width: 480, height: 500)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer {
            window.contentView = nil
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        try assertions(host)
    }

    private func press(_ control: AgentApprovalControl, in root: NSView, scope: String? = nil) throws {
        let button = try #require(button(control, in: root, scope: scope), "Missing control: \(control.rawValue)")
        #expect(button.accessibilityLabel() == control.presentation.label)
        try #require(button.accessibilityPerformPress())
    }

    private func button(
        _ control: AgentApprovalControl, in root: NSView, scope: String? = nil
    ) -> AccessibilityPressBridgeView? {
        let identifier = control.presentation.identifier(in: scope)
        return find(identifier: identifier, in: root)
    }

    private func find(identifier: String, in view: NSView) -> AccessibilityPressBridgeView? {
        if let button = view as? AccessibilityPressBridgeView, button.accessibilityIdentifier() == identifier {
            return button
        }
        for child in view.subviews {
            if let button = find(identifier: identifier, in: child) { return button }
        }
        return nil
    }

    private func label(_ identifier: String, in view: NSView) -> AccessibilityLabelBridgeView? {
        if let label = view as? AccessibilityLabelBridgeView, label.accessibilityIdentifier() == identifier {
            return label
        }
        for child in view.subviews {
            if let label = label(identifier, in: child) { return label }
        }
        return nil
    }
}
