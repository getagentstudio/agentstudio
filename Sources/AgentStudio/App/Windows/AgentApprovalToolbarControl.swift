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
    @State var labels = ApprovalsTimeLabels.empty

    private static let toolbarControl = AgentApprovalControl.toolbarPresentation()
    var model: ApprovalsPopoverModel { presentation.snapshot }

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
                            items: model.keyboardItems,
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
                            capturesFirstResponder: false,
                            defersToFocusedControl: true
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
                identifier: "agent-approvals.popover", tracksContentHeight: true,
                scrollTarget: activeSelection.map(AnyHashable.init)
            ) {
                HStack(spacing: AppStyles.General.Spacing.standard) {
                    Text("Approvals")
                        .font(.system(size: AppStyles.General.Typography.textBase, weight: .semibold))
                    if model.badge != nil {
                        Text(model.count, format: .number)
                            .font(.system(size: AppStyles.General.Typography.textBase))
                            .foregroundStyle(.secondary)
                    }
                }
            } content: {
                if !model.requests.isEmpty {
                    section("Needs you", count: model.requests.count, identifier: "agent-approvals.needs-you") {
                        ForEach(model.requests) {
                            requestRow($0, isSelected: activeSelection == .request($0.id))
                                .id(AnyHashable(ApprovalsPopoverModel.Selection.request($0.id)))
                        }
                    }
                }
                if !model.grants.isEmpty {
                    section(
                        "Active grants", count: model.grants.count, identifier: "agent-approvals.active-grants"
                    ) {
                        ForEach(model.grants) {
                            grantRow($0, isSelected: activeSelection == .grant($0.id))
                                .id(AnyHashable(ApprovalsPopoverModel.Selection.grant($0.id)))
                        }
                    }
                }
                if !model.resolved.isEmpty {
                    section("Resolved", count: nil, identifier: "agent-approvals.resolved") {
                        ForEach(model.resolved) {
                            resolvedRow($0, isSelected: activeSelection == .resolved($0.id))
                                .id(AnyHashable(ApprovalsPopoverModel.Selection.resolved($0.id)))
                        }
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
                    ZStack(alignment: .leading) {
                        Color.black.opacity(AppStyles.Components.PaneContext.selectedApprovalRowFillOpacity)
                        Rectangle()
                            .fill(AppStyles.General.Accent.primaryColor)
                            .frame(width: AppStyles.Components.PaneContext.selectedApprovalRowAccentWidth)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: AppStyles.General.CornerRadius.panel))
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
                                rowTitle(action.title)
                                if action.id == request.actions.first?.id {
                                    PaneContextActionButton(
                                        AgentApprovalControl.dismissRequest.presentation,
                                        role: .rowDismiss(octiconLoader),
                                        scope: request.id.uuidString
                                    ) { submit(.cancelled, for: request.id) }
                                    .offset(y: -AppStyles.General.Spacing.tight)
                                }
                            }
                            targetLine(path: action.targetPath, paneCode: action.targetPaneCode)
                            metadataLine {
                                metadataItem(MetadataSymbol.agent, request.callerAgent)
                                if let pid = request.callerPid { metadataItem(MetadataSymbol.process, pid) }
                                metadataItem(MetadataSymbol.age, compactAge(request.id)).monospacedDigit()
                            }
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

    var liveDaemonWarning: some View {
        Text("Stops a live terminal daemon").foregroundStyle(SidebarChip.Style.warning.foreground)
    }

    private func reviewForm(_ request: ApprovalsPopoverModel.Request) -> some View {
        let scope = request.id.uuidString
        return AskAnswerForm.approvalReview(
            AgentApprovalControl.review, scope: scope,
            denialReason: Binding(
                get: { drafts[request.id]?.reason ?? "" },
                set: { drafts[request.id, default: Draft()].reason = $0 }),
            octiconLoader: octiconLoader, details: nil,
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
            controlLabel(AgentApprovalControl.grantScope.presentation)
            Spacer(minLength: AppStyles.General.Spacing.standard)
            switch request.scope {
            case .workspace where request.offersWholeAppScope:
                SidebarToolbarSegmentedControl(
                    segments: [
                        scopeSegment(.workspace, value: false, requestId: request.id),
                        scopeSegment(.allWorkspaces, value: true, requestId: request.id),
                    ],
                    selection: drafts[request.id]?.wholeApp ?? false, content: .iconsAndLabels,
                    icon: { wholeApp in
                        controlIcon(
                            (wholeApp ? AgentApprovalControl.allWorkspaces : .workspace).presentation,
                            size: AppStyles.Components.PaneContext.metadataIconSize)
                    },
                    onSelect: { wholeApp in drafts[request.id, default: Draft()].wholeApp = wholeApp }
                )
                .nativePressBridge()
            case .workspace:
                controlLabel(AgentApprovalControl.workspace.presentation)
            case .app:
                controlLabel(AgentApprovalControl.allWorkspaces.presentation)
            }
        }
        .font(.system(size: AppStyles.General.Typography.textXs))
    }

    /// Quiet, non-interactive spec icon + label (scope summary).
    private func controlLabel(_ control: PaneContextControlModel) -> some View {
        HStack(spacing: AppStyles.General.Spacing.tight) {
            controlIcon(control, size: AppStyles.Components.PaneContext.metadataIconSize)
            Text(control.label)
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    @ViewBuilder private func controlIcon(_ control: PaneContextControlModel, size: CGFloat) -> some View {
        switch control.icon {
        case .system(let symbol):
            Image(systemName: symbol).font(.system(size: size)).accessibilityHidden(true)
        case .octicon(let name):
            OcticonImage(name: name, size: size, loader: octiconLoader).accessibilityHidden(true)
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
                        rowTitle(grant.title)
                        PaneContextActionButton(
                            AgentApprovalControl.revoke.presentation, role: .destructive, scope: grant.id.uuidString
                        ) { actions.revokeGrant(grant.id) }
                    }
                    metadataLine {
                        HStack(spacing: AppStyles.General.Spacing.tight) {
                            controlIcon(
                                (grant.isWholeAppScope ? AgentApprovalControl.allWorkspaces : .workspace).presentation,
                                size: AppStyles.Components.PaneContext.metadataIconSize)
                            Text(grant.scopeShortLabel)
                        }
                        metadataItem(MetadataSymbol.agent, grant.callerAgent)
                        metadataItem(MetadataSymbol.age, labels.remaining[grant.id] ?? "—")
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
                    rowTitle(item.title)
                    metadataLine {
                        if let path = item.targetPath { worktreePath(path) }
                        Spacer(minLength: AppStyles.General.Spacing.standard)
                        metadataItem(MetadataSymbol.age, age(item.id)).monospacedDigit().fixedSize()
                    }
                    if let code = item.inlineCode {
                        PaneContextCodeBlock(
                            code: code, lineLimit: AppPolicies.PaneContext.approvalInlineCodeLines)
                    }
                    if let outcomeText = item.outcomeText {
                        Text(outcomeText)
                            .font(.system(size: AppStyles.General.Typography.textXs))
                            .foregroundStyle(.secondary)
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
                    PaneContextActionButton(AgentApprovalControl.toPane.presentation, role: .utility(octiconLoader)) {
                        actions.goToPane(target)
                        isPopoverPresented = false
                    }
                }
            }
        }
    }

    func age(_ id: UUID) -> String { labels.ages[id] ?? "—" }
    func compactAge(_ id: UUID) -> String { labels.compactAges[id] ?? "—" }
}
