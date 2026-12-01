import AgentStudioInfrastructure
import SwiftUI

/// Displays a prepared shell preview. Syntax classification belongs to the producer.
package struct PaneContextCodeBlock: View {
    private let code: AttributedString
    private let lineLimit: Int?

    package init(code: AttributedString, lineLimit: Int? = nil) {
        self.code = code
        self.lineLimit = lineLimit
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
            Text("sh")
                .font(.system(size: AppStyles.General.Typography.textXs, design: .monospaced))
                .foregroundStyle(.white.opacity(AppStyles.General.Stroke.muted))
            if let lineLimit {
                codeText.lineLimit(lineLimit).truncationMode(.tail)
            } else {
                codeText.fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(AppStyles.General.Spacing.loose)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let surface = RoundedRectangle(cornerRadius: AppStyles.General.CornerRadius.panel)
            surface.fill(Color(white: 0.12))
                .overlay { surface.strokeBorder(Color.white.opacity(AppStyles.General.Stroke.muted)) }
        }
    }

    private var codeText: some View {
        Text(code).font(.system(size: AppStyles.General.Typography.textSm, design: .monospaced))
            .lineSpacing(AppStyles.Components.PaneContext.monospacedLineSpacing)
    }
}
