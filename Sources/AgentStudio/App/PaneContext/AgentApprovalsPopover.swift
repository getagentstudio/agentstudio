import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioSharedComponents
import Foundation
import SwiftUI

struct AgentApprovalsPopover: View {
    let presentation: AgentApprovalPresentationAtom
    let actions: AgentApprovalToolbarActions
    @State private var selectedRequestId: UUID?

    private struct PanelLayout: Hashable {
        let selectedRequestId: UUID?
        let hasMultipleRequests: Bool
        let grantIds: [UUID]
        let noticeIds: [UUID]
    }

    var body: some View {
        let snapshot = presentation.snapshot
        let requests = snapshot.pendingApprovals
        let selectedRequest = requests.first { $0.requestId == selectedRequestId } ?? requests.first
        let layout = PanelLayout(
            selectedRequestId: selectedRequest?.requestId, hasMultipleRequests: requests.count > 1,
            grantIds: snapshot.activeGrants.map(\.grantId), noticeIds: snapshot.recentNotices.map(\.id))

        panel(snapshot, selectedRequest: selectedRequest)
            // The shared panel sizes itself once per mount. Re-measure when the selected request or rows change.
            .id(layout)
    }

    @ViewBuilder private func panel(
        _ snapshot: SidebarApprovalAttentionSnapshot, selectedRequest: SidebarPendingApprovalPresentation?
    ) -> some View {
        let width = AppStyles.Components.PaneContext.messagesPopoverIdealWidth
        let height = PopoverPanelHeight.contentSized(
            maximumHeight: AppStyles.Components.PaneContext.popoverMaximumHeight)
        let identifier = "agent-approvals.popover"
        let hasNotices = !snapshot.recentNotices.isEmpty
        if selectedRequest != nil || hasNotices {
            PopoverPanel(width: width, height: height, identifier: identifier) {
                sections(snapshot, selectedRequest: selectedRequest)
            } footer: {
                VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
                    if let selectedRequest {
                        AgentApprovalDecisionForm(prompt: selectedRequest, onDecision: actions.submitDecision)
                    }
                    if hasNotices {
                        PaneContextActionButton(
                            AgentApprovalControl.dismissAllNotices.presentation, role: .alternative,
                            action: actions.dismissAllNotices)
                    }
                }
            }
        } else {
            PopoverPanel(width: width, height: height, identifier: identifier) {
                EmptyView()
            } content: {
                sections(snapshot, selectedRequest: selectedRequest)
            }
        }
    }

    @ViewBuilder private func sections(
        _ snapshot: SidebarApprovalAttentionSnapshot, selectedRequest: SidebarPendingApprovalPresentation?
    ) -> some View {
        if let selectedRequest {
            VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
                PopoverPanelSectionHeader("Needs you", variant: .content(count: snapshot.pendingApprovals.count))
                    .approvalDetailAccessibilityLabel(
                        "Needs you, \(snapshot.pendingApprovals.count)", identifier: "agent-approvals.needs-you")
                if snapshot.pendingApprovals.count > 1 {
                    requestSwitcher(snapshot.pendingApprovals, selectedRequestId: selectedRequest.requestId)
                }
                AgentApprovalRequestPreview(prompt: selectedRequest)
            }
        }
        if !snapshot.activeGrants.isEmpty {
            VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
                PopoverPanelSectionHeader("Active access", variant: .content(count: snapshot.activeGrants.count))
                    .approvalDetailAccessibilityLabel(
                        "Active access, \(snapshot.activeGrants.count)", identifier: "agent-approvals.active-access")
                ForEach(snapshot.activeGrants, id: \.grantId) { grant in
                    AgentApprovalGrantRow(grant: grant, revokeGrant: actions.revokeGrant)
                }
            }
        }
        if !snapshot.recentNotices.isEmpty {
            VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
                PopoverPanelSectionHeader("Recent", variant: .content(count: snapshot.recentNotices.count))
                    .approvalDetailAccessibilityLabel(
                        "Recent, \(snapshot.recentNotices.count)", identifier: "agent-approvals.recent")
                ForEach(Array(snapshot.recentNotices.enumerated()), id: \.element.id) { index, notice in
                    AgentApprovalNoticeRow(notice: notice, index: index)
                }
            }
        }
        if snapshot == .empty {
            CenteredEmptyState("No notifications yet", identifier: "agent-approvals.empty")
        }
    }

    private func requestSwitcher(_ requests: [SidebarPendingApprovalPresentation], selectedRequestId: UUID) -> some View
    {
        ScrollView(.horizontal) {
            HStack(spacing: AppStyles.General.Spacing.tight) {
                ForEach(Array(requests.enumerated()), id: \.element.requestId) { index, request in
                    let control = AgentApprovalControl.requestPresentation(position: index + 1)
                    PaneContextActionButton(
                        control, role: .alternative, isSelected: request.requestId == selectedRequestId
                    ) {
                        self.selectedRequestId = request.requestId
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

private struct AgentApprovalGrantRow: View {
    let grant: SidebarActiveGrantPresentation
    let revokeGrant: @MainActor (UUID) -> Void

    var body: some View {
        let grantIdentifier = grant.grantId.uuidString
        let scopeLabel = AgentApprovalControl.scopeLabel(grant.scope)
        let expiryTime = grant.expiresAt.formatted(date: .omitted, time: .standard)
        HStack(spacing: AppStyles.General.Spacing.standard) {
            VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                Text(verbatim: grant.requesterLabel).fontWeight(.semibold)
                    .approvalDetailAccessibilityLabel(
                        grant.requesterLabel, identifier: "agent-approvals.grant-requester.\(grantIdentifier)")
                Text(scopeLabel).foregroundStyle(.secondary)
                    .approvalDetailAccessibilityLabel(
                        scopeLabel, identifier: "agent-approvals.grant-scope.\(grantIdentifier)")
            }
            Spacer(minLength: 0)
            Text(timerInterval: grant.grantedAt...grant.expiresAt, countsDown: true, showsHours: false)
                .monospacedDigit()
                .approvalDetailAccessibilityLabel(
                    "Expires at \(expiryTime)", identifier: "agent-approvals.countdown.\(grantIdentifier)")
            PaneContextActionButton(
                AgentApprovalControl.revoke.presentation, role: .alternative, scope: grantIdentifier
            ) { revokeGrant(grant.grantId) }
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
    }
}

private struct AgentApprovalNoticeRow: View {
    let notice: SidebarActionNotice
    let index: Int

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
            Text(verbatim: notice.title)
                .fontWeight(.semibold)
                .approvalDetailAccessibilityLabel(notice.title, identifier: "agent-approvals.notice.\(index).title")
            ForEach(notice.entries.indices, id: \.self) { stepIndex in
                let detail = notice.entries[stepIndex]
                Text(verbatim: detail)
                    .foregroundStyle(.secondary)
                    .approvalDetailAccessibilityLabel(
                        detail, identifier: "agent-approvals.notice.\(index).step.\(stepIndex)")
            }
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    fileprivate func approvalDetailAccessibilityLabel(_ label: String, identifier: String) -> some View {
        accessibilityHidden(true)
            .background {
                AccessibilityLabelBridge(identifier: identifier, label: label, role: .staticText)
            }
    }
}
