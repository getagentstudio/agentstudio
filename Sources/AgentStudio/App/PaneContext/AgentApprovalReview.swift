import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import Foundation
import SwiftUI

struct AgentApprovalDecisionForm: View {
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
        AskAnswerForm.approvalReview(
            approveOnce: .init(AgentApprovalControl.approveOnce.presentation) {
                onDecision(prompt.requestId, .approveOnce)
            },
            allowForWindow: .init(AgentApprovalControl.allowForWindow.presentation) {
                onDecision(
                    prompt.requestId,
                    .allowForWindow(
                        durationSeconds: IPCActionTimedGrantPolicy.lifetimeSeconds, scope: decisionScope))
            },
            deny: .init(AgentApprovalControl.deny.presentation) {
                let reason = denialReason.trimmingCharacters(in: .whitespacesAndNewlines)
                onDecision(prompt.requestId, .deny(reason: reason.isEmpty ? nil : reason))
            },
            reason: AgentApprovalControl.denialReason.presentation,
            denialReason: $denialReason,
            grantScope: { scopeSelection }
        )
    }

    private var scopeSelection: some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
            let description = AgentApprovalControl.grantScope.presentation
            Text(description.label)
                .fontWeight(.medium)
                .controlHelp(description.tooltip)
            if case .workspace = prompt.defaultScope, prompt.offersWholeAppScope {
                HStack(spacing: AppStyles.General.Spacing.tight) {
                    scopeButton(.workspace, scope: prompt.defaultScope)
                    scopeButton(.allWorkspaces, scope: .app)
                }
            } else {
                Text(AgentApprovalControl.scopeLabel(prompt.defaultScope))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("agent-approvals.fixed-scope")
            }
        }
    }

    private func scopeButton(_ action: AgentApprovalControl, scope: SidebarApprovalScope) -> some View {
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

struct AgentApprovalRequestPreview: View {
    let prompt: SidebarPendingApprovalPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
            Text(verbatim: prompt.requesterLabel)
                .font(.system(size: AppStyles.General.Typography.textSm))
                .accessibilityHidden(true)
                .background {
                    AccessibilityLabelBridge(
                        identifier: "agent-approvals.requester", label: prompt.requesterLabel, role: .staticText)
                }
            ForEach(prompt.actions.indices, id: \.self) { index in
                actionPreview(prompt.actions[index], index: index)
            }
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
                        identifier: "agent-approvals.action-summary.\(index)", label: summary, role: .staticText)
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
                        identifier: "agent-approvals.action-destination.\(index)", label: preview.destination,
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

}
