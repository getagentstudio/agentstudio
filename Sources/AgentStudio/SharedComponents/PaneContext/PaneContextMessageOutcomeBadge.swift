/// The badge depends only on typed message state and receipt; subtitles and answers are prose.
struct PaneContextMessageOutcomeBadge: Sendable, Equatable {
    let text: String
    let tone: PaneContextChipTone

    static func project(_ shape: MessageShapeModel) -> Self? {
        switch shape {
        case .notice(let state):
            switch state {
            case .unread, .dismissed: nil
            case .read: .init(text: "Read", tone: .neutral)
            case .withdrawn: .init(text: "Withdrawn", tone: .accent)
            }
        case .ask(let reason, _, _, let state):
            switch state {
            case .open: openAsk(reason)
            case .answered(_, let value, let receipt): answered(value, receipt: receipt)
            case .handedBack: .init(text: "Handed back", tone: .neutral)
            case .dismissed: .init(text: "Dismissed", tone: .neutral)
            case .expired: .init(text: "Expired", tone: .warning)
            case .withdrawn: .init(text: "Withdrawn", tone: .accent)
            case .stale: .init(text: "Stale", tone: .neutral)
            }
        }
    }

    private static func openAsk(_ reason: AskReasonModel) -> Self {
        switch reason {
        case .approval: .init(text: "Approval", tone: .warning)
        case .question: .init(text: "Question", tone: .warning)
        case .blocked: .init(text: "Blocked", tone: .warning)
        }
    }

    private static func answered(_ value: AskAnswerModel, receipt: AnswerReceiptModel) -> Self {
        switch receipt {
        case .notYetConfirmed: .init(text: "Answer sent", tone: .warning)
        case .unconfirmed: .init(text: "Unconfirmed", tone: .warning)
        case .confirmed:
            switch value {
            case .decision(let decision, _):
                switch decision {
                case .approve: .init(text: "Approved", tone: .success)
                case .deny: .init(text: "Denied", tone: .danger)
                }
            case .choices, .text, .form: .init(text: "Answered", tone: .success)
            }
        }
    }
}
