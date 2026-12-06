import AgentStudioInfrastructure
import SwiftUI

/// Compact semantic outcome paint used by Messages and Approvals.
package struct PaneContextOutcomeBadge: View {
    private let label: String
    private let foreground: Color
    private let accessibilityIdentifier: String?

    package init(_ label: String, style: SidebarChip.Style, accessibilityIdentifier: String? = nil) {
        self.label = label
        foreground = style.foreground
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    package init(_ label: String, tone: PaneContextChipTone, scope: String? = nil) {
        self.label = label
        foreground = tone.foregroundColor
        accessibilityIdentifier = scope.map { "pane-context.message-badge." + $0 }
    }

    package var body: some View {
        Text(label)
            .font(.system(size: AppStyles.General.Typography.textXs, weight: .medium))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, AppStyles.General.Spacing.standard)
            .padding(.vertical, AppStyles.General.Spacing.tight / 2)
            .background {
                Capsule().fill(Color.white.opacity(AppStyles.General.Fill.muted))
            }
            .background {
                if let accessibilityIdentifier {
                    AccessibilityLabelBridge(
                        identifier: accessibilityIdentifier, label: label, role: .staticText)
                }
            }
    }
}
