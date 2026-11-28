import AgentStudioCore
import AgentStudioSharedComponents

enum SidebarApprovalControl: String {
    case attention
    case notices
    case request
    case approveOnce = "approve-once"
    case allowForWindow = "allow-for-window"
    case deny
    case denialReason = "denial-reason"
    case grantScope = "grant-scope"
    case workspace
    case allWorkspaces = "all-workspaces"
    case revoke

    static func scopeLabel(_ scope: SidebarApprovalScope) -> String {
        switch scope {
        case .workspace: Self.workspace.actionSpec.label
        case .app: Self.allWorkspaces.actionSpec.label
        }
    }

    var presentation: PaneContextControlModel {
        let action = actionSpec
        return PaneContextControlModel(
            identifier: "sidebar-approval.\(rawValue)", label: action.label,
            icon: PaneContextPopoverControlProjection.icon(action.icon),
            tooltip: action.controlTooltipRenderValue(provenance: .localAction(rawValue: rawValue)),
            accessibilityHelp: action.helpText)
    }

    private var actionSpec: ActionSpec {
        switch self {
        case .attention:
            ActionSpec(label: "Needs you", helpText: "Review pending agent approvals", icon: .system(.bellBadge))
        case .notices:
            ActionSpec(label: "Completion Notices", helpText: "Review completed agent actions", icon: .system(.bell))
        case .request:
            ActionSpec(label: "Request", helpText: "Select a pending approval request", icon: .system(.docText))
        case .approveOnce:
            ActionSpec(
                label: "Approve once", helpText: "Allow only the actions on this card", icon: .system(.checkmark))
        case .allowForWindow:
            ActionSpec(
                label: "Allow for 5 minutes", helpText: "Allow this agent session to act within the selected scope",
                icon: .system(.clock))
        case .deny:
            ActionSpec(label: "Deny", helpText: "Deny this approval request", icon: .system(.xmark))
        case .denialReason:
            ActionSpec(label: "Reason for denial (optional)", helpText: "Explain the denial", icon: .system(.docText))
        case .grantScope:
            ActionSpec(label: "Grant scope", helpText: "Choose where the timed grant applies", icon: .system(.scope))
        case .workspace:
            ActionSpec(
                label: "Workspace", helpText: "Keep the timed grant in the target workspace", icon: .system(.folder))
        case .allWorkspaces:
            ActionSpec(
                label: "All workspaces", helpText: "Apply the timed grant across workspaces", icon: .system(.globe))
        case .revoke:
            ActionSpec(label: "Revoke", helpText: "End this timed grant", icon: .system(.xmarkCircle))
        }
    }
}
