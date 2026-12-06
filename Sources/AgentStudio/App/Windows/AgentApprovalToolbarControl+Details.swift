import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioSharedComponents
import Foundation
import SwiftUI

extension AgentApprovalToolbarControl {
    @ViewBuilder func detailContent(for selection: ApprovalsPopoverModel.Selection?) -> some View {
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
            metadataGrid {
                metadata(icon: "bolt", "Action", value: action.method)
                metadata(icon: MetadataSymbol.agent, "Caller", value: request.caller)
                if let sessionId = request.callerSessionId {
                    copyableMetadata(
                        icon: "person.text.rectangle", "Session ID", value: sessionId,
                        scope: request.id.uuidString)
                }
                if let originPaneId = request.originPaneId {
                    callerPaneMetadata(originPaneId, code: request.originPaneCode, scope: request.id.uuidString)
                }
                if let workspaceName = request.workspaceName {
                    metadata(icon: "square.grid.2x2", "Workspace", value: workspaceName)
                }
                metadata(icon: MetadataSymbol.pane, "Target pane", value: action.target)
                metadata(
                    icon: MetadataSymbol.age, "Wait timeout",
                    value: request.waitLabel
                        + (labels.remaining[request.id].map { " (expires in \($0))" } ?? ""))
            }
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
    }

    private func grantDetails(_ grant: ApprovalsPopoverModel.Grant) -> some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.loose) {
            metadataGrid {
                metadata(icon: "checkmark.shield", "Scope", value: grant.scopeLabel)
                metadata(icon: MetadataSymbol.agent, "Caller", value: grant.caller)
                if let remaining = labels.remaining[grant.id] {
                    metadata(icon: MetadataSymbol.age, "Remaining", value: remaining + " left")
                }
            }
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
    }

    private func resolvedDetails(_ item: ApprovalsPopoverModel.ResolvedItem) -> some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.loose) {
            if let code = item.code {
                PaneContextCodeBlock(code: code)
                    .background {
                        AccessibilityLabelBridge(
                            identifier: "agent-approvals.resolved-preview.\(item.id.uuidString)",
                            label: item.fullPreviewLabel ?? "", role: .staticText)
                    }
            }
            metadataGrid {
                if let method = item.method { metadata(icon: "bolt", "Action", value: method) }
                if let caller = item.caller { metadata(icon: MetadataSymbol.agent, "Caller", value: caller) }
                if let target = item.target { metadata(icon: MetadataSymbol.pane, "Target pane", value: target) }
                if let outcomeText = item.outcomeText {
                    metadata(icon: resolvedOutcomeSymbol(for: item.outcome), "Outcome", value: outcomeText)
                }
                metadata(icon: MetadataSymbol.age, "Resolved", value: age(item.id))
            }
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
    }

    private func resolvedOutcomeSymbol(for outcome: SidebarActionNotice.Outcome) -> String {
        switch outcome {
        case .approved: "checkmark.circle"
        case .denied, .failed: "xmark.circle"
        case .cancelled, .revoked, .other: "minus.circle"
        }
    }

    private func metadataGrid<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Grid(
            alignment: .topLeading,
            horizontalSpacing: AppStyles.General.Spacing.loose,
            verticalSpacing: AppStyles.General.Spacing.loose
        ) {
            content()
        }
        .padding(.top, AppStyles.General.Spacing.tight)
    }

    private func metadataLabel(icon: String, _ label: String) -> some View {
        HStack(spacing: AppStyles.General.Spacing.standard) {
            Image(systemName: icon)
                .font(.system(size: AppStyles.Components.PaneContext.metadataIconSize, weight: .medium))
                .frame(width: AppStyles.Shell.Sidebar.rowLeadingIconColumnWidth, alignment: .center)
                .foregroundStyle(.secondary.opacity(0.85))
                .accessibilityHidden(true)
            Text(label)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func metadata(icon: String, _ label: String, value: String) -> some View {
        GridRow {
            metadataLabel(icon: icon, label)
            Text(value)
                .textSelection(.enabled)
                .lineSpacing(AppStyles.Components.PaneContext.bodyLineSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func copyableMetadata(icon: String, _ label: String, value: String, scope: String) -> some View {
        GridRow {
            metadataLabel(icon: icon, label)
            HStack(alignment: .center, spacing: AppStyles.General.Spacing.standard) {
                Text(value)
                    .font(.system(size: AppStyles.General.Typography.textXs, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                PaneContextActionButton(
                    AgentApprovalControl.copySessionId.presentation,
                    role: .utility(octiconLoader),
                    scope: scope
                ) {
                    actions.copyText(value)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func callerPaneMetadata(_ paneId: UUID, code: String?, scope: String) -> some View {
        GridRow {
            metadataLabel(icon: "arrow.up.left.square", "Caller pane")
            HStack(alignment: .center, spacing: AppStyles.General.Spacing.standard) {
                Text(code ?? String(paneId.uuidString.suffix(8)).uppercased())
                    .font(.system(size: AppStyles.General.Typography.textXs, design: .monospaced))
                    .textSelection(.enabled)
                if actions.paneExists(paneId) {
                    PaneContextActionButton(
                        AgentApprovalControl.toCallerPane.presentation,
                        role: .utility(octiconLoader),
                        scope: "\(scope).detail"
                    ) {
                        focusPane(paneId)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Icon-first row metadata (non-interactive glyphs; full prose stays in the reading pane)

    enum MetadataSymbol {
        static let worktreeOcticon = "octicon-git-worktree"
        static let pane = "terminal"
        static let agent = "sparkles"
        static let process = "cpu"
        static let age = "clock"
    }

    func rowTitle(_ title: String, scope: String? = nil) -> some View {
        Text(title)
            .font(.system(size: AppStyles.General.Typography.textBase, weight: .medium))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if let scope {
                    AccessibilityLabelBridge(
                        identifier: "agent-approvals.row-title." + scope, label: title, role: .staticText)
                }
            }
    }

    func metadataLine<Items: View>(@ViewBuilder items: () -> Items) -> some View {
        HStack(spacing: AppStyles.General.Spacing.loose) { items() }
            .font(.system(size: AppStyles.General.Typography.textXs))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    func metadataItem(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: AppStyles.General.Spacing.tight) {
            Image(systemName: symbol)
                .font(.system(size: AppStyles.Components.PaneContext.metadataIconSize))
                .accessibilityHidden(true)
            Text(text)
        }
    }

    func worktreePath(_ path: String) -> some View {
        HStack(spacing: AppStyles.General.Spacing.tight) {
            OcticonImage(
                name: MetadataSymbol.worktreeOcticon, size: AppStyles.Components.PaneContext.metadataIconSize,
                loader: octiconLoader
            )
            .accessibilityHidden(true)
            Text(path).truncationMode(.middle)
        }
    }

    func targetLine(path: String, paneCode: String?) -> some View {
        metadataLine {
            worktreePath(path)
            Spacer(minLength: AppStyles.General.Spacing.standard)
            if let paneCode {
                HStack(spacing: AppStyles.General.Spacing.tight) {
                    Image(systemName: MetadataSymbol.pane)
                        .font(.system(size: AppStyles.Components.PaneContext.metadataIconSize))
                        .accessibilityHidden(true)
                    Text(paneCode)
                        .font(.system(size: AppStyles.General.Typography.textXxs, design: .monospaced))
                }
                .foregroundStyle(.tertiary)
                .fixedSize()
            }
        }
    }
}
