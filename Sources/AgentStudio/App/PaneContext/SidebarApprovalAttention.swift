import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import Foundation
import SwiftUI

struct SidebarApprovalActions {
    let submitDecision: @MainActor (UUID, IPCApprovalDecision) -> Void
    let revokeGrant: @MainActor (UUID) -> Void
}

struct SidebarApprovalAttention: View {
    let presentation: AgentApprovalPresentationAtom
    let actions: SidebarApprovalActions
    let octiconLoader: OcticonLoader
    @State private var isShowingApprovals = false
    @State private var isShowingNotices = false

    var body: some View {
        let snapshot = presentation.snapshot
        if !snapshot.pendingApprovals.isEmpty || !snapshot.activeGrants.isEmpty || !snapshot.recentNotices.isEmpty {
            VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                if let prompt = snapshot.pendingApprovals.first {
                    pendingRow(prompt, prompts: snapshot.pendingApprovals)
                }
                activeGrants(snapshot.activeGrants)
                if let notice = snapshot.recentNotices.first {
                    noticesRow(notice, notices: snapshot.recentNotices)
                }
                Divider()
            }
            .padding(.horizontal, AppStyles.Shell.Sidebar.Header.contentPadding)
        }
    }

    private func pendingRow(
        _ prompt: SidebarPendingApprovalPresentation, prompts: [SidebarPendingApprovalPresentation]
    ) -> some View {
        let control = SidebarApprovalControl.attention.presentation
        return SidebarApprovalDisclosure(
            control: control, accessibilityValue: "\(prompt.requesterLabel), \(prompts.count) pending",
            action: { isShowingApprovals = true },
            content: {
                HStack(spacing: AppStyles.General.Spacing.standard) {
                    VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                        Text(verbatim: prompt.requesterLabel)
                            .fontWeight(.semibold)
                        if let preview = prompt.actions.first {
                            Text(verbatim: preview.summary)
                                .font(.system(size: AppStyles.General.Typography.textXs))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    SidebarChip(
                        octiconLoader: octiconLoader, text: "\(control.label) \(prompts.count)", style: .warning)
                }
            }
        )
        .popover(isPresented: $isShowingApprovals, arrowEdge: .trailing) {
            SidebarApprovalRequests(prompts: prompts) { requestId, decision in
                isShowingApprovals = false
                actions.submitDecision(requestId, decision)
            }
        }
        .onDisappear { isShowingApprovals = false }
    }

    @ViewBuilder private func activeGrants(_ grants: [SidebarActiveGrantPresentation]) -> some View {
        if grants.count > 3 {
            ScrollView {
                LazyVStack(spacing: AppStyles.General.Spacing.tight) { grantRows(grants) }
            }
            .frame(height: AppStyles.General.Button.compact * 5)
        } else {
            grantRows(grants)
        }
    }

    private func grantRows(_ grants: [SidebarActiveGrantPresentation]) -> some View {
        ForEach(grants, id: \.grantId) { grant in
            SidebarApprovalGrantRow(grant: grant, revokeGrant: actions.revokeGrant)
        }
    }

    private func noticesRow(_ notice: SidebarActionNotice, notices: [SidebarActionNotice]) -> some View {
        let control = SidebarApprovalControl.notices.presentation
        return SidebarApprovalDisclosure(
            control: control, accessibilityValue: "\(notices.count), \(notice.title)",
            action: { isShowingNotices = true },
            content: {
                HStack(spacing: AppStyles.General.Spacing.standard) {
                    VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                        Text(control.label).fontWeight(.semibold)
                        Text(verbatim: notice.title)
                            .font(.system(size: AppStyles.General.Typography.textXs))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    SidebarChip(octiconLoader: octiconLoader, text: String(notices.count), style: .neutral)
                }
            }
        )
        .popover(isPresented: $isShowingNotices, arrowEdge: .trailing) {
            SidebarApprovalNotices(notices: notices)
        }
        .onDisappear { isShowingNotices = false }
    }
}

private struct SidebarApprovalDisclosure<Content: View>: View {
    let control: PaneContextControlModel
    let accessibilityValue: String
    let action: @MainActor () -> Void
    @ViewBuilder let content: () -> Content
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            SidebarRowShell(isHovering: isHovered) {
                content()
                    .font(.system(size: AppStyles.General.Typography.textSm))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .controlHelp(control.tooltip)
        .onHover { isHovered = $0 }
        .accessibilityHidden(true)
        .background {
            AccessibilityPressBridge(
                identifier: control.identifier, label: control.label, value: accessibilityValue,
                help: control.accessibilityHelp, action: action)
        }
    }
}

private struct SidebarApprovalRequests: View {
    let prompts: [SidebarPendingApprovalPresentation]
    let onDecision: @MainActor (UUID, IPCApprovalDecision) -> Void
    @State private var selectedRequestId: UUID?

    private var selectedPrompt: SidebarPendingApprovalPresentation? {
        if let selectedRequestId, let prompt = prompts.first(where: { $0.requestId == selectedRequestId }) {
            return prompt
        }
        return prompts.first
    }

    var body: some View {
        if let selectedPrompt {
            VStack(spacing: 0) {
                if prompts.count > 1 {
                    let control = SidebarApprovalControl.request.presentation
                    Picker(control.label, selection: selection(fallback: selectedPrompt.requestId)) {
                        ForEach(prompts, id: \.requestId) { prompt in
                            Text(verbatim: requestLabel(prompt)).tag(prompt.requestId)
                        }
                    }
                    .accessibilityIdentifier(control.identifier)
                    .controlHelp(control.tooltip)
                    .padding(AppStyles.Components.PopoverPanel.contentPadding)
                }
                SidebarApprovalCard(prompt: selectedPrompt, onDecision: onDecision)
                    .id(selectedPrompt.requestId)
            }
            .frame(width: AppStyles.Components.PaneContext.popoverWidth)
        }
    }

    private func selection(fallback: UUID) -> Binding<UUID> {
        Binding(get: { selectedPrompt?.requestId ?? fallback }, set: { selectedRequestId = $0 })
    }

    private func requestLabel(_ prompt: SidebarPendingApprovalPresentation) -> String {
        guard let preview = prompt.actions.first else { return prompt.requesterLabel }
        return "\(prompt.requesterLabel) · \(preview.summary) · \(preview.destination)"
    }
}

private struct SidebarApprovalGrantRow: View {
    let grant: SidebarActiveGrantPresentation
    let revokeGrant: @MainActor (UUID) -> Void

    var body: some View {
        let scope = SidebarApprovalControl.scopeLabel(grant.scope)
        SidebarRowShell {
            HStack(spacing: AppStyles.General.Spacing.standard) {
                VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                    Text(verbatim: grant.requesterLabel).fontWeight(.semibold)
                    Text(scope).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Text(timerInterval: grant.grantedAt...grant.expiresAt, countsDown: true, showsHours: false)
                    .monospacedDigit()
                    .accessibilityIdentifier("sidebar-approval.countdown.\(grant.grantId.uuidString)")
                PaneContextActionButton(
                    SidebarApprovalControl.revoke.presentation, role: .alternative, scope: grant.grantId.uuidString
                ) { revokeGrant(grant.grantId) }
            }
            .font(.system(size: AppStyles.General.Typography.textXs))
        }
        .background {
            RoundedRectangle(cornerRadius: AppStyles.Shell.Sidebar.rowCornerRadius)
                .fill(Color.primary.opacity(AppStyles.General.Fill.subtle))
        }
    }
}
