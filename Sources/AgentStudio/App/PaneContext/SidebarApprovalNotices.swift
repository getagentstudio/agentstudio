import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioSharedComponents
import SwiftUI

struct SidebarApprovalNotices: View {
    let notices: [SidebarActionNotice]

    var body: some View {
        PopoverPanel(
            width: AppStyles.Components.PaneContext.popoverWidth,
            height: .contentSized(maximumHeight: AppStyles.Components.PaneContext.popoverMaximumHeight),
            identifier: "sidebar-approval.notice-list"
        ) {
            Text(SidebarApprovalControl.notices.presentation.label)
                .font(.system(size: AppStyles.General.Typography.textBase, weight: .semibold))
        } content: {
            ForEach(notices) { notice in
                noticeDetails(notice)
            }
        }
    }

    private func noticeDetails(_ notice: SidebarActionNotice) -> some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
            Text(verbatim: notice.title)
                .fontWeight(.semibold)
            ForEach(notice.entries.indices, id: \.self) { index in
                Text(verbatim: notice.entries[index])
            }
            Text(verbatim: notice.correlationId.uuidString)
                .font(.system(size: AppStyles.General.Typography.textXs))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .font(.system(size: AppStyles.General.Typography.textSm))
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
