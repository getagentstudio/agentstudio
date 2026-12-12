import AgentStudioInfrastructure
import SwiftUI

/// The same answer form can be hosted globally or beside a verified pane without inventing a pane identity.
package struct NativeRequestFormSection: View {
    private let request: NativeRequestRowModel
    @Binding private var draft: AskFormDraft
    private let onSubmit: @MainActor (AskFormDraft) -> Void

    package init(
        request: NativeRequestRowModel, draft: Binding<AskFormDraft>,
        onSubmit: @escaping @MainActor (AskFormDraft) -> Void
    ) {
        self.request = request
        self._draft = draft
        self.onSubmit = onSubmit
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
            HStack(spacing: AppStyles.General.Spacing.standard) {
                Text(request.provider)
                    .font(.system(size: AppStyles.General.Typography.textBase, weight: .semibold))
                Text(request.conversation)
                    .font(.system(size: AppStyles.General.Typography.textXs))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(request.body)
                .font(.system(size: AppStyles.General.Typography.textSm))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let waiting = request.waitingLabel {
                Text(waiting)
                    .font(.system(size: AppStyles.General.Typography.textXs))
                    .foregroundStyle(.secondary)
            } else {
                AskAnswerForm(
                    form: request.form, draft: $draft, submitControl: request.submit,
                    scope: request.id.uuidString, layout: .messages,
                    choicePrompt: request.chooseOption, requiredField: request.requiredField,
                    onSubmit: onSubmit)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("native-request.\(request.id.uuidString)")
    }
}
