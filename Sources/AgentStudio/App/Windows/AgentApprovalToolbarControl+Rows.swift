import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioSharedComponents
import SwiftUI

extension AgentApprovalToolbarControl {
    func grantRow(_ grant: ApprovalsPopoverModel.Grant, isSelected: Bool) -> some View {
        rowSurface(isSelected: isSelected, selection: .grant(grant.id)) {
            PaneContextCardLayout {
                PaneContextRowGlyph(
                    icon: AgentApprovalControl.grantGlyph.presentation.icon, style: .success,
                    octiconLoader: octiconLoader)
            } title: {
                rowTitle(grant.displayTitle, scope: grant.id.uuidString)
            } trailing: {
                PaneContextActionButton(
                    AgentApprovalControl.revoke.presentation,
                    role: .iconAlternative(iconTint: AppStyles.Shell.Sidebar.chipDangerColor, octiconLoader),
                    scope: grant.id.uuidString
                ) { actions.revokeGrant(grant.id) }
            } content: {
                VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                    HStack(alignment: .top, spacing: AppStyles.General.Spacing.loose) {
                        metadataItem(MetadataSymbol.agent, grant.callerAgent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let remaining = labels.remaining[grant.id] {
                            metadataItem(MetadataSymbol.age, remaining + " left")
                                .fontWeight(.medium)
                                .foregroundStyle(SidebarChip.Style.success.foreground)
                                .monospacedDigit()
                                .fixedSize()
                        }
                    }
                    .font(.system(size: AppStyles.General.Typography.textXs))
                    .foregroundStyle(.secondary)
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

    func resolvedRow(_ item: ApprovalsPopoverModel.ResolvedItem, isSelected: Bool) -> some View {
        let glyph = resolvedGlyph(for: item.outcome)
        return rowSurface(isSelected: isSelected, selection: .resolved(item.id)) {
            PaneContextCardLayout {
                PaneContextRowGlyph(
                    icon: glyph.control.presentation.icon, style: glyph.style, octiconLoader: octiconLoader)
            } title: {
                rowTitle(item.title, scope: item.id.uuidString)
            } trailing: {
                PaneContextOutcomeBadge(
                    item.outcomeBadge, style: glyph.style,
                    accessibilityIdentifier: "agent-approvals.outcome-badge." + item.id.uuidString)
            } content: {
                HStack(alignment: .top, spacing: AppStyles.General.Spacing.loose) {
                    if let path = item.targetPath {
                        metadataLine { worktreePath(path) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer(minLength: 0)
                    }
                    if let resolvedAge = labels.compactAges[item.id] {
                        metadataItem(MetadataSymbol.age, resolvedAge)
                            .font(.system(size: AppStyles.General.Typography.textXs))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
            }
            .font(.system(size: AppStyles.General.Typography.textSm))
        }
    }
}
