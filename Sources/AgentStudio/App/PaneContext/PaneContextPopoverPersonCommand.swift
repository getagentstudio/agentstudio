import AgentStudioCore
import AgentStudioSharedComponents
import Foundation

enum PaneContextPopoverPersonIntent: Sendable {
    case answer(PaneContextMessageKey, AskFormDraft)
    case dismiss(PaneContextMessageKey)
    case runAction(PaneContextMessageKey, MessageActionModel)
    case dismissAllNotices
    case clearResolved(PaneContextMessageKey?)

    nonisolated var messageKey: PaneContextMessageKey? {
        switch self {
        case .answer(let key, _), .dismiss(let key), .runAction(let key, _): key
        case .dismissAllNotices: nil
        case .clearResolved(let key): key
        }
    }
}

struct PaneContextPopoverPersonCompletion: Sendable, Equatable {
    enum Refusal: Sendable, Equatable {
        case answerInMessages, dismissNotAvailable, actionNotAvailable, clearResolvedNotAvailable
        case requestNotCurrent, openingRetired
    }
    enum Resolution: Sendable, Equatable {
        case answer(AnswerAskResult)
        case dismiss(DismissResult)
        case action(MessageActionResult)
        case dismissAll(DismissAllNoticesResult)
        case clearResolved(ClearResolvedMessagesResult)
        case refused(Refusal)
    }
    enum Presentation: Sendable, Equatable {
        case keepPopover, dismissPopover, openingRetired
    }
    let id: UUID
    let resolution: Resolution
    let presentation: Presentation
}
