import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import Foundation
import SwiftUI

struct SidebarApprovalCard: View {
    let prompt: SidebarPendingApprovalPresentation
    let onDecision: @MainActor (UUID, IPCApprovalDecision) -> Void
    @State private var grantScope: SidebarApprovalScope
    @State private var denialReason = ""

    init(
        prompt: SidebarPendingApprovalPresentation,
        onDecision: @escaping @MainActor (UUID, IPCApprovalDecision) -> Void
    ) {
        self.prompt = prompt
        self.onDecision = onDecision
        _grantScope = State(initialValue: prompt.defaultScope)
    }

    var body: some View {
        PopoverPanel(
            width: AppStyles.Components.PaneContext.popoverWidth,
            height: .contentSized(maximumHeight: AppStyles.Components.PaneContext.popoverMaximumHeight),
            identifier: "sidebar-approval.card"
        ) {
            VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                Text("Approval")
                    .font(.system(size: AppStyles.General.Typography.textBase, weight: .semibold))
                Text(verbatim: prompt.requesterLabel)
                    .font(.system(size: AppStyles.General.Typography.textSm))
                    .accessibilityIdentifier("sidebar-approval.requester")
            }
        } content: {
            ForEach(prompt.actions.indices, id: \.self) { index in
                actionPreview(prompt.actions[index], index: index)
            }
        } footer: {
            AskAnswerForm.approvalReview(
                approveOnce: .init(SidebarApprovalControl.approveOnce.presentation) {
                    onDecision(prompt.requestId, .approveOnce)
                },
                allowForWindow: .init(SidebarApprovalControl.allowForWindow.presentation) {
                    onDecision(
                        prompt.requestId,
                        .allowForWindow(
                            durationSeconds: IPCActionTimedGrantPolicy.lifetimeSeconds, scope: decisionScope))
                },
                deny: .init(SidebarApprovalControl.deny.presentation) {
                    let reason = denialReason.trimmingCharacters(in: .whitespacesAndNewlines)
                    onDecision(prompt.requestId, .deny(reason: reason.isEmpty ? nil : reason))
                },
                reason: SidebarApprovalControl.denialReason.presentation,
                denialReason: $denialReason,
                grantScope: { scopeSelection }
            )
        }
    }

    private func actionPreview(_ preview: SidebarApprovalActionPreview, index: Int) -> some View {
        let summary = "\(index + 1). \(preview.summary)"
        return VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
            Text(verbatim: summary)
                .fontWeight(.medium)
                .textSelection(.enabled)
                .accessibilityHidden(true)
                .background {
                    AccessibilityLabelBridge(
                        identifier: "sidebar-approval.action-summary.\(index)", label: summary, role: .staticText)
                }
            if preview.method != preview.summary {
                Text(verbatim: preview.method).foregroundStyle(.secondary)
            }
            Text(verbatim: preview.destination)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .accessibilityHidden(true)
                .background {
                    AccessibilityLabelBridge(
                        identifier: "sidebar-approval.action-destination.\(index)", label: preview.destination,
                        role: .staticText)
                }
            if preview.stopsLiveDaemon {
                Text("Stops a live terminal daemon")
                    .fontWeight(.medium)
                    .foregroundStyle(SidebarChip.Style.warning.foreground)
            }
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
        .lineLimit(nil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var scopeSelection: some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
            let description = SidebarApprovalControl.grantScope.presentation
            Text(description.label)
                .fontWeight(.medium)
                .controlHelp(description.tooltip)
            if case .workspace = prompt.defaultScope, prompt.offersWholeAppScope {
                HStack(spacing: AppStyles.General.Spacing.tight) {
                    scopeButton(.workspace, scope: prompt.defaultScope)
                    scopeButton(.allWorkspaces, scope: .app)
                }
            } else {
                Text(SidebarApprovalControl.scopeLabel(prompt.defaultScope))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("sidebar-approval.fixed-scope")
            }
        }
    }

    private func scopeButton(_ action: SidebarApprovalControl, scope: SidebarApprovalScope) -> some View {
        PaneContextActionButton(action.presentation, role: .alternative, isSelected: scope == grantScope) {
            grantScope = scope
        }
    }

    private var decisionScope: IPCGrantScope {
        switch grantScope {
        case .workspace(let workspaceId): .workspace(workspaceId)
        case .app: .app
        }
    }
}
