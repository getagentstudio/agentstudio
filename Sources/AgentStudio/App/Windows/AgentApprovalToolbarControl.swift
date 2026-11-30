import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import Foundation
import SwiftUI

struct AgentApprovalToolbarActions {
    let submitDecision: @MainActor (UUID, IPCApprovalDecision) -> Void
    let revokeGrant: @MainActor (UUID) -> Void
    let dismissAllNotices: @MainActor () -> Void
    var goToPane: @MainActor (UUID) -> Void = { _ in }
    var paneExists: @MainActor (UUID) -> Bool = { _ in false }
}

struct AgentApprovalToolbarControl: View {
    struct Draft {
        var reason = ""
        var wholeApp = false
    }

    let presentation: AgentApprovalPresentationAtom
    let actions: AgentApprovalToolbarActions
    let octiconLoader: OcticonLoader
    var clock: (any Clock<Duration>)?
    @State private var isPopoverPresented = false
    @State private var selectedRequest: UUID?
    @State private var drafts: [UUID: Draft] = [:]
    @State private var labels = ApprovalsTimeLabels.empty

    private static let toolbarControl = AgentApprovalControl.toolbarPresentation()
    private static let flagIcon: SidebarChip.Icon = {
        switch toolbarControl.icon {
        case .system(let name): .system(name)
        case .octicon(let name): .octicon(name)
        }
    }()
    private var model: ApprovalsPopoverModel { presentation.snapshot }

    var body: some View {
        trigger
            .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                approvalPanel
                    .task(id: model.timing) { [timing = model.timing, clock] in
                        await timing.publish(clock: clock) { updated in labels = updated }
                    }
            }
            .onChange(of: isPopoverPresented) { _, isPresented in
                if !isPresented {
                    selectedRequest = nil
                    drafts.removeAll()
                    labels = .empty
                }
            }
    }

    private var trigger: some View {
        let enabled = model.badge != nil
        let control = Self.toolbarControl
        return Group {
            if enabled {
                Button(action: togglePopover) { flagChip }
                    .buttonStyle(.plain)
                    .controlHelp(control.tooltip)
            } else {
                Button(action: togglePopover) { flagChip }
                    .buttonStyle(.plain)
                    .disabled(true)
            }
        }
        .frame(width: AppStyles.Components.PaneContext.approvalToolbarWidth)
        .accessibilityHidden(true)
        .background {
            AccessibilityPressBridge(
                identifier: MainToolbarControl.agentApprovals.rawValue, label: control.label,
                value: model.badge, isEnabled: enabled, isSelected: isPopoverPresented,
                help: enabled ? control.accessibilityHelp : nil, action: togglePopover)
        }
    }

    private var flagChip: some View {
        SidebarChip(
            icon: Self.flagIcon, octiconLoader: octiconLoader, text: model.badge,
            style: model.badge == nil ? .neutral : .warning)
    }

    private func togglePopover() {
        guard model.badge != nil else { return }
        isPopoverPresented.toggle()
    }

    private var approvalPanel: some View {
        let request = selectedRequest.flatMap { model.requestByID[$0] }
        let action = request?.actions.first
        return PopoverDetailSplit(
            isPresented: action != nil, title: action?.title ?? "",
            width: AppStyles.Components.PaneContext.messageDetailsWidth,
            maximumHeight: AppStyles.Components.PaneContext.popoverMaximumHeight,
            identifier: "agent-approvals.detail", onExit: exitDetails
        ) {
            PopoverPanel(
                width: AppStyles.Components.PaneContext.messagesPopoverIdealWidth,
                height: .contentSized(maximumHeight: AppStyles.Components.PaneContext.popoverMaximumHeight),
                separatesFooter: !model.resolved.isEmpty || model.firstTargetPaneId != nil,
                identifier: "agent-approvals.popover", tracksContentHeight: true
            ) {
                HStack(spacing: AppStyles.General.Spacing.standard) {
                    Text("Approvals").fontWeight(.bold)
                    if model.badge != nil { Text(model.count, format: .number).foregroundStyle(.secondary) }
                }
                .font(.system(size: AppStyles.General.Typography.textBase))
            } content: {
                if !model.requests.isEmpty {
                    PopoverPanelSectionHeader("Needs you", variant: .content(count: model.requests.count))
                        .accessibilityIdentifier("agent-approvals.needs-you")
                    ForEach(model.requests) { requestRow($0) }
                }
                if !model.grants.isEmpty {
                    PopoverPanelSectionHeader("Active grants", variant: .content(count: model.grants.count))
                        .accessibilityIdentifier("agent-approvals.active-grants")
                    ForEach(model.grants) { grantRow($0) }
                }
                if !model.resolved.isEmpty {
                    PopoverPanelSectionHeader("Resolved", variant: .content(count: nil))
                        .accessibilityIdentifier("agent-approvals.resolved")
                    ForEach(model.resolved) { resolvedRow($0) }
                }
            } footer: {
                footer(target: action?.targetPaneId ?? model.firstTargetPaneId)
            }
        } detail: {
            if let request { ForEach(request.actions) { approvalDetails($0, request: request) } }
        } close: {
            PaneContextActionButton(AgentApprovalControl.closeDetails.presentation, role: .rowDismiss(octiconLoader)) {
                selectedRequest = nil
            }
        }
    }

    private func exitDetails() {
        if selectedRequest == nil {
            isPopoverPresented = false
        } else {
            selectedRequest = nil
        }
    }

    private func requestRow(_ request: ApprovalsPopoverModel.Request) -> some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
            HStack(alignment: .top, spacing: AppStyles.General.Spacing.standard) {
                PaneContextRowGlyph(
                    icon: AgentApprovalControl.pendingGlyph.presentation.icon, style: .warning,
                    octiconLoader: octiconLoader)
                VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                    ForEach(request.actions) { action in
                        Text(action.title).fontWeight(.semibold)
                        Text("Target: \(action.target) · \(request.caller) · \(age(request.id))")
                            .foregroundStyle(.secondary)
                        if let code = action.inlineCode {
                            PaneContextCodeBlock(
                                code: code, lineLimit: AppPolicies.PaneContext.collapsedMessageBodyLines)
                        }
                        if let explanation = action.explanation { Text(explanation).foregroundStyle(.secondary) }
                        if action.stopsLiveDaemon { liveDaemonWarning }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                PaneContextActionButton(
                    AgentApprovalControl.dismissRequest.presentation, role: .rowDismiss(octiconLoader),
                    scope: request.id.uuidString
                ) { submit(.cancelled, for: request.id) }
            }
            reviewForm(request)
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
    }

    private var liveDaemonWarning: some View {
        Text("Stops a live terminal daemon").foregroundStyle(SidebarChip.Style.warning.foreground)
    }

    private func reviewForm(_ request: ApprovalsPopoverModel.Request) -> some View {
        let detailIsOpen = selectedRequest == request.id
        let scope = request.id.uuidString
        return AskAnswerForm.approvalReview(
            AgentApprovalControl.review, scope: scope,
            denialReason: Binding(
                get: { drafts[request.id]?.reason ?? "" },
                set: { drafts[request.id, default: Draft()].reason = $0 }),
            details: .init(
                control: (detailIsOpen ? AgentApprovalControl.hideDetails : .showDetails).presentation, scope: scope,
                octiconLoader: octiconLoader, isSelected: detailIsOpen,
                perform: { selectedRequest = detailIsOpen ? nil : request.id }),
            onDecision: { submitSelection($0, request: request) },
            grantScope: { scopeControl(request) })
    }

    private func submitSelection(
        _ selection: AskFormModel.TimedApprovalSelection, request: ApprovalsPopoverModel.Request
    ) {
        switch selection {
        case .approveOnce:
            submit(.approveOnce, for: request.id)
        case .allowForWindow:
            submit(
                .allowForWindow(
                    durationSeconds: IPCActionTimedGrantPolicy.lifetimeSeconds, scope: decisionScope(request)),
                for: request.id)
        case .deny:
            let reason = drafts[request.id]?.reason.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            submit(.deny(reason: reason.isEmpty ? nil : reason), for: request.id)
        }
    }

    private func scopeControl(_ request: ApprovalsPopoverModel.Request) -> some View {
        HStack(spacing: AppStyles.General.Spacing.standard) {
            Text(AgentApprovalControl.grantScope.presentation.label).foregroundStyle(.secondary)
            switch request.scope {
            case .workspace where request.offersWholeAppScope:
                SidebarToolbarSegmentedControl(
                    segments: [
                        scopeSegment(.workspace, value: false, requestId: request.id),
                        scopeSegment(.allWorkspaces, value: true, requestId: request.id),
                    ],
                    selection: drafts[request.id]?.wholeApp ?? false, content: .labels,
                    icon: { _ in EmptyView() },
                    onSelect: { wholeApp in drafts[request.id, default: Draft()].wholeApp = wholeApp }
                )
                .nativePressBridge()
            case .workspace:
                Text(AgentApprovalControl.workspace.presentation.label)
            case .app:
                Text(AgentApprovalControl.allWorkspaces.presentation.label)
            }
        }
    }

    private func scopeSegment(
        _ action: AgentApprovalControl, value: Bool, requestId: UUID
    ) -> SidebarToolbarSegment<Bool> {
        let control = action.presentation
        return .init(
            value: value, label: control.label, accessibilityIdentifier: control.identifier(in: requestId.uuidString),
            tooltipValue: control.tooltip, isEnabled: true)
    }

    private func decisionScope(_ request: ApprovalsPopoverModel.Request) -> IPCGrantScope {
        switch request.scope {
        case .workspace(let id):
            request.offersWholeAppScope && drafts[request.id]?.wholeApp == true ? .app : .workspace(id)
        case .app:
            .app
        }
    }

    private func submit(_ decision: IPCApprovalDecision, for requestId: UUID) {
        actions.submitDecision(requestId, decision)
    }

    private func grantRow(_ grant: ApprovalsPopoverModel.Grant) -> some View {
        HStack(alignment: .center, spacing: AppStyles.General.Spacing.standard) {
            PaneContextRowGlyph(
                icon: AgentApprovalControl.grantGlyph.presentation.icon, style: .neutral, octiconLoader: octiconLoader)
            VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                Text(grant.title).fontWeight(.semibold)
                Text("\(grant.caller) · \(labels.remaining[grant.id] ?? "—") left").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            PaneContextActionButton(
                AgentApprovalControl.revoke.presentation, role: .alternative, scope: grant.id.uuidString
            ) { actions.revokeGrant(grant.id) }
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
    }

    private func resolvedRow(_ notice: SidebarActionNotice) -> some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
            HStack {
                Text(notice.title).fontWeight(.medium)
                Spacer(minLength: 0)
                Text(age(notice.id))
            }
            ForEach(notice.entries.indices, id: \.self) { Text(notice.entries[$0]) }
        }
        .foregroundStyle(.secondary)
        .font(.system(size: AppStyles.General.Typography.textSm))
    }

    @ViewBuilder private func footer(target: UUID?) -> some View {
        if !model.resolved.isEmpty || target != nil {
            HStack {
                if !model.resolved.isEmpty {
                    PaneContextActionButton(
                        AgentApprovalControl.dismissAllNotices.presentation, role: .utility(octiconLoader)
                    ) {
                        actions.dismissAllNotices()
                        if model.badge == nil { isPopoverPresented = false }
                    }
                }
                Spacer(minLength: 0)
                if let target, actions.paneExists(target) {
                    PaneContextActionButton(AgentApprovalControl.toPane.presentation, role: .alternative) {
                        actions.goToPane(target)
                        isPopoverPresented = false
                    }
                }
            }
        }
    }

    private func approvalDetails(_ action: ApprovalsPopoverModel.Action, request: ApprovalsPopoverModel.Request)
        -> some View
    {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
            if let code = action.code {
                PaneContextCodeBlock(code: code)
                    .background {
                        AccessibilityLabelBridge(
                            identifier: "agent-approvals.full-preview.\(action.id)",
                            label: action.fullPreviewLabel ?? "", role: .staticText)
                    }
            }
            if let explanation = action.explanation { Text(explanation).textSelection(.enabled) }
            if action.stopsLiveDaemon { liveDaemonWarning }
            Grid(alignment: .leading, horizontalSpacing: AppStyles.General.Spacing.loose) {
                metadata("Action", value: action.method)
                metadata("Caller", value: request.caller)
                metadata("Target pane", value: action.target)
                metadata(
                    "Wait timeout",
                    value: "\(request.waitLabel) (expires in \(labels.remaining[request.id] ?? "—"))")
            }
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
    }

    private func metadata(_ label: String, value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }

    private func age(_ id: UUID) -> String { labels.ages[id] ?? "—" }
}
