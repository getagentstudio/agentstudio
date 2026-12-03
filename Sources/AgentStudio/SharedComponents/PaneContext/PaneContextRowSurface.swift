import AgentStudioInfrastructure
import SwiftUI

/// Uniform dark bordered row card shared by `MessagesPopover` and `AgentApprovalToolbarControl`.
/// Every row uses the same recessed card fill and hairline border; only `isSelected` adds the
/// curved full-height leading accent bar clipped cleanly to the card's rounded corners.
package struct PaneContextRowSurface<Content: View>: View {
    private let isSelected: Bool
    private let onSelect: (@MainActor () -> Void)?
    private let content: Content

    package init(
        isSelected: Bool = false,
        onSelect: (@MainActor () -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.content = content()
    }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppStyles.General.CornerRadius.panel)
        let card =
            content
            .padding(.horizontal, AppStyles.General.Spacing.loose)
            .padding(.vertical, AppStyles.General.Spacing.standard)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack(alignment: .leading) {
                    Color.black.opacity(AppStyles.Components.PaneContext.selectedApprovalRowFillOpacity)
                    if isSelected {
                        Rectangle()
                            .fill(AppStyles.General.Accent.primaryColor)
                            .frame(width: AppStyles.Components.PaneContext.selectedApprovalRowAccentWidth)
                    }
                }
                .clipShape(shape)
                .overlay {
                    shape.stroke(Color.white.opacity(AppStyles.General.Stroke.subtle))
                }
            }
        if let onSelect {
            card
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
        } else {
            card
        }
    }
}
