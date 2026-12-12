import AgentStudioInfrastructure
import Foundation

/// Input admission for native requests. Form rules are the ordinary ask rules, through the shared form helper.
enum PaneContextNativeRequestAdmission {
    static func refusal(_ draft: NativeRequestDraft) -> NativeRequestRefusal? {
        if let refusal = providerRefusal(draft.key.provider) { return refusal }
        if draft.body.utf8.count > AppPolicies.PaneContext.maximumBodyBytes { return .tooLarge(.body) }
        switch PaneContextAdmission.formRefusal(draft.form) {
        case nil: return nil
        case .tooLarge(let field): return .tooLarge(field)
        case .some: return .invalidInput
        }
    }

    static func providerRefusal(_ provider: String) -> NativeRequestRefusal? {
        provider.isEmpty ? .invalidInput : nil
    }

    /// Same answer rules as ordinary asks.
    static func answerRefusal(_ value: AskAnswerValue, form: AskForm) -> NativeRequestRefusal? {
        PaneContextAdmission.answerInvalidity(value, form: form).map { .invalidAnswer($0) }
    }
}
