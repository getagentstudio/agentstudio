import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import Foundation
import SwiftUI

struct AgentApprovalToolbarActions {
    let submitDecision: @MainActor (UUID, IPCApprovalDecision) -> Void
    let revokeGrant: @MainActor (UUID) -> Void
    let dismissAllNotices: @MainActor () -> Void
}

struct AgentApprovalToolbarControl: View {
    let presentation: AgentApprovalPresentationAtom
    let actions: AgentApprovalToolbarActions
    @State private var isPopoverPresented = false
    @State private var isHovered = false

    var body: some View {
        let snapshot = presentation.snapshot
        let pendingCount = snapshot.pendingApprovals.count
        let symbol: SystemSymbol = pendingCount > 0 ? .bellBadge : .bell
        let spec = AgentApprovalControl.toolbarActionSpec(symbol: symbol)
        let identifier = MainToolbarControl.agentApprovals.rawValue
        let tooltip = spec.controlTooltipRenderValue(provenance: .localAction(rawValue: identifier))
        let isSelected = isPopoverPresented || !snapshot.activeGrants.isEmpty
        let badgeText = pendingCount > 0 ? String(pendingCount) : nil

        Button(action: togglePopover) {
            ChromeToolbarButtonLabel(
                symbolName: symbol.rawValue,
                isSelected: isSelected, isHovered: isHovered, badgeText: badgeText, showsBackground: true)
        }
        .buttonStyle(.plain)
        .controlHelp(tooltip)
        .onHover { isHovered = $0 }
        .accessibilityHidden(true)
        .background {
            AccessibilityPressBridge(
                identifier: identifier, label: spec.label, value: badgeText.map { "\($0) pending" },
                isSelected: isSelected, help: spec.helpText, action: togglePopover)
        }
        .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
            AgentApprovalsPopover(presentation: presentation, actions: actions)
        }
    }

    private func togglePopover() {
        isPopoverPresented.toggle()
    }
}
