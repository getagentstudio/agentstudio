import AgentStudioInfrastructure
import AppKit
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
    private let menuControl: PaneContextControlModel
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
        menuControl: PaneContextControlModel,
        scope: String? = nil,
        octiconLoader: OcticonLoader,
        choices: [PaneContextSplitCommitChoice<ID>],
        onPrimary: @escaping @MainActor () -> Void,
        onSelectChoice: @escaping @MainActor (ID) -> Void
    ) {
        self.control = control
        self.menuControl = menuControl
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

            PaneContextSplitMenuButton(
                control: menuControl, identifier: control.identifier(in: scope) + ".menu",
                octiconLoader: octiconLoader, choices: choices, isEnabled: isEnabled,
                onSelectChoice: onSelectChoice
            )
            .frame(width: AppStyles.General.Button.compact, height: AppStyles.General.Button.compact)
            .background(isMenuHovered ? Color.white.opacity(AppStyles.General.Fill.hover) : .clear)
            .onHover { isMenuHovered = $0 }
            .controlHelp(menuControl.tooltip)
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

/// SwiftUI's borderless hidden-indicator Menu imposes an intrinsic hit region
/// smaller than the compact control token. The native button owns that full
/// region, its chevron, and the same menu used by mouse and accessibility.
private struct PaneContextSplitMenuButton<ID: Hashable & Sendable>: NSViewRepresentable {
    let control: PaneContextControlModel
    let identifier: String
    let octiconLoader: OcticonLoader
    let choices: [PaneContextSplitCommitChoice<ID>]
    let isEnabled: Bool
    let onSelectChoice: @MainActor (ID) -> Void

    func makeNSView(context _: Context) -> PaneContextSplitMenuButtonView {
        let button = PaneContextSplitMenuButtonView()
        button.configureAppearance()
        apply(button)
        return button
    }

    func updateNSView(_ button: PaneContextSplitMenuButtonView, context _: Context) {
        apply(button)
    }

    private func apply(_ button: PaneContextSplitMenuButtonView) {
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityLabel(control.accessibilityLabel)
        button.setAccessibilityHelp(control.accessibilityHelp)
        button.isEnabled = isEnabled
        button.image = menuImage
        button.choices = choices.map { choice in
            .init(title: choice.label, isSelected: choice.isSelected, perform: { onSelectChoice(choice.id) })
        }
    }

    private var menuImage: NSImage? {
        let image: NSImage?
        switch control.icon {
        case .system(let symbol):
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(
                    .init(pointSize: AppStyles.General.Typography.textXxs, weight: .semibold))
        case .octicon(let symbol):
            image = octiconLoader.image(named: symbol)?.copy() as? NSImage
        }
        image?.isTemplate = true
        return image
    }
}

@MainActor
package final class PaneContextSplitMenuButtonView: NSButton {
    fileprivate struct Choice {
        let title: String
        let isSelected: Bool
        let perform: @MainActor () -> Void
    }

    fileprivate var choices: [Choice] = []

    package override var intrinsicContentSize: NSSize {
        NSSize(width: AppStyles.General.Button.compact, height: AppStyles.General.Button.compact)
    }

    fileprivate func configureAppearance() {
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        contentTintColor = NSColor(AppStyles.General.Accent.committingControlForeground)
        setButtonType(.momentaryChange)
        setAccessibilityRole(.menuButton)
        target = self
        action = #selector(showChoices(_:))
    }

    /// The opened menu snapshots the visible options and their typed effects.
    /// A presentation update while tracking cannot rebind an existing item.
    package func makeChoiceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for choice in choices {
            let item = NSMenuItem(title: choice.title, action: #selector(selectChoice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice
            item.state = choice.isSelected ? .on : .off
            item.isEnabled = isEnabled
            menu.addItem(item)
        }
        return menu
    }

    @objc private func showChoices(_: NSButton) {
        guard isEnabled, window != nil else { return }
        let menu = makeChoiceMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: bounds.maxY), in: self)
    }

    @objc private func selectChoice(_ sender: NSMenuItem) {
        guard isEnabled, let choice = sender.representedObject as? Choice else { return }
        choice.perform()
    }

    package override func accessibilityPerformPress() -> Bool {
        guard isEnabled, window != nil else { return false }
        showChoices(self)
        return true
    }
}
