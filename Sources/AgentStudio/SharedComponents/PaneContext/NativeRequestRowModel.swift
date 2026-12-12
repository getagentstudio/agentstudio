import Foundation

package struct NativeRequestRowModel: Equatable, Identifiable, Sendable {
    package let id: UUID
    package let provider: String
    package let conversation: String
    package let body: String
    package let form: AskFormModel
    package let submit: PaneContextControlModel
    package let chooseOption: PaneContextControlModel
    package let requiredField: PaneContextControlModel
    package let waitingLabel: String?
    package let paneId: UUID?

    package init(
        id: UUID, provider: String, conversation: String, body: String, form: AskFormModel,
        submit: PaneContextControlModel, chooseOption: PaneContextControlModel,
        requiredField: PaneContextControlModel, waitingLabel: String?, paneId: UUID? = nil
    ) {
        self.id = id
        self.provider = provider
        self.conversation = conversation
        self.body = body
        self.form = form
        self.submit = submit
        self.chooseOption = chooseOption
        self.requiredField = requiredField
        self.waitingLabel = waitingLabel
        self.paneId = paneId
    }

    package func unavailable() -> Self {
        .init(
            id: id, provider: provider, conversation: conversation, body: body, form: form,
            submit: submit, chooseOption: chooseOption, requiredField: requiredField,
            waitingLabel: "Unavailable. Use the agent's native interface.")
    }
}
