import AgentStudioCore
import AgentStudioSharedComponents

enum AgentApprovalControl: String {
    case dismissAllNotices = "dismiss-all-notices"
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
        Self.presentation(rawValue, action: actionSpec)
    }

    static func toolbarActionSpec(symbol: SystemSymbol = .bell) -> ActionSpec {
        ActionSpec(label: "Agent approvals", helpText: "Review agent approvals and notices", icon: .system(symbol))
    }

    static func requestPresentation(position: Int) -> PaneContextControlModel {
        presentation(
            "request.\(position)",
            action: ActionSpec(
                label: String(position), helpText: "Review request \(position)", icon: .system(.docText)),
            accessibilityLabel: "Request \(position)")
    }

    private static func presentation(
        _ actionId: String, action: ActionSpec, accessibilityLabel: String? = nil
    ) -> PaneContextControlModel {
        let identifier = "agent-approvals.\(actionId)"
        return PaneContextControlModel(
            identifier: identifier, label: action.label,
            icon: PaneContextPopoverControlProjection.icon(action.icon),
            tooltip: action.controlTooltipRenderValue(provenance: .localAction(rawValue: identifier)),
            accessibilityLabel: accessibilityLabel, accessibilityHelp: action.helpText)
    }

    private var actionSpec: ActionSpec {
        switch self {
        case .dismissAllNotices:
            ActionSpec(
                label: "Dismiss all notices", helpText: "Clear recent agent action notices", icon: .system(.trash))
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
