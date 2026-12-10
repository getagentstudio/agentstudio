import AgentStudioInfrastructure
import SwiftUI

/// Aligns card chrome to the first title line while giving the content its own full-width column.
package struct PaneContextCardLayout<Glyph: View, Title: View, Trailing: View, Content: View>: View {
    private let glyph: Glyph
    private let title: Title
    private let trailing: Trailing
    private let content: Content

    package init(
        @ViewBuilder glyph: () -> Glyph,
        @ViewBuilder title: () -> Title,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.glyph = glyph()
        self.title = title()
        self.trailing = trailing()
        self.content = content()
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
            HStack(alignment: .top, spacing: AppStyles.General.Spacing.loose) {
                glyph.frame(height: AppStyles.Components.PaneContext.cardTitleLineHeight)
                title
                    .padding(.top, AppStyles.Components.PaneContext.cardTitleTopInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                trailing.frame(height: AppStyles.Components.PaneContext.cardTitleLineHeight)
            }
            content
                .padding(
                    .leading, AppStyles.Components.PaneContext.messageGlyphBoxSize + AppStyles.General.Spacing.loose
                )
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
