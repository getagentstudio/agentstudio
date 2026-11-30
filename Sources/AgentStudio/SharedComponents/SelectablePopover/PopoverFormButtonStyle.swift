import AgentStudioInfrastructure
import SwiftUI

/// Compact alternatives use app outlines; primary commit actions use the app accent fill.
package struct PopoverFormButtonStyle: ButtonStyle {
    package enum Role { case alternative, commit, destructive }
    private let role: Role
    private let isHighlighted: Bool
    private let isSelected: Bool
    @Environment(\.isEnabled) private var isEnabled

    package init(role: Role, isHighlighted: Bool = false, isSelected: Bool = false) {
        self.role = role
        self.isHighlighted = isHighlighted
        self.isSelected = isSelected
    }

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: AppStyles.General.Typography.textSm, weight: role == .commit ? .medium : .regular))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, AppStyles.Components.PaneContext.formActionHorizontalPadding)
            .padding(.vertical, AppStyles.Components.PaneContext.formActionVerticalPadding)
            .frame(minHeight: AppStyles.General.Button.compact)
            .background {
                RoundedRectangle(cornerRadius: AppStyles.Components.PaneContext.formControlCornerRadius)
                    .fill(fill(isPressed: configuration.isPressed))
                    .overlay {
                        if role == .alternative || role == .destructive {
                            RoundedRectangle(cornerRadius: AppStyles.Components.PaneContext.formControlCornerRadius)
                                .stroke(borderColor)
                        }
                    }
            }
            .opacity(isEnabled ? 1 : AppStyles.General.Foreground.dim)
            .contentShape(Rectangle())
    }

    private var foregroundColor: Color {
        switch role {
        case .commit: AppStyles.General.Accent.committingControlForeground
        case .alternative: Color.primary
        case .destructive: AppStyles.Shell.Sidebar.chipDangerColor
        }
    }

    private var borderColor: Color {
        if role == .destructive {
            return AppStyles.Shell.Sidebar.chipDangerColor.opacity(0.45)
        }
        return isSelected
            ? AppStyles.General.Accent.primaryColor
            : Color.white.opacity(AppStyles.Components.PaneContext.formActionStrokeOpacity)
    }

    private func fill(isPressed: Bool) -> Color {
        if role == .commit { return AppStyles.General.Accent.primaryColor }
        if role == .destructive {
            if isPressed { return AppStyles.Shell.Sidebar.chipDangerColor.opacity(0.22) }
            return isHighlighted
                ? AppStyles.Shell.Sidebar.chipDangerColor.opacity(0.14)
                : AppStyles.Shell.Sidebar.chipDangerColor.opacity(0.08)
        }
        if isPressed { return Color.white.opacity(AppStyles.General.Fill.pressed) }
        if isSelected { return AppStyles.General.Accent.primaryColor.opacity(AppStyles.General.Fill.selected) }
        return isHighlighted ? Color.white.opacity(AppStyles.General.Fill.hover) : .clear
    }
}
