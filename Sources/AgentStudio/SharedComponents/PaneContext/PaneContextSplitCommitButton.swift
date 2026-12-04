import AgentStudioInfrastructure
import SwiftUI

package struct PaneContextSplitCommitChoice<ID: Hashable & Sendable>: Identifiable, Equatable, Sendable {
    package let id: ID
    package let label: String
    package let isSelected: Bool

    package init(id: ID, label: String, isSelected: Bool) {
        self.id = id
        self.label = label
        self.isSelected = isSelected
    }
}

/// Accent-filled split commit button: primary tap triggers the remembered default action while
/// the trailing chevron menu picks an alternative option (and updates the default at the caller).
package struct PaneContextSplitCommitButton<ID: Hashable & Sendable>: View {
    private let control: PaneContextControlModel
    private let scope: String?
    private let octiconLoader: OcticonLoader
    private let choices: [PaneContextSplitCommitChoice<ID>]
    private let onPrimary: @MainActor () -> Void
    private let onSelectChoice: @MainActor (ID) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var isPrimaryHovered = false
    @State private var isMenuHovered = false

    package init(
        _ control: PaneContextControlModel,
        scope: String? = nil,
        octiconLoader: OcticonLoader,
        choices: [PaneContextSplitCommitChoice<ID>],
        onPrimary: @escaping @MainActor () -> Void,
        onSelectChoice: @escaping @MainActor (ID) -> Void
    ) {
        self.control = control
        self.scope = scope
        self.octiconLoader = octiconLoader
        self.choices = choices
        self.onPrimary = onPrimary
        self.onSelectChoice = onSelectChoice
    }

    package var body: some View {
        let radius = AppStyles.Components.PaneContext.formControlCornerRadius
        let foreground = AppStyles.General.Accent.committingControlForeground
        HStack(spacing: 0) {
            Button(action: onPrimary) {
                HStack(spacing: AppStyles.General.Spacing.tight) {
                    controlIcon.accessibilityHidden(true)
                    Text(control.label)
                }
                .font(.system(size: AppStyles.General.Typography.textSm, weight: .medium))
                .foregroundStyle(foreground)
                .padding(.leading, AppStyles.Components.PaneContext.formActionHorizontalPadding)
                .padding(.trailing, AppStyles.General.Spacing.loose)
                .padding(.vertical, AppStyles.Components.PaneContext.formActionVerticalPadding)
                .frame(minHeight: AppStyles.General.Button.compact)
                .background(isPrimaryHovered ? Color.white.opacity(AppStyles.General.Fill.hover) : .clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .controlHelp(control.tooltip)
            .onHover { isPrimaryHovered = $0 }
            .accessibilityHidden(true)
            .background {
                AccessibilityPressBridge(
                    identifier: control.identifier(in: scope), label: control.accessibilityLabel,
                    isEnabled: isEnabled, isSelected: false, help: control.accessibilityHelp, action: onPrimary)
            }

            Rectangle()
                .fill(foreground.opacity(0.24))
                .frame(width: 1)
                .padding(.vertical, AppStyles.General.Spacing.tight)

            Menu {
                ForEach(choices) { choice in
                    Button {
                        onSelectChoice(choice.id)
                    } label: {
                        if choice.isSelected {
                            Label(choice.label, systemImage: "checkmark")
                        } else {
                            Text(choice.label)
                        }
                    }
                }
            } label: {
                Color.clear
                    .frame(
                        width: AppStyles.General.Button.compact,
                        height: AppStyles.General.Button.compact
                    )
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .background(isMenuHovered ? Color.white.opacity(AppStyles.General.Fill.hover) : .clear)
            .overlay {
                Image(systemName: "chevron.down")
                    .font(.system(size: AppStyles.General.Typography.textXxs, weight: .semibold))
                    .foregroundStyle(foreground)
                    .allowsHitTesting(false)
            }
            .onHover { isMenuHovered = $0 }
            .accessibilityIdentifier(control.identifier(in: scope) + ".menu")
        }
        .fixedSize(horizontal: true, vertical: true)
        .background(AppStyles.General.Accent.committingControlFill)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .opacity(isEnabled ? 1 : AppStyles.General.Foreground.dim)
    }

    @ViewBuilder private var controlIcon: some View {
        switch control.icon {
        case .system(let symbol): Image(systemName: symbol)
        case .octicon(let symbol):
            OcticonImage(name: symbol, size: AppStyles.General.Icon.compact, loader: octiconLoader)
        }
    }
}
