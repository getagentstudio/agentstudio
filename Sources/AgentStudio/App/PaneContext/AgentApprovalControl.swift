import AgentStudioCore
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents

enum AgentApprovalControl: String {
    case dismissAllNotices = "dismiss-all-notices"
    case dismissRequest = "dismiss-request"
    case showDetails = "show-details"
    case hideDetails = "hide-details"
    case closeDetails = "close-details"
    case toPane = "to-pane"
    case toCallerPane = "to-caller-pane"
    case copySessionId = "copy-session-id"
    case pendingGlyph = "pending-glyph"
    case grantGlyph = "grant-glyph"
    case resolvedApprovedGlyph = "resolved-approved-glyph"
    case resolvedDeniedGlyph = "resolved-denied-glyph"
    case resolvedNeutralGlyph = "resolved-neutral-glyph"
    case approveOnce = "approve-once"
    case allowForWindow = "allow-for-window"
    case chooseApprovalDuration = "choose-duration"
    case deny
    case denialReason = "denial-reason"
    case grantScope = "grant-scope"
    case workspace
    case allWorkspaces = "all-workspaces"
    case revoke

    var presentation: PaneContextControlModel {
        if self == .toPane {
            return PaneContextPopoverControlProjection.compactControl(
                .goToMessagePane, identifier: "agent-approvals.\(rawValue)")
        }
        return Self.presentation(rawValue, action: actionSpec)
    }

    static func toolbarActionSpec() -> ActionSpec {
        ActionSpec(label: "Approvals", helpText: "Review approvals and active grants", icon: .system(.checkmarkShield))
    }

    static func review(
        scope: String, selectedWindow: IPCActionTimedGrantPolicy.WindowOption = IPCActionTimedGrantPolicy.defaultWindow
    ) -> AskFormModel.TimedApprovalReview {
        AskFormModel.TimedApprovalReview(
            scope: scope,
            approveOnce: Self.approveOnce.presentation,
            allowForWindow: allowForWindowPresentation(for: selectedWindow),
            durationMenu: Self.chooseApprovalDuration.presentation,
            selectedDurationSeconds: selectedWindow.durationSeconds,
            windowChoices: IPCActionTimedGrantPolicy.WindowOption.allCases.map { option in
                .init(
                    durationSeconds: option.durationSeconds,
                    label: option.buttonLabel,
                    isSelected: option == selectedWindow)
            },
            deny: Self.deny.presentation,
            reason: Self.denialReason.presentation)
    }

    static func allowForWindowPresentation(for window: IPCActionTimedGrantPolicy.WindowOption)
        -> PaneContextControlModel
    {
        presentation(
            Self.allowForWindow.rawValue,
            action: ActionSpec(
                label: window.buttonLabel,
                helpText: "Allow this agent session for \(window.durationPhrase) within the selected scope",
                icon: .system(.clock)))
    }

    static func grantScopePresentation(for window: IPCActionTimedGrantPolicy.WindowOption) -> PaneContextControlModel {
        presentation(
            Self.grantScope.rawValue,
            action: ActionSpec(
                label: window.shortLabel,
                helpText: "Choose where the \(window.durationPhrase) grant applies",
                icon: .system(.clock)))
    }

    static func toolbarPresentation() -> PaneContextControlModel {
        presentation("toolbar", action: toolbarActionSpec())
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
                label: "Clear resolved", helpText: "Clear resolved approval notices", icon: .system(.trash))
        case .dismissRequest:
            ActionSpec(label: "Dismiss request", helpText: "Cancel this approval request", icon: .system(.xmarkCircle))
        case .showDetails:
            ActionSpec(label: "Show details", helpText: "Read the full request", icon: .system(.docText))
        case .hideDetails:
            ActionSpec(label: "Hide details", helpText: "Close the reading pane", icon: .system(.docText))
        case .closeDetails:
            ActionSpec(label: "Close details", helpText: "Close the reading pane", icon: .system(.xmarkCircle))
        case .toPane:
            LocalActionSpec.goToMessagePane.actionSpec
        case .toCallerPane:
            ActionSpec(label: "To caller", helpText: "Focus the pane that sent this request", icon: .system(.terminal))
        case .copySessionId:
            ActionSpec(label: "Copy", helpText: "Copy caller session ID", icon: .system(.documentOnDocument))
        case .pendingGlyph:
            ActionSpec(label: "Pending approval", helpText: "Approval needed", icon: .system(.checkmarkShield))
        case .grantGlyph:
            ActionSpec(label: "Active grant", helpText: "Temporary access", icon: .system(.checkmarkShieldFill))
        case .resolvedApprovedGlyph:
            ActionSpec(label: "Approved", helpText: "Approved and completed", icon: .system(.checkmarkCircle))
        case .resolvedDeniedGlyph:
            ActionSpec(label: "Denied", helpText: "Denied or failed", icon: .system(.xmarkCircleFill))
        case .resolvedNeutralGlyph:
            ActionSpec(label: "Resolved", helpText: "Cancelled or revoked", icon: .system(.minusCircle))
        case .approveOnce:
            ActionSpec(
                label: "Approve once", helpText: "Allow only the actions on this card", icon: .system(.checkmark))
        case .allowForWindow:
            ActionSpec(
                label: "Approve 5 min", helpText: "Allow this agent session to act within the selected scope",
                icon: .system(.clock))
        case .chooseApprovalDuration:
            ActionSpec(
                label: "Choose approval duration", helpText: "Choose a timed approval duration",
                icon: .system(.chevronDown))
        case .deny:
            ActionSpec(label: "Deny", helpText: "Deny this approval request", icon: .system(.xmark))
        case .denialReason:
            ActionSpec(label: "Reason (optional)", helpText: "Explain the denial", icon: .system(.docText))
        case .grantScope:
            ActionSpec(label: "5m", helpText: "Choose where the 5-minute grant applies", icon: .system(.clock))
        case .workspace:
            ActionSpec(
                label: "Workspace", helpText: "Keep the timed grant in the target workspace", icon: .system(.folder))
        case .allWorkspaces:
            ActionSpec(label: "All", helpText: "Apply the timed grant across workspaces", icon: .system(.globe))
        case .revoke:
            ActionSpec(label: "Revoke", helpText: "End this timed grant", icon: .system(.xmarkCircle))
        }
    }
}
