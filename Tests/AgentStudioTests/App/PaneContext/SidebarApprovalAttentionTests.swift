import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import AppKit
import SwiftUI
import Testing

@testable import AgentStudio

@MainActor
@Suite("Sidebar approvals and grants", .serialized)
struct SidebarApprovalAttentionTests {
    enum Review: CaseIterable, Sendable {
        case approveOnce
        case deny
        case workspaceGrant
        case appGrant
    }

    @Test("The native Approval card sends the clicked decision for a pane-less request", arguments: Review.allCases)
    func approvalCardSubmitsScopedDecision(review: Review) throws {
        let workspaceId = UUIDv7.generate()
        let prompt = makePrompt(scope: .workspace(workspaceId), offersWholeAppScope: true)
        var submitted: (UUID, IPCApprovalDecision)?
        let card = SidebarApprovalCard(prompt: prompt) { requestId, decision in submitted = (requestId, decision) }

        try withMounted(card) { host in
            let control: SidebarApprovalControl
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

        try withMounted(SidebarApprovalCard(prompt: prompt) { _, submitted in decision = submitted }) { host in
            #expect(button(.allWorkspaces, in: host) == nil)
            try press(.allowForWindow, in: host)
            #expect(decision == .allowForWindow(durationSeconds: 300, scope: .workspace(workspaceId)))
        }
    }

    @Test("The native approval card keeps the typed input and full launch visible in its scrollable layout")
    func nativeApprovalCardWrapsActionDetails() async throws {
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
            requestId: UUIDv7.generate(), requesterLabel: "Local caller", defaultScope: .workspace(workspaceId),
            offersWholeAppScope: false,
            actions: [
                .init(method: "terminal.send", destination: paneLabel, summary: terminal, stopsLiveDaemon: false),
                .init(method: "pane.start", destination: workspaceLabel, summary: launch, stopsLiveDaemon: false),
            ])

        var decision: IPCApprovalDecision?
        let card = SidebarApprovalCard(prompt: prompt) { _, submitted in decision = submitted }
        try withMounted(card) { host in
            let input = try #require(label("sidebar-approval.action-summary.0", in: host))
            let pane = try #require(label("sidebar-approval.action-destination.0", in: host))
            let command = try #require(label("sidebar-approval.action-summary.1", in: host))
            let workspace = try #require(label("sidebar-approval.action-destination.1", in: host))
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
            #expect(input.bounds.width <= AppStyles.Components.PaneContext.popoverWidth)
            #expect(command.bounds.width > 0)
            #expect(command.bounds.width <= AppStyles.Components.PaneContext.popoverWidth)
            let deny = try #require(button(.deny, in: host))
            #expect(deny.enclosingScrollView == nil)
            try press(.deny, in: host)
            #expect(decision == .deny(reason: nil))
        }
    }

    @Test("Pending, active, and settled approval snapshots expose only their current controls")
    func sidebarShowsPaneLessAttentionAndRevokesTheSelectedGrant() throws {
        let presentation = AgentApprovalPresentationAtom()
        let prompt = makePrompt(scope: .app, offersWholeAppScope: true)
        let grantId = UUIDv7.generate()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let grant = SidebarActiveGrantPresentation(
            grantId: grantId, requesterLabel: prompt.requesterLabel, scope: .app, grantedAt: now,
            expiresAt: now.addingTimeInterval(300))
        var revoked: UUID?
        let actions = SidebarApprovalActions(submitDecision: { _, _ in }, revokeGrant: { revoked = $0 })
        let sidebar = SidebarApprovalAttention(
            presentation: presentation, actions: actions, octiconLoader: makeTestOcticonLoader())

        presentation.apply(.init(pendingApprovals: [prompt], activeGrants: [], recentNotices: []))
        try withMounted(sidebar) { host in
            let attention = try #require(button(.attention, in: host))
            #expect(attention.accessibilityLabel() == "Needs you")
            #expect(attention.accessibilityValue() as? String == "Codex worker, 1 pending")
            #expect(button(.revoke, in: host, scope: grantId.uuidString) == nil)
        }

        presentation.apply(.init(pendingApprovals: [], activeGrants: [grant], recentNotices: []))
        try withMounted(sidebar) { host in
            #expect(button(.attention, in: host) == nil)
            try press(.revoke, in: host, scope: grantId.uuidString)
            #expect(revoked == grantId)
        }

        let notice = SidebarActionNotice(
            id: prompt.requestId, correlationId: UUIDv7.generate(), title: "Action completed")
        presentation.apply(.init(pendingApprovals: [], activeGrants: [], recentNotices: [notice]))
        try withMounted(sidebar) { host in
            #expect(button(.revoke, in: host, scope: grantId.uuidString) == nil)
            let notices = try #require(button(.notices, in: host))
            #expect(notices.accessibilityValue() as? String == "1, Action completed")
        }
    }

    private func makePrompt(
        scope: SidebarApprovalScope, offersWholeAppScope: Bool
    ) -> SidebarPendingApprovalPresentation {
        SidebarPendingApprovalPresentation(
            requestId: UUIDv7.generate(), requesterLabel: "Codex worker", defaultScope: scope,
            offersWholeAppScope: offersWholeAppScope,
            actions: [
                .init(method: "pane.restore", destination: "Pane A", summary: "Restore pane", stopsLiveDaemon: true)
            ])
    }

    private func withMounted<Content: View>(_ content: Content, assertions: (NSView) throws -> Void) throws {
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(x: 0, y: 0, width: 400, height: 500)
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

    private func press(_ control: SidebarApprovalControl, in root: NSView, scope: String? = nil) throws {
        let button = try #require(button(control, in: root, scope: scope), "Missing control: \(control.rawValue)")
        #expect(button.accessibilityLabel() == control.presentation.label)
        try #require(button.accessibilityPerformPress())
    }

    private func button(
        _ control: SidebarApprovalControl, in root: NSView, scope: String? = nil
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
