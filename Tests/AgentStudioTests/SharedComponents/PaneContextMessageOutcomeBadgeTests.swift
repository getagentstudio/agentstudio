import Foundation
import Testing

@testable import AgentStudioSharedComponents

struct PaneContextMessageOutcomeBadgeTests {
    struct NoticeCase: Sendable {
        let state: NoticeStateModel
        let expected: PaneContextMessageOutcomeBadge?
    }

    @Test(
        "Notice badges describe the notice's actual lifecycle",
        arguments: [
            NoticeCase(state: .unread, expected: nil),
            NoticeCase(state: .read, expected: .init(text: "Read", tone: .neutral)),
            NoticeCase(state: .withdrawn, expected: .init(text: "Withdrawn", tone: .accent)),
            NoticeCase(state: .dismissed, expected: nil),
        ])
    func noticeBadges(scenario: NoticeCase) {
        #expect(PaneContextMessageOutcomeBadge.project(.notice(scenario.state)) == scenario.expected)
    }

    struct ReasonCase: Sendable {
        let reason: AskReasonModel
        let text: String
    }

    @Test(
        "Open asks show their reason",
        arguments: [
            ReasonCase(reason: .approval, text: "Approval"),
            ReasonCase(reason: .question, text: "Question"),
            ReasonCase(reason: .blocked, text: "Blocked"),
        ])
    func openBadges(scenario: ReasonCase) {
        let form = scenario.reason == .approval ? Self.approvalForm : .freeText(placeholder: nil)
        let shape = MessageShapeModel.ask(reason: scenario.reason, form: form, waiting: .nonBlocking, state: .open)
        #expect(PaneContextMessageOutcomeBadge.project(shape) == .init(text: scenario.text, tone: .warning))
    }

    struct TerminalCase: Sendable {
        let state: AskStateModel
        let expected: PaneContextMessageOutcomeBadge
    }

    @Test(
        "Terminal asks retain distinct outcome badges",
        arguments: [
            TerminalCase(state: .handedBack, expected: .init(text: "Handed back", tone: .neutral)),
            TerminalCase(state: .dismissed, expected: .init(text: "Dismissed", tone: .neutral)),
            TerminalCase(state: .expired, expected: .init(text: "Expired", tone: .warning)),
            TerminalCase(state: .withdrawn, expected: .init(text: "Withdrawn", tone: .accent)),
            TerminalCase(state: .stale, expected: .init(text: "Stale", tone: .neutral)),
        ])
    func terminalBadges(scenario: TerminalCase) {
        let shape = MessageShapeModel.ask(
            reason: .question, form: .freeText(placeholder: nil), waiting: .nonBlocking, state: scenario.state)
        #expect(PaneContextMessageOutcomeBadge.project(shape) == scenario.expected)
    }

    struct AnswerCase: Sendable {
        let value: AskAnswerModel
        let confirmed: PaneContextMessageOutcomeBadge
        static let cases: [Self] = [
            .init(value: .decision(.approve, reason: "Denied"), confirmed: .init(text: "Approved", tone: .success)),
            .init(value: .decision(.deny, reason: "Approved"), confirmed: .init(text: "Denied", tone: .danger)),
            .init(value: .choices(["denied", "approved"]), confirmed: .init(text: "Answered", tone: .success)),
            .init(value: .text("Denied, approved, withdrawn"), confirmed: .init(text: "Answered", tone: .success)),
            .init(value: .form(["reason": .string("Denied")]), confirmed: .init(text: "Answered", tone: .success)),
        ]
    }

    @Test(
        "All answer forms distinguish sent, confirmed and unconfirmed receipts",
        arguments: AnswerCase.cases)
    func answerBadges(scenario: AnswerCase) {
        let reason: AskReasonModel
        let form: AskFormModel
        switch scenario.value {
        case .decision:
            reason = .approval
            form = Self.approvalForm
        case .choices(let ids):
            reason = .question
            form = .choice(
                options: ids.map { .init(id: $0, label: $0, control: Self.control($0)) }, presentation: .checkboxes)
        case .text:
            reason = .question
            form = .freeText(placeholder: nil)
        case .form:
            reason = .question
            form = .elicitation([
                .init(
                    name: "reason", title: "Reason", description: nil, required: true,
                    kind: .string(choices: nil, minLength: nil, maxLength: nil, format: nil))
            ])
        }
        func badge(_ receipt: AnswerReceiptModel) -> PaneContextMessageOutcomeBadge? {
            PaneContextMessageOutcomeBadge.project(
                .ask(
                    reason: reason, form: form, waiting: .nonBlocking,
                    state: .answered(by: .localUser, value: scenario.value, receipt: receipt)))
        }
        #expect(badge(.notYetConfirmed) == .init(text: "Answer sent", tone: .warning))
        #expect(badge(.confirmed(at: .distantPast)) == scenario.confirmed)
        #expect(badge(.unconfirmed) == .init(text: "Unconfirmed", tone: .warning))
    }

    private static var approvalForm: AskFormModel {
        .approval(approve: control("Approve"), deny: control("Deny"), reason: control("Reason"))
    }

    private static func control(_ label: String) -> PaneContextControlModel {
        .init(
            identifier: "proof." + label, label: label, icon: .system("checkmark"),
            tooltip: .init(text: label, shortcutDisplayText: nil))
    }
}
