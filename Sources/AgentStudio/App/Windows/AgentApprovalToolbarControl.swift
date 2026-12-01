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
    @State private var isHovered = false
    @State private var selectedItem: ApprovalsPopoverModel.Selection?
    @State private var isDetailDismissed = false
    @State private var drafts: [UUID: Draft] = [:]
    @State private var labels = ApprovalsTimeLabels.empty
    @State private var cachedKeyboardItems: [SelectablePopoverKeyboardItem<ApprovalsPopoverModel.Selection>] = []

    private static let toolbarControl = AgentApprovalControl.toolbarPresentation()
    private var model: ApprovalsPopoverModel { presentation.snapshot }

    private var effectiveSelection: ApprovalsPopoverModel.Selection? {
        if let selectedItem, model.orderedSelectionSet.contains(selectedItem) {
            return selectedItem
        }
        return model.orderedSelections.first
    }

    var body: some View {
        trigger
            .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                approvalPanel
                    .background(
                        SelectablePopoverKeyboardBridge(
                            items: cachedKeyboardItems,
                            selectedItemId: effectiveSelection,
                            auxiliaryAction: nil,
                            onSelect: { item in
                                selectedItem = item
                                isDetailDismissed = false
                            },
                            onHighlight: { item in
                                selectedItem = item
                                isDetailDismissed = false
                            },
                            onDismiss: { isPopoverPresented = false },
                            matchesAdditionalDismissShortcut: { _ in false },
                            capturesFirstResponder: false
                        )
                        .frame(width: 0, height: 0)
                    )
                    .onAppear { syncSelection() }
                    .onChange(of: model.orderedSelections) { _, _ in syncSelection() }
                    .task(id: model.timing) { [timing = model.timing, clock] in
                        await timing.publish(clock: clock) { updated in labels = updated }
                    }
            }
            .onChange(of: isPopoverPresented) { _, isPresented in
                if isPresented {
                    isDetailDismissed = false
                    syncSelection()
                } else {
                    selectedItem = nil
                    isDetailDismissed = false
                    drafts.removeAll()
                    labels = .empty
                }
            }
    }

    private func syncSelection() {
        cachedKeyboardItems = model.orderedSelections.map { SelectablePopoverKeyboardItem(id: $0) }
        if let selectedItem, model.orderedSelectionSet.contains(selectedItem) { return }
        selectedItem = model.orderedSelections.first
        if selectedItem != nil { isDetailDismissed = false }
    }

    private var trigger: some View {
        let enabled = model.hasContent
        let control = Self.toolbarControl
        return Group {
            if enabled {
                Button(action: togglePopover) { flagChip }
                    .buttonStyle(.plain)
                    .onHover { isHovered = $0 }
                    .controlHelp(control.tooltip)
            } else {
                Button(action: togglePopover) { flagChip }
                    .buttonStyle(.plain)
                    .disabled(true)
            }
        }
        .accessibilityHidden(true)
        .background {
            AccessibilityPressBridge(
                identifier: MainToolbarControl.agentApprovals.rawValue, label: control.label,
                value: model.badge, isEnabled: enabled, isSelected: isPopoverPresented,
                help: enabled ? control.accessibilityHelp : nil, action: togglePopover)
        }
    }

    private var flagChip: some View {
        let hasBadge = model.badge != nil
        let enabled = model.hasContent
        let buttonSize = AppStyles.Shell.Chrome.ToolbarButton.size
        return HStack(spacing: AppStyles.General.Spacing.tight) {
            toolbarIconView
                .foregroundStyle(hasBadge ? SidebarChip.Style.warning.foreground : (enabled ? .primary : .secondary))
            if let badge = model.badge {
                Text(badge)
                    .font(.system(size: AppStyles.General.Typography.textBase, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: AppStyles.Components.PaneContext.approvalToolbarWidth, height: buttonSize)
        .background(
            ChromeToolbarCapsuleBackground(
                isSelected: isPopoverPresented,
                isHovered: enabled && isHovered
            )
        )
        .opacity(enabled ? 1 : AppStyles.Components.PaneContext.excludedFilterOpacity)
        .contentShape(Capsule())
    }

    @ViewBuilder private var toolbarIconView: some View {
        switch Self.toolbarControl.icon {
        case .system(let symbol):
            Image(systemName: symbol)
                .font(.system(size: AppStyles.Shell.Chrome.ToolbarButton.iconSize, weight: .medium))
        case .octicon(let name):
            OcticonImage(name: name, size: AppStyles.Shell.Chrome.ToolbarButton.iconSize, loader: octiconLoader)
        }
    }

    private func togglePopover() {
        guard model.hasContent else { return }
        isPopoverPresented.toggle()
    }

    private var detailTitle: String {
        switch effectiveSelection {
        case .request(let id):
            model.requestByID[id]?.actions.first?.title ?? "Approval details"
        case .grant(let id):
            model.grantByID[id]?.title ?? "Active grant"
        case .resolved(let id):
            model.resolvedByID[id]?.title ?? "Resolved action"
        case nil:
            "Details"
        }
    }

    private var selectedTargetPaneId: UUID? {
        switch effectiveSelection {
        case .request(let id):
            model.requestByID[id]?.actions.first?.targetPaneId ?? model.firstTargetPaneId
        case .resolved(let id):
            model.resolvedByID[id]?.targetPaneId ?? model.firstTargetPaneId
        case .grant, nil:
            model.firstTargetPaneId
        }
    }

    private var approvalPanel: some View {
        let activeSelection = effectiveSelection
        let showsDetail = activeSelection != nil && !isDetailDismissed
        return PopoverDetailSplit(
            isPresented: showsDetail, title: detailTitle,
            width: AppStyles.Components.PaneContext.messageDetailsWidth,
            maximumHeight: AppStyles.Components.PaneContext.popoverMaximumHeight,
            identifier: "agent-approvals.detail", onExit: exitDetails
        ) {
            PopoverPanel(
                width: AppStyles.Components.PaneContext.messagesPopoverIdealWidth,
                height: .contentSized(maximumHeight: AppStyles.Components.PaneContext.popoverMaximumHeight),
                contentSpacing: AppStyles.Components.PaneContext.messageSectionSpacing,
                separatesFooter: !model.resolved.isEmpty || selectedTargetPaneId != nil,
                identifier: "agent-approvals.popover", tracksContentHeight: true
            ) {
                HStack(spacing: AppStyles.General.Spacing.standard) {
                    Text("Approvals").fontWeight(.bold)
                    if model.badge != nil { Text(model.count, format: .number).foregroundStyle(.secondary) }
                }
                .font(.system(size: AppStyles.General.Typography.textBase))
            } content: {
                ScrollViewReader { proxy in
                    VStack(alignment: .leading, spacing: AppStyles.Components.PaneContext.messageSectionSpacing) {
                        if !model.requests.isEmpty {
                            section("Needs you", count: model.requests.count, identifier: "agent-approvals.needs-you") {
                                ForEach(model.requests) {
                                    requestRow($0, isSelected: activeSelection == .request($0.id))
                                        .id(ApprovalsPopoverModel.Selection.request($0.id))
                                }
                            }
                        }
                        if !model.grants.isEmpty {
                            section(
                                "Active grants", count: model.grants.count, identifier: "agent-approvals.active-grants"
                            ) {
                                ForEach(model.grants) {
                                    grantRow($0, isSelected: activeSelection == .grant($0.id))
                                        .id(ApprovalsPopoverModel.Selection.grant($0.id))
                                }
                            }
                        }
                        if !model.resolved.isEmpty {
                            section("Resolved", count: nil, identifier: "agent-approvals.resolved") {
                                ForEach(model.resolved) {
                                    resolvedRow($0, isSelected: activeSelection == .resolved($0.id))
                                        .id(ApprovalsPopoverModel.Selection.resolved($0.id))
                                }
                            }
                        }
                    }
                    .onChange(of: activeSelection) { _, target in
                        guard let target else { return }
                        proxy.scrollTo(target)
                    }
                }
            } footer: {
                footer(target: selectedTargetPaneId)
            }
        } detail: {
            detailContent(for: activeSelection)
        } close: {
            PaneContextActionButton(AgentApprovalControl.closeDetails.presentation, role: .rowDismiss(octiconLoader)) {
                isDetailDismissed = true
            }
        }
    }

    private func section<Rows: View>(
        _ title: String, count: Int?, identifier: String, @ViewBuilder rows: () -> Rows
    ) -> some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.loose) {
            PopoverPanelSectionHeader(title, variant: .content(count: count))
                .accessibilityIdentifier(identifier)
            VStack(alignment: .leading, spacing: AppStyles.Components.PaneContext.messageRowSpacing) {
                rows()
            }
        }
    }

    private func exitDetails() {
        isPopoverPresented = false
    }

    private func select(_ item: ApprovalsPopoverModel.Selection) {
        selectedItem = item
        isDetailDismissed = false
    }

    private func rowSurface<Content: View>(
        isSelected: Bool, selection: ApprovalsPopoverModel.Selection, @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, AppStyles.General.Spacing.loose)
            .padding(.vertical, AppStyles.General.Spacing.standard)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: AppStyles.General.CornerRadius.panel)
                        .fill(Color.black.opacity(0.24))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(AppStyles.General.Accent.primaryColor)
                                .frame(width: 2.5)
                                .padding(.vertical, AppStyles.General.Spacing.standard)
                        }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { select(selection) }
    }

    private func requestRow(_ request: ApprovalsPopoverModel.Request, isSelected: Bool) -> some View {
        rowSurface(isSelected: isSelected, selection: .request(request.id)) {
            HStack(alignment: .top, spacing: AppStyles.General.Spacing.loose) {
                PaneContextRowGlyph(
                    icon: AgentApprovalControl.pendingGlyph.presentation.icon, style: .warning,
                    octiconLoader: octiconLoader)
                VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
                    ForEach(request.actions) { action in
                        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                            HStack(alignment: .top, spacing: AppStyles.General.Spacing.standard) {
                                Text(action.title).fontWeight(.semibold)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if action.id == request.actions.first?.id {
                                    PaneContextActionButton(
                                        AgentApprovalControl.dismissRequest.presentation,
                                        role: .rowDismiss(octiconLoader),
                                        scope: request.id.uuidString
                                    ) { submit(.cancelled, for: request.id) }
                                    .offset(y: -AppStyles.General.Spacing.tight)
                                }
                            }
                            Text("Target: \(action.target) · \(request.caller) · \(age(request.id))")
                                .foregroundStyle(.secondary)
                        }
                        if let code = action.inlineCode {
                            PaneContextCodeBlock(
                                code: code, lineLimit: AppPolicies.PaneContext.approvalInlineCodeLines)
                        }
                        if let explanation = action.explanation { Text(explanation).foregroundStyle(.secondary) }
                        if action.stopsLiveDaemon { liveDaemonWarning }
                    }
                    if isSelected || model.requests.count == 1 {
                        reviewForm(request)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: AppStyles.General.Typography.textSm))
        }
    }

    private var liveDaemonWarning: some View {
        Text("Stops a live terminal daemon").foregroundStyle(SidebarChip.Style.warning.foreground)
    }

    private func reviewForm(_ request: ApprovalsPopoverModel.Request) -> some View {
        let scope = request.id.uuidString
        return AskAnswerForm.approvalReview(
            AgentApprovalControl.review, scope: scope,
            denialReason: Binding(
                get: { drafts[request.id]?.reason ?? "" },
                set: { drafts[request.id, default: Draft()].reason = $0 }),
            details: nil,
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

    private func grantRow(_ grant: ApprovalsPopoverModel.Grant, isSelected: Bool) -> some View {
        rowSurface(isSelected: isSelected, selection: .grant(grant.id)) {
            HStack(alignment: .top, spacing: AppStyles.General.Spacing.loose) {
                PaneContextRowGlyph(
                    icon: AgentApprovalControl.grantGlyph.presentation.icon, style: .success,
                    octiconLoader: octiconLoader)
                VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                    HStack(alignment: .center, spacing: AppStyles.General.Spacing.standard) {
                        Text(grant.title).fontWeight(.semibold)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        PaneContextActionButton(
                            AgentApprovalControl.revoke.presentation, role: .destructive, scope: grant.id.uuidString
                        ) { actions.revokeGrant(grant.id) }
                    }
                    HStack(spacing: AppStyles.General.Spacing.standard) {
                        Text(grant.caller).foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.secondary)
                        Text("\(labels.remaining[grant.id] ?? "—") left")
                            .monospacedDigit()
                            .foregroundStyle(SidebarChip.Style.success.foreground)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: AppStyles.General.Typography.textSm))
        }
    }

    private func resolvedGlyph(for outcome: SidebarActionNotice.Outcome)
        -> (control: AgentApprovalControl, style: SidebarChip.Style)
    {
        switch outcome {
        case .approved: (.resolvedApprovedGlyph, .success)
        case .denied, .failed: (.resolvedDeniedGlyph, .danger)
        case .cancelled, .revoked, .other: (.resolvedNeutralGlyph, .neutral)
        }
    }

    private func resolvedRow(_ item: ApprovalsPopoverModel.ResolvedItem, isSelected: Bool) -> some View {
        let glyph = resolvedGlyph(for: item.outcome)
        return rowSurface(isSelected: isSelected, selection: .resolved(item.id)) {
            HStack(alignment: .top, spacing: AppStyles.General.Spacing.loose) {
                PaneContextRowGlyph(
                    icon: glyph.control.presentation.icon, style: glyph.style, octiconLoader: octiconLoader)
                VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                    HStack(alignment: .top, spacing: AppStyles.General.Spacing.standard) {
                        Text(item.title).fontWeight(.semibold).foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(age(item.id)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    if let subtitle = item.targetSubtitle {
                        Text(subtitle).foregroundStyle(.secondary)
                    }
                    if let code = item.inlineCode {
                        PaneContextCodeBlock(
                            code: code, lineLimit: AppPolicies.PaneContext.approvalInlineCodeLines)
                    }
                    if let outcomeText = item.outcomeText {
                        Text(outcomeText)
                            .foregroundStyle(
                                item.outcome == .other ? .secondary : glyph.style.foreground)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: AppStyles.General.Typography.textSm))
        }
    }

    @ViewBuilder private func footer(target: UUID?) -> some View {
        if !model.resolved.isEmpty || target != nil {
            HStack {
                if !model.resolved.isEmpty {
                    PaneContextActionButton(
                        AgentApprovalControl.dismissAllNotices.presentation, role: .utility(octiconLoader)
                    ) {
                        actions.dismissAllNotices()
                        if model.requests.isEmpty && model.grants.isEmpty { isPopoverPresented = false }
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

    @ViewBuilder private func detailContent(for selection: ApprovalsPopoverModel.Selection?) -> some View {
        switch selection {
        case .request(let id):
            if let request = model.requestByID[id] {
                ForEach(request.actions) { approvalDetails($0, request: request) }
            }
        case .grant(let id):
            if let grant = model.grantByID[id] {
                grantDetails(grant)
            }
        case .resolved(let id):
            if let item = model.resolvedByID[id] {
                resolvedDetails(item)
            }
        case nil:
            EmptyView()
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

    private func grantDetails(_ grant: ApprovalsPopoverModel.Grant) -> some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
            Grid(alignment: .leading, horizontalSpacing: AppStyles.General.Spacing.loose) {
                metadata("Scope", value: grant.scopeLabel)
                metadata("Caller", value: grant.caller)
                metadata("Remaining", value: "\(labels.remaining[grant.id] ?? "—") left")
            }
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
    }

    private func resolvedDetails(_ item: ApprovalsPopoverModel.ResolvedItem) -> some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
            if let code = item.code {
                PaneContextCodeBlock(code: code)
                    .background {
                        AccessibilityLabelBridge(
                            identifier: "agent-approvals.resolved-preview.\(item.id.uuidString)",
                            label: item.fullPreviewLabel ?? "", role: .staticText)
                    }
            }
            Grid(alignment: .leading, horizontalSpacing: AppStyles.General.Spacing.loose) {
                if let method = item.method { metadata("Action", value: method) }
                if let caller = item.caller { metadata("Caller", value: caller) }
                if let target = item.target { metadata("Target pane", value: target) }
                if let outcomeText = item.outcomeText { metadata("Outcome", value: outcomeText) }
                metadata("Resolved", value: age(item.id))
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
