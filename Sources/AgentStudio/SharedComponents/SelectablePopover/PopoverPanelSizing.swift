import AgentStudioInfrastructure
import Foundation

/// A caller's sizing choice, resolved once from its presenting window at opening.
package enum PopoverPanelSizing: Sendable, Equatable {
    case contentSized(maximumHeight: CGFloat?)
    case windowFraction(CGFloat, minimumHeight: CGFloat, maximumHeight: CGFloat? = nil)

    package nonisolated func resolve(presentingWindowHeight: CGFloat) -> PopoverPanelHeight {
        switch self {
        case .contentSized(let maximumHeight):
            return .contentSized(maximumHeight: maximumHeight)
        case .windowFraction(let fraction, let minimumHeight, let maximumHeight):
            guard presentingWindowHeight > 0 else {
                return .fixed(maximumHeight ?? minimumHeight)
            }
            let target = max(minimumHeight, presentingWindowHeight * fraction)
            let capped = maximumHeight.map { min($0, target) } ?? target
            return .fixed(min(presentingWindowHeight, capped))
        }
    }

    package nonisolated static func resolvePrimaryWidth(
        presentingWindowWidth: CGFloat,
        screenVisibleWidth: CGFloat,
        idealWidth: CGFloat = AppStyles.Components.PaneContext.messagesPopoverIdealWidth,
        maximumWidth: CGFloat = AppStyles.Components.PaneContext.messagesPopoverMaximumWidth,
        widthRatio: CGFloat = AppStyles.Components.PaneContext.popoverPrimaryWidthRatio,
        screenInset: CGFloat = AppStyles.Components.PaneContext.popoverScreenInset
    ) -> CGFloat {
        let desired =
            presentingWindowWidth > 0
            ? min(maximumWidth, max(idealWidth, floor(presentingWindowWidth * widthRatio)))
            : idealWidth
        let available =
            screenVisibleWidth.isFinite ? max(0, screenVisibleWidth - 2 * screenInset) : .infinity
        return min(available, desired)
    }

    package nonisolated static func resolveDetailWidth(
        presentingWindowWidth: CGFloat,
        screenVisibleWidth: CGFloat,
        primaryWidth: CGFloat,
        fallbackWidth: CGFloat = AppStyles.Components.PaneContext.messageDetailsWidth,
        minimumWidth: CGFloat = AppStyles.Components.PaneContext.messageDetailsMinimumWidth,
        maximumWidth: CGFloat = AppStyles.Components.PaneContext.messageDetailsMaximumWidth,
        widthRatio: CGFloat = AppStyles.Components.PaneContext.popoverDetailWidthRatio,
        combinedWidthRatio: CGFloat = AppStyles.Components.PaneContext.popoverCombinedWidthRatio,
        screenInset: CGFloat = AppStyles.Components.PaneContext.popoverScreenInset
    ) -> CGFloat {
        let desired =
            presentingWindowWidth > 0
            ? min(maximumWidth, max(minimumWidth, floor(presentingWindowWidth * widthRatio)))
            : minimumWidth
        let screenBudget =
            screenVisibleWidth.isFinite
            ? max(0, screenVisibleWidth - 2 * screenInset - primaryWidth)
            : .infinity
        let windowBudget =
            presentingWindowWidth > 0
            ? max(0, floor(presentingWindowWidth * combinedWidthRatio) - primaryWidth)
            : .infinity
        let available = min(screenBudget, windowBudget)
        guard available.isFinite else { return desired }
        return min(desired, max(fallbackWidth, available))
    }
}

/// Immutable opening bounds; a fixed height scrolls content instead of growing with it.
package enum PopoverPanelHeight: Sendable, Equatable {
    case contentSized(maximumHeight: CGFloat?)
    case fixed(CGFloat)

    package nonisolated var maximumHeight: CGFloat? {
        switch self {
        case .contentSized(let maximumHeight): maximumHeight
        case .fixed(let height): height
        }
    }
}
