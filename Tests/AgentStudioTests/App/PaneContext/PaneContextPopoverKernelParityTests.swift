import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioSharedComponents
import Foundation
import Testing

@testable import AgentStudio

struct PaneContextPopoverKernelParityTests {
    struct Boundary: Sendable {
        let elapsed: TimeInterval
        let age: String
        let next: TimeInterval
    }
    static let boundaries: [Boundary] = [
        .init(elapsed: 0, age: "Now", next: 60),
        .init(elapsed: 60, age: "1 min ago", next: 120),
        .init(elapsed: 3599, age: "59 min ago", next: 3600),
        .init(elapsed: 3600, age: "1 hr ago", next: 7200),
        .init(elapsed: 86_400, age: "1 day ago", next: 172_800),
    ]

    @Test("S2 canonical complete shape and age-only output match the accepted display contract", arguments: boundaries)
    func completeValuesRemainIdentical(boundary: Boundary) async throws {
        let input = try Fixture()
        let initial = await PaneContextPopoverShaping.shape(
            input.detail, sourceTitles: [input.drawer: "Review"], counts: .zero,
            messagesTarget: .section(.info), now: input.date)
        #expect(initial == input.expected(messageAge: "Now", lineAge: "Now", target: .section(.info)))
        let synchronous = PaneContextPopoverShapingKernel.shape(
            input.detail, sourceTitles: [input.drawer: "Review"], counts: .zero,
            messagesTarget: .section(.info), now: input.date)
        #expect(synchronous == initial)
        let now = input.date.addingTimeInterval(boundary.elapsed)
        let messages = await PaneContextPopoverShaping.refresh(initial, content: .messages, now: now)
        #expect(messages.shape == input.expected(messageAge: boundary.age, lineAge: "Now", target: .section(.info)))
        #expect(messages.nextChange == input.date.addingTimeInterval(boundary.next))
        let synchronousMessages = PaneContextPopoverShapingKernel.refresh(initial, content: .messages, now: now)
        #expect(
            synchronousMessages.shape
                == input.expected(messageAge: boundary.age, lineAge: "Now", target: .section(.info)))
        #expect(synchronousMessages.nextChange == input.date.addingTimeInterval(boundary.next))
        let line = await PaneContextPopoverShaping.refresh(initial, content: .agentLine, now: now)
        #expect(line.shape == input.expected(messageAge: "Now", lineAge: boundary.age, target: .section(.info)))
        #expect(line.nextChange == input.date.addingTimeInterval(boundary.next))
        let absentSection = await PaneContextPopoverShaping.shape(
            input.detail, sourceTitles: [input.drawer: "Review"], counts: .zero,
            messagesTarget: .section(.done), now: now)
        #expect(absentSection == input.expected(messageAge: boundary.age, lineAge: boundary.age, target: .top))
    }

    private struct Fixture {
        let owner = PaneId.generateUUIDv7()
        let drawer = PaneId.generateUUIDv7()
        let ownId = AgentMessageId.generateUUIDv7()
        let drawerId = AgentMessageId.generateUUIDv7()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let detail: PaneContextDetail

        init() throws {
            let own = AgentMessageDetail(
                id: ownId, sourcePaneId: owner, sender: .pane(owner), sentAt: date,
                sourceOccurredAt: nil, importance: .info, body: "Retained info", why: "Explanation",
                actions: [.goToPane(drawer)], shape: .notice(.read))
            let child = AgentMessageDetail(
                id: drawerId, sourcePaneId: drawer, sender: .pane(drawer), sentAt: date,
                sourceOccurredAt: date.addingTimeInterval(-1), importance: .failure, body: "Full\nfailure",
                why: nil, actions: [.openFile(path: "Sources/check.swift", line: 3)], shape: .notice(.unread))
            let session = SessionSummary(
                id: UUIDv7.generate(), provider: try .init("codex"), sessionRef: try .init("session"),
                bindingGeneration: UUIDv7.generate(), status: .needsYou(.question),
                providerPrompts: [.init(reason: .question, observedAt: date, summary: "Provider question")],
                omittedPromptCount: 2)
            detail = PaneContextPopoverShapingTests.detail(
                paneId: owner, messages: [own], drawers: [.init(sourcePaneId: drawer, messages: [child])],
                truncation: .init(
                    omitted: [.init(source: drawer, openAsks: 3, unreadNotices: 4, next: .init(rank: 1, position: 42))],
                    remainingLiveSources: 5, nextSourcesAfter: drawer),
                line: .init(
                    summary: "A full Agent Line", refs: [.goToPane(drawer)], writer: .pane(owner), updatedAt: date),
                scopedSessions: [
                    .init(sourcePaneId: owner, session: session), .init(sourcePaneId: drawer, session: nil),
                ])
        }

        func expected(messageAge: String, lineAge: String, target: PaneContextMessagesTarget) -> PaneContextPopoverShape
        {
            let info = MessageRowModel(
                id: ownId.uuid, sourcePaneId: owner.uuid, sourceLabel: nil, sender: .pane(owner.uuid), sentAt: date,
                sourceOccurredAt: nil, body: "Retained info", bodyFont: .proportional(pointSize: 12),
                why: "Explanation", importance: .info,
                shape: .notice(.read), actions: [.goToPane(drawer.uuid)], kind: .notice(.info),
                kindIcon: .system("info.circle"), age: .init(text: messageAge), isDimmed: true, settledLabel: nil,
                availability: .noticeActions)
            let failed = MessageRowModel(
                id: drawerId.uuid, sourcePaneId: drawer.uuid, sourceLabel: "Review", sender: .pane(drawer.uuid),
                sentAt: date, sourceOccurredAt: date.addingTimeInterval(-1), body: "Full\nfailure",
                bodyFont: .proportional(pointSize: 12), why: nil,
                importance: .failure, shape: .notice(.unread),
                actions: [.openFile(path: "Sources/check.swift", line: 3)],
                kind: .notice(.failure), kindIcon: .system("xmark"), age: .init(text: messageAge), isDimmed: false,
                settledLabel: nil, availability: .noticeActions)
            let prompt = ProviderPromptRowModel(
                sourcePaneId: owner.uuid, sourceLabel: nil, ordinal: 0, reasonText: "Needs you · question",
                observedAt: date, summary: "Provider question", kindIcon: .system("flag"), age: .init(text: messageAge))
            let groups: [MessagesGroupModel] = [
                .init(kind: .failed, items: [.message(failed)], omittedPromptCount: 0),
                .init(kind: .needsYou, items: [.providerPrompt(prompt)], omittedPromptCount: 2),
                .init(kind: .info, items: [.message(info)], omittedPromptCount: 0),
            ]
            let controls = PaneContextPopoverControlProjection.controls().filters
            let labels = ["All", "0", "0", "0", "0", "0"]
            let accessibilityLabels = ["All", "Needs you, 0", "Failed, 0", "Done, 0", "Info, 0", "Resolved, 0"]
            let chipKinds: [KindChipModel.Kind?] = [nil, .needsYou, .failure, .done, .info, nil]
            let icons: [PaneContextControlModel.Icon] = [
                .system("line.3.horizontal.decrease.circle"), .system("flag"), .system("xmark"),
                .system("checkmark"), .system("info.circle"), .system("clock"),
            ]
            // Literal include table: history has no rows in this fixture; the fifth bit is independent.
            let selections: [(control: Int, groups: [Int])] = [
                (0, []), (1, [1]), (2, [0]), (0, [0, 1]),
                (3, []), (0, [1]), (0, [0]), (0, [0, 1]),
                (4, [2]), (0, [1, 2]), (0, [0, 2]), (0, [0, 1, 2]),
                (0, [2]), (0, [1, 2]), (0, [0, 2]), (0, [0, 1, 2]),
                (5, []), (0, [1]), (0, [0]), (0, [0, 1]),
                (0, []), (0, [1]), (0, [0]), (0, [0, 1]),
                (0, [2]), (0, [1, 2]), (0, [0, 2]), (0, [0, 1, 2]),
                (0, [2]), (0, [1, 2]), (0, [0, 2]), (0, [0, 1, 2]),
            ]
            let filters = selections.enumerated().map { selection, expected in
                let control = PaneContextControlModel(
                    identifier: controls[expected.control].identifier, label: labels[expected.control],
                    icon: icons[expected.control],
                    tooltip: .init(text: accessibilityLabels[expected.control], shortcutDisplayText: nil),
                    accessibilityLabel: accessibilityLabels[expected.control],
                    accessibilityHelp: controls[expected.control].accessibilityHelp)
                let emptyAction: LocalActionSpec =
                    switch selection {
                    case 0: .paneMessageFilterNoneSelected
                    case 4: .paneMessageFilterEmpty(kinds: [.done])
                    case 16: .paneMessageFilterEmpty(kinds: [], includesResolved: true)
                    default: .paneMessageFilterEmpty(kinds: [.done], includesResolved: true)
                    }
                let status = PaneContextPopoverControlProjection.control(
                    emptyAction, identifier: "pane-context.filter-no-loaded")
                return MessagesFilterModel(
                    id: selection, control: control, groups: expected.groups.map { groups[$0] },
                    kind: chipKinds[expected.control], isEnabled: true,
                    noLoadedContent: expected.groups.isEmpty ? status : nil)
            }
            return .init(
                paneId: owner, revision: .init(1), agentTitle: "Agent",
                messages: .init(
                    groups: groups,
                    pages: [.init(sourcePaneId: drawer.uuid, rank: 1, position: 42, openAsks: 3, unreadNotices: 4)],
                    remainingLiveSources: 5, nextSourcesAfter: drawer.uuid, hasNotices: true, unreadCount: 0,
                    filters: filters),
                agentLine: .init(
                    summary: "A full Agent Line", refs: [.goToPane(drawer.uuid)], writer: .pane(owner.uuid),
                    updatedAt: date, age: .init(text: "[" + lineAge + "]")), messagesTarget: target)
        }
    }
}
