import AgentStudioInfrastructure
import SwiftUI

/// Compact alternatives use app outlines; primary commit actions use the app accent fill.
package struct PopoverFormButtonStyle: ButtonStyle {
    package enum Role { case alternative, commit }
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
                        if role == .alternative || !isEnabled {
                            RoundedRectangle(cornerRadius: AppStyles.Components.PaneContext.formControlCornerRadius)
                                .stroke(borderColor)
                        }
                    }
            }
            .opacity(role == .commit || isEnabled ? 1 : AppStyles.General.Foreground.dim)
            .contentShape(Rectangle())
    }

    private var foregroundColor: Color {
        switch role {
        case .commit:
            isEnabled
                ? AppStyles.General.Accent.committingControlForeground
                : Color.primary.opacity(AppStyles.General.Foreground.dim)
        case .alternative: Color.primary
        }
    }

    private var borderColor: Color {
        isSelected
            ? AppStyles.General.Accent.primaryColor
            : Color.white.opacity(AppStyles.Components.PaneContext.formActionStrokeOpacity)
    }

    private func fill(isPressed: Bool) -> Color {
        if role == .commit {
            return isEnabled
                ? AppStyles.General.Accent.committingControlFill
                : Color.white.opacity(AppStyles.General.Fill.muted)
        }
        if isPressed { return Color.white.opacity(AppStyles.General.Fill.pressed) }
        if isSelected { return AppStyles.General.Accent.primaryColor.opacity(AppStyles.General.Fill.selected) }
        return isHighlighted ? Color.white.opacity(AppStyles.General.Fill.hover) : .clear
    }
}
