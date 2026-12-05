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

    @Test("The inline timed approval offers direct approve, deny, both grant scopes and the quiet To pane footer")
    func inlineDecisionButtonsSubmitReviewedScope() async throws {
        let request = makeRequest()
        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(await model(requests: [request]))
        var submissions: [IPCApprovalDecision] = []
        var visitedPane: UUID?
        var actions = makeActions(submit: { _, decision in submissions.append(decision) })
        actions.paneExists = { _ in true }
        actions.goToPane = { visitedPane = $0 }
        try await withToolbar(presentation, actions: actions) { native in
            try native.press(toolbarId)
            native.layout()
            try native.press(control(.approveOnce, request))
            try native.press(control(.allowForWindow, request))
            try native.press(control(.deny, request))
            try native.press(control(.allWorkspaces, request))
            native.layout()
            try native.press(control(.workspace, request))
            native.layout()
            try native.press(control(.allowForWindow, request))
            try native.press(AgentApprovalControl.toPane.presentation.identifier)
            guard case .workspace(let workspaceId) = request.defaultScope else {
                Issue.record("makeRequest must default to a workspace scope")
                return
            }
            #expect(
                submissions == [
                    .approveOnce, .allowForWindow(durationSeconds: 300, scope: .workspace(workspaceId)),
                    .deny(reason: nil), .allowForWindow(durationSeconds: 300, scope: .workspace(workspaceId)),
                ])
            #expect(AgentApprovalControl.toPane.presentation.label == "To pane")
            #expect(AgentApprovalControl.toPane.presentation.accessibilityLabel == "Go to pane")
            #expect(visitedPane == request.actions.first?.targetPaneId)
        }
    }

    @Test("Row metadata is split into icon-ready path, pane code, agent and PID off MainActor")
    func preparedMetadataSplitsProseIntoIconFields() async {
        let paneId = UUIDv7.generate()
        let now = Date()
        let pathRequest = SidebarPendingApprovalPresentation(
            requestId: UUIDv7.generate(), requesterLabel: "Claimed codex · pid 87463",
            defaultScope: .workspace(UUIDv7.generate()), offersWholeAppScope: true,
            actions: [
                .init(
                    method: "terminal.send", destination: "Pane /Users/me/code/watch-fixture/agy · 8f40f16c",
                    summary: IPCApprovalPreviewText.terminalInput("ls\n"), targetPaneId: paneId),
                .init(
                    method: "terminal.send", destination: "Build Logs",
                    summary: IPCApprovalPreviewText.terminalInput("ls\n"), targetPaneId: paneId),
                .init(
                    method: "terminal.send", destination: "Build Logs (1234abcd)",
                    summary: IPCApprovalPreviewText.terminalInput("ls\n"), targetPaneId: paneId),
                .init(
                    method: "terminal.send", destination: "Repo · Build Logs (1234abcd)",
                    summary: IPCApprovalPreviewText.terminalInput("ls\n"), targetPaneId: paneId),
            ], createdAt: now, expiresAt: now.addingTimeInterval(120))
        let unclaimedRequest = SidebarPendingApprovalPresentation(
            requestId: UUIDv7.generate(), requesterLabel: "rapid 99", defaultScope: .app, offersWholeAppScope: false,
            actions: [
                .init(
                    method: "terminal.send", destination: "Build Logs",
                    summary: IPCApprovalPreviewText.terminalInput("ls\n"), targetPaneId: nil)
            ], createdAt: now, expiresAt: now.addingTimeInterval(120))
        let workspaceGrant = SidebarActiveGrantPresentation(
            grantId: UUIDv7.generate(), requesterLabel: "Claimed codex · pid 123",
            scope: .workspace(UUIDv7.generate()), grantedAt: now, expiresAt: now.addingTimeInterval(300),
            workspaceName: "Build Logs")
        let appGrant = SidebarActiveGrantPresentation(
            grantId: UUIDv7.generate(), requesterLabel: "Claimed claude · pid 9", scope: .app, grantedAt: now,
            expiresAt: now.addingTimeInterval(300))
        let notice = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Send terminal input",
            entries: ["Allowed for 5 minutes (workspace)", "Action completed"], createdAt: now,
            outcome: .approved, caller: "Claimed codex · pid 87465", target: "Pane /tmp/a/b/watch-fixture/claude",
            targetPaneId: paneId, grantedWindowDurationSeconds: 300)
        let deniedNotice = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Send terminal input",
            entries: ["Denied", "Approval denied"], createdAt: now,
            outcome: .denied, caller: "Claimed codex · pid 87465", target: "Pane /tmp/a/b/watch-fixture/claude",
            targetPaneId: paneId)

        let prepared = await model(
            requests: [pathRequest, unclaimedRequest], grants: [workspaceGrant, appGrant],
            notices: [notice, deniedNotice])

        let paneCode = String(paneId.uuidString.suffix(8)).uppercased()
        let pathActions = prepared.requests[0].actions
        #expect(pathActions[0].targetPath == "…/watch-fixture/agy")
        #expect(pathActions[0].targetPaneCode == "8F40F16C")
        #expect(pathActions[0].target == "Pane /Users/me/code/watch-fixture/agy · 8f40f16c")
        #expect(pathActions[1].targetPath == "Build Logs")
        #expect(pathActions[1].targetPaneCode == paneCode)
        #expect(pathActions[2].targetPath == "Build Logs")
        #expect(pathActions[2].targetPaneCode == "1234ABCD")
        #expect(pathActions[3].targetPath == "Repo · Build Logs")
        #expect(pathActions[3].targetPaneCode == "1234ABCD")
        #expect(prepared.requests[0].callerAgent == "codex")
        #expect(prepared.requests[0].callerPid == "87463")
        #expect(prepared.requests[0].caller == "Claimed codex · pid 87463")
        #expect(prepared.requests[1].callerAgent == "rapid 99")
        #expect(prepared.requests[1].callerPid == nil)
        #expect(prepared.requests[1].actions[0].targetPaneCode == nil)
        #expect(prepared.grants[0].displayTitle == "Build Logs")
        #expect(prepared.grants[0].scopeShortLabel == "Build Logs")
        #expect(!prepared.grants[0].isWholeAppScope)
        #expect(prepared.grants[0].callerAgent == "codex")
        #expect(prepared.grants[0].callerPid == "123")
        #expect(prepared.grants[1].displayTitle == "All workspaces")
        #expect(prepared.grants[1].scopeShortLabel == "All")
        #expect(prepared.grants[1].isWholeAppScope)
        #expect(prepared.grants[1].callerPid == "9")
        #expect(prepared.resolved[0].targetPath == "…/watch-fixture/claude")
        #expect(prepared.resolved[0].targetPaneCode == paneCode)
        #expect(prepared.resolved[0].callerAgent == "codex")
        #expect(prepared.resolved[0].outcomeBadge == "Allowed · 5m")
        #expect(prepared.resolved[1].outcomeBadge == "Denied")
    }

    @Test("Row ages are compact beside the clock while the reading pane keeps the ago suffix")
    func compactAgesDropAgoSuffix() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recent = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Approval denied",
            createdAt: now.addingTimeInterval(-9))
        let older = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Approval denied",
            createdAt: now.addingTimeInterval(-72))
        let prepared = await model(notices: [recent, older])
        var published: [ApprovalsTimeLabels] = []
        await prepared.timing.publish(clock: TestPushClock(), wallNow: { now }, apply: { published.append($0) })
        #expect(published.count == 1)
        #expect(published.first?.compactAges == [recent.id: "9s", older.id: "1m 12s"])
        #expect(published.first?.ages == [recent.id: "9s ago", older.id: "1m 12s ago"])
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
            // Same native contract as PaneContextApprovalNativeTests: the reason field's identity is
            // published through its AppKit `.label` bridge, and the real NSTextField is the single
            // editable field carrying the catalog placeholder.
            let reasonLabel = try #require(
                native.find(control(.denialReason, request) + ".label") as? any NSAccessibilityProtocol)
            #expect(reasonLabel.accessibilityLabel() == "Reason (optional)")
            try native.typeText(placeholder: "Reason (optional)", value: "Wait for review")
            try native.press(control(.allWorkspaces, request))
            native.layout()
            let panel = try #require(native.find("agent-approvals.popover") as? NSView)
            let openingHeight = panel.bounds.height

            presentation.apply(updated)
            native.layout()

            #expect(native.find("agent-approvals.detail") != nil)
            #expect(panel.bounds.height == openingHeight)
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

    @Test(
        "Popover opening bounds scale to window dimensions and clamp cleanly across desktop, laptop, and narrow windows"
    )
    func popoverSizingScalesWithWindowAndClamps() {
        let desktopHeight = PopoverPanelSizing.windowFraction(0.72, minimumHeight: 280, maximumHeight: 760)
            .resolve(presentingWindowHeight: 1300)
        #expect(desktopHeight == .fixed(760))
        let laptopHeight = PopoverPanelSizing.windowFraction(0.72, minimumHeight: 280, maximumHeight: 760)
            .resolve(presentingWindowHeight: 900)
        #expect(laptopHeight == .fixed(648))

        let desktopPrimary = PopoverPanelSizing.resolvePrimaryWidth(
            presentingWindowWidth: 2200, screenVisibleWidth: 2560)
        let desktopDetail = PopoverPanelSizing.resolveDetailWidth(
            presentingWindowWidth: 2200, screenVisibleWidth: 2560, primaryWidth: desktopPrimary)
        #expect(desktopPrimary == 560)
        #expect(desktopDetail == 620)

        let laptopPrimary = PopoverPanelSizing.resolvePrimaryWidth(
            presentingWindowWidth: 1440, screenVisibleWidth: 1512)
        let laptopDetail = PopoverPanelSizing.resolveDetailWidth(
            presentingWindowWidth: 1440, screenVisibleWidth: 1512, primaryWidth: laptopPrimary)
        #expect(laptopPrimary == 518)
        #expect(laptopDetail == 518)

        let narrowDetail = PopoverPanelSizing.resolveDetailWidth(
            presentingWindowWidth: 280, screenVisibleWidth: 1440, primaryWidth: 480)
        #expect(narrowDetail == AppStyles.Components.PaneContext.messageDetailsWidth)
    }

    @Test("Spot 1 flag tone is amber for pending approvals, green for active grants alone, and neutral for notices")
    func toolbarFlagToneTracksPendingAndGrantState() async {
        let request = makeRequest()
        let grant = SidebarActiveGrantPresentation(
            grantId: UUIDv7.generate(), requesterLabel: "Claimed agy · pid 42",
            scope: .workspace(UUIDv7.generate()), grantedAt: .now,
            expiresAt: Date().addingTimeInterval(300), workspaceName: "Default Workspace")
        let notice = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Action completed",
            entries: ["Allowed"], createdAt: .now, outcome: .approved)

        #expect(AgentApprovalToolbarControl.toolbarFlagTone(for: .empty) == .disabled)
        #expect(AgentApprovalControl.toolbarActionSpec().icon == .system(.checkmarkShield))
        #expect(AgentApprovalControl.pendingGlyph.presentation.icon == .system("checkmark.shield"))
        #expect(AgentApprovalToolbarControl.toolbarFlagTone(for: await model(notices: [notice])) == .neutral)
        #expect(AgentApprovalToolbarControl.toolbarFlagTone(for: await model(grants: [grant])) == .activeGrant)
        #expect(
            AgentApprovalToolbarControl.toolbarFlagTone(for: await model(grants: [grant], notices: [notice]))
                == .activeGrant)
        #expect(
            AgentApprovalToolbarControl.toolbarFlagTone(for: await model(requests: [request], grants: [grant]))
                == .pending)
    }

    @Test("Every pending approval card shows inline decision buttons without selecting it first")
    func multiplePendingApprovalsAllExposeDecisionButtons() async throws {
        let first = makeRequest(input: "echo first\n")
        let second = makeRequest(input: "echo second\n")
        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(await model(requests: [first, second]))
        var decisions: [(UUID, IPCApprovalDecision)] = []
        try await withToolbar(
            presentation, actions: makeActions(submit: { decisions.append(($0, $1)) })
        ) { native in
            try native.press(toolbarId)
            native.layout()
            try native.press(control(.approveOnce, second))
            try native.press(control(.deny, first))
            #expect(decisions.count == 2)
            #expect(decisions[0].0 == second.requestId)
            #expect(decisions[0].1 == .approveOnce)
            #expect(decisions[1].0 == first.requestId)
            #expect(decisions[1].1 == .deny(reason: nil))
        }
    }

    @Test("Caller session ID, workspace, and caller pane actions surface in the card and reading pane")
    func callerMetadataCopiesSessionIdAndNavigatesToCallerPane() async throws {
        let originPaneId = UUIDv7.generate()
        let sessionId = "agy-conv-8f73b9d7"
        let request = makeRequest(
            workspaceName: "Default Workspace", callerSessionId: sessionId, originPaneId: originPaneId)
        let prepared = await model(requests: [request])
        let preparedRequest = try #require(prepared.requests.first)
        #expect(preparedRequest.callerSessionId == sessionId)
        #expect(preparedRequest.originPaneId == originPaneId)
        #expect(preparedRequest.originPaneCode == String(originPaneId.uuidString.suffix(8)).uppercased())
        #expect(preparedRequest.workspaceName == "Default Workspace")

        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(prepared)
        var focusedPanes: [UUID] = []
        var copied: [String] = []
        var actions = makeActions()
        actions.paneExists = { $0 == originPaneId }
        actions.goToPane = { focusedPanes.append($0) }
        actions.copyText = { copied.append($0) }

        try await withToolbar(presentation, actions: actions) { native in
            try native.press(toolbarId)
            native.layout()
            native.layout()
            try native.press(control(.copySessionId, request))
            try native.press(
                AgentApprovalControl.toCallerPane.presentation.identifier(in: "\(request.requestId.uuidString).detail"))
            try native.press(toolbarId)
            native.layout()
            try native.press(control(.toCallerPane, request))
            #expect(copied == [sessionId])
            #expect(focusedPanes == [originPaneId, originPaneId])
        }
    }

    @Test("Split commit button uses the remembered grant duration and formats 1-hour grants and badges")
    func rememberedGrantDurationDrivesPrimaryButtonAndPresentation() async throws {
        let now = Date()
        let hourGrant = SidebarActiveGrantPresentation(
            grantId: UUIDv7.generate(), requesterLabel: "Claimed agy · pid 99",
            scope: .workspace(UUIDv7.generate()), grantedAt: now,
            expiresAt: now.addingTimeInterval(3600), workspaceName: "Build Logs")
        let hourNotice = SidebarActionNotice(
            id: UUIDv7.generate(), correlationId: UUIDv7.generate(), title: "Send terminal input",
            entries: ["Allowed for 1 hour (workspace)", "Action completed"], createdAt: now,
            outcome: .approved, grantedWindowDurationSeconds: 3600)
        let preparedGrantModel = await model(grants: [hourGrant], notices: [hourNotice])
        #expect(preparedGrantModel.badge == "1h")
        #expect(preparedGrantModel.grants.first?.title == "1-hr grant · Workspace: Build Logs")
        #expect(preparedGrantModel.resolved.first?.outcomeBadge == "Allowed · 1h")

        let review = AgentApprovalControl.review(scope: "req", selectedWindow: .oneHour)
        #expect(review.allowForWindow.label == "Approve 1 hr")
        #expect(review.selectedDurationSeconds == 3600)
        #expect(review.windowChoices.map(\.durationSeconds) == [300, 900, 1800, 3600])
        #expect(review.windowChoices.filter(\.isSelected).map(\.durationSeconds) == [3600])

        let request = makeRequest()
        let presentation = AgentApprovalPresentationAtom()
        presentation.apply(await model(requests: [request]))
        var remembered: IPCActionTimedGrantPolicy.WindowOption = .oneHour
        var saved: [IPCActionTimedGrantPolicy.WindowOption] = []
        var submissions: [IPCApprovalDecision] = []
        var actions = makeActions(submit: { _, decision in submissions.append(decision) })
        actions.loadPreferredGrantWindow = { remembered }
        actions.savePreferredGrantWindow = { option in
            remembered = option
            saved.append(option)
        }
        try await withToolbar(presentation, actions: actions) { native in
            try native.press(toolbarId)
            native.layout()
            let primary = try #require(native.find(control(.allowForWindow, request)) as? AccessibilityPressBridgeView)
            #expect(primary.accessibilityLabel() == "Approve 1 hr")
            try native.press(control(.allowForWindow, request))
            guard case .workspace(let workspaceId) = request.defaultScope else {
                Issue.record("makeRequest must default to a workspace scope")
                return
            }
            #expect(submissions == [.allowForWindow(durationSeconds: 3600, scope: .workspace(workspaceId))])
            #expect(saved == [.oneHour])
        }
    }

    private func makeRequest(
        input: String = "printf 'ok'\n",
        workspaceName: String? = nil,
        callerSessionId: String? = nil,
        originPaneId: UUID? = nil
    ) -> SidebarPendingApprovalPresentation {
        let now = Date()
        let actions: [SidebarApprovalActionPreview] = [
            .init(
                method: "terminal.send", destination: "Build Logs (1234ABCD)",
                summary: IPCApprovalPreviewText.terminalInput(input), targetPaneId: UUIDv7.generate(),
                workspaceName: workspaceName)
        ]
        return .init(
            requestId: UUIDv7.generate(), requesterLabel: "Claimed codex · pid 123",
            defaultScope: .workspace(UUIDv7.generate()), offersWholeAppScope: true,
            actions: actions, createdAt: now, expiresAt: now.addingTimeInterval(120),
            callerSessionId: callerSessionId, originPaneId: originPaneId)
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
