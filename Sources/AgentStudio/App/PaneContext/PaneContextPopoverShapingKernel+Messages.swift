import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioRepoExplorer
import AgentStudioSharedComponents
import Foundation

/// Complete message grouping and formatting; callers choose its off-main execution boundary.
extension PaneContextPopoverShapingKernel {
    private struct TimedItem {
        let group: MessageGroupKind
        let item: MessagesListItemModel
        let timestamp: Date
        let sourceOrder: Int
        let ordinal: Int
    }

    nonisolated static func messages(
        detail: PaneContextDetail, counts: PaneMessageKindCounts, resolvedCount: Int,
        scopedSummaries: [PaneContextScopedSessionSummary],
        titles: [PaneId: String], now: Date
    ) -> (model: MessagesPopoverModel, nextChange: Date?) {
        let sourceOrder = Dictionary(
            uniqueKeysWithValues: scopedSummaries.enumerated().map { ($0.element.sourcePaneId, $0.offset) })
        let messages = detail.messages + detail.drawerMessages.flatMap(\.messages)
        var records: [TimedItem] = []
        var nextChange: Date?
        for (ordinal, message) in messages.enumerated() {
            guard let group = PaneContextPresentationRules.messageGroup(for: message) else { continue }
            let age = PaneContextPresentationRules.age(referenceDate: message.sentAt, now: now)
            nextChange = earliest(nextChange, age.nextChange)
            records.append(
                .init(
                    group: group,
                    item: .message(
                        row(
                            message, sourceLabel: label(message.sourcePaneId, owner: detail.paneId, titles: titles),
                            age: age.text)),
                    timestamp: message.sentAt,
                    sourceOrder: sourceOrder[message.sourcePaneId]
                        ?? (message.sourcePaneId == detail.paneId ? 0 : Int.max),
                    ordinal: ordinal))
        }
        var omitted = 0
        for source in scopedSummaries {
            guard let session = source.session else { continue }
            omitted += session.omittedPromptCount
            for (ordinal, prompt) in session.providerPrompts.enumerated() {
                let age = PaneContextPresentationRules.age(referenceDate: prompt.observedAt, now: now)
                nextChange = earliest(nextChange, age.nextChange)
                let reason = LocalActionSpec.paneSessionStatus(.needsYou(prompt.reason)).actionSpec.label
                let row = ProviderPromptRowModel(
                    sourcePaneId: source.sourcePaneId.uuid,
                    sourceLabel: label(source.sourcePaneId, owner: detail.paneId, titles: titles), ordinal: ordinal,
                    reasonText: reason, observedAt: prompt.observedAt, summary: prompt.summary,
                    kindIcon: PaneContextPopoverControlProjection.icon(
                        LocalActionSpec.showPaneMessageKind(.needsYou).actionSpec.icon), age: .init(text: age.text))
                records.append(
                    .init(
                        group: .needsYou, item: .providerPrompt(row), timestamp: prompt.observedAt,
                        sourceOrder: sourceOrder[source.sourcePaneId] ?? Int.max, ordinal: messages.count + ordinal))
            }
        }
        records.sort {
            if $0.timestamp != $1.timestamp { return $0.timestamp > $1.timestamp }
            if $0.sourceOrder != $1.sourceOrder { return $0.sourceOrder < $1.sourceOrder }
            return $0.ordinal < $1.ordinal
        }
        let groupKinds: [MessageGroupKind] = [.failed, .needsYou, .done, .info, .resolved]
        let groups = groupKinds.compactMap { kind -> MessagesGroupModel? in
            let items = records.filter { $0.group == kind }.map(\.item)
            let omittedCount = kind == .needsYou ? omitted : 0
            guard !items.isEmpty || omittedCount > 0 || (kind == .resolved && resolvedCount > 0) else { return nil }
            return .init(
                kind: groupKind(kind), items: items, omittedPromptCount: omittedCount,
                header: header(kind, counts: counts, resolvedCount: resolvedCount))
        }
        let pages =
            detail.truncation?.omitted.map {
                MessagePageCursorModel(
                    sourcePaneId: $0.source.uuid, rank: $0.next.rank, position: $0.next.position,
                    openAsks: $0.openAsks, unreadNotices: $0.unreadNotices)
            } ?? []
        var model = MessagesPopoverModel(
            groups: groups, pages: pages,
            remainingLiveSources: detail.truncation?.remainingLiveSources ?? 0,
            nextSourcesAfter: detail.truncation?.nextSourcesAfter?.uuid, hasNotices: detail.hasDismissibleNotices,
            unreadCount: counts.unread, resolvedCount: resolvedCount,
            filters: filters(groups, counts: counts, resolvedCount: resolvedCount))
        model.nativeRequests = NativeRequestUIProjection.rows(detail.nativeRequests)
        return (model, nextChange)
    }

    nonisolated static func refreshMessages(_ model: MessagesPopoverModel, now: Date)
        -> (model: MessagesPopoverModel, nextChange: Date?)
    {
        var nextChange: Date?
        let groups = model.groups.map { group in
            let items = group.items.map { item -> MessagesListItemModel in
                switch item {
                case .message(let row):
                    let age = PaneContextPresentationRules.age(referenceDate: row.sentAt, now: now)
                    nextChange = earliest(nextChange, age.nextChange)
                    return .message(row.replacingAge(.init(text: age.text)))
                case .providerPrompt(let row):
                    let age = PaneContextPresentationRules.age(referenceDate: row.observedAt, now: now)
                    nextChange = earliest(nextChange, age.nextChange)
                    return .providerPrompt(row.replacingAge(.init(text: age.text)))
                }
            }
            return MessagesGroupModel(
                kind: group.kind, items: items, omittedPromptCount: group.omittedPromptCount, header: group.header)
        }
        return (model.replacingGroups(groups), nextChange)
    }

    nonisolated static func filters(
        _ groups: [MessagesGroupModel], counts: PaneMessageKindCounts, resolvedCount: Int
    ) -> [MessagesFilterModel] {
        let controls = PaneContextPopoverControlProjection.controls().filters
        let kinds: [(MessagesGroupModel.Kind, MessageKind, Int)] = [
            (.needsYou, .needsYou, counts.needsYou), (.failed, .failure, counts.failure),
            (.done, .done, counts.done), (.info, .info, counts.info),
        ]
        let historyMembership = 16
        return (0...MessagesFilterModel.allMemberships).map { selection in
            let selected = kinds.enumerated().filter { selection & (1 << $0.offset) != 0 }
            let includesResolved = selection & historyMembership != 0
            let visible = groups.filter { group in
                if group.kind == .resolved { return includesResolved }
                return selected.contains { $0.element.0 == group.kind }
            }
            let single = selected.count == 1 && !includesResolved ? selected.first : nil
            let control: PaneContextControlModel
            if let single {
                control = PaneContextPopoverControlProjection.compactControl(
                    .filterPaneMessageCount(kind: single.element.1, count: single.element.2),
                    identifier: controls[single.offset + 1].identifier)
            } else if selection == historyMembership {
                control = PaneContextPopoverControlProjection.compactControl(
                    .filterResolvedPaneMessages(count: resolvedCount), identifier: controls[kinds.count + 1].identifier)
            } else {
                control = controls[0]
            }
            let emptyAction: LocalActionSpec =
                selection == 0
                ? .paneMessageFilterNoneSelected
                : includesResolved && resolvedCount > 0
                    ? .paneMessageFilterNoLoadedContent
                    : .paneMessageFilterEmpty(kinds: selected.map { $0.element.1 }, includesResolved: includesResolved)
            return .init(
                id: selection,
                control: control,
                groups: visible, kind: single.map { sharedKind($0.element.1) }, isEnabled: true,
                noLoadedContent: visible.contains { group in
                    if !group.items.isEmpty || group.omittedPromptCount > 0 { return true }
                    if case .resolved(let count) = group.header { return count > group.items.count }
                    return false
                }
                    ? nil
                    : PaneContextPopoverControlProjection.control(
                        emptyAction, identifier: "pane-context.filter-no-loaded"))
        }
    }

    nonisolated static func row(_ message: AgentMessageDetail, sourceLabel: String?, age: String)
        -> MessageRowModel
    {
        let kind: MessageKindPresentationModel
        let icon: CommandIcon
        let shape: MessageShapeModel
        let isDimmed: Bool
        switch message.shape {
        case .notice(let state):
            let noticeKind = noticeKind(message.importance)
            kind = .notice(sharedKind(noticeKind))
            icon = LocalActionSpec.showPaneMessageKind(noticeKind).actionSpec.icon
            shape = .notice(noticeState(state))
            isDimmed = state == .read
        case .ask(let reason, let form, let waiting, let state):
            kind = state == .open ? .openAsk : .settledAsk
            icon = LocalActionSpec.paneMessageAsk.actionSpec.icon
            let mappedWaiting: AskWaitingModel =
                switch waiting {
                case .nonBlocking: .nonBlocking
                case .blocking(let deadline): .blocking(deadline: deadline)
                }
            shape = .ask(
                reason: Self.reason(reason),
                form: Self.form(form),
                waiting: mappedWaiting, state: Self.askState(state))
            isDimmed = false
        }
        let availability: RowActionAvailabilityModel =
            switch PaneContextPresentationRules.rowActionAvailability(message) {
            case .none: .none
            case .noticeActions: .noticeActions
            case .askForm: .askForm
            }
        let bodyFont = bodyFont(for: message)
        return .init(
            id: message.id.uuid, sourcePaneId: message.sourcePaneId.uuid, sourceLabel: sourceLabel,
            sender: Self.sender(message.sender), sentAt: message.sentAt,
            sourceOccurredAt: message.sourceOccurredAt, body: message.body,
            bodyFont: bodyFont, why: message.why,
            importance: importance(message.importance), shape: shape,
            actions: message.actions.map(Self.action),
            kind: kind, kindIcon: PaneContextPopoverControlProjection.icon(icon), age: .init(text: age),
            isDimmed: isDimmed,
            settledLabel: PaneContextPresentationRules.settledLabel(message), availability: availability)
    }

    /// Plain-text messages start as prose; prepared fenced spans receive code paint separately.
    nonisolated static func bodyFont(for _: AgentMessageDetail) -> PaneContextMessageBodyFont {
        // Neither notice nor ask contracts carry a body-format hint.
        .proportional(pointSize: AppStyles.General.Typography.textSm)
    }

    private nonisolated static func earliest(_ current: Date?, _ candidate: Date) -> Date {
        current.map { min($0, candidate) } ?? candidate
    }
    private nonisolated static func label(_ source: PaneId, owner: PaneId, titles: [PaneId: String]) -> String? {
        source == owner ? nil : drawerSourceLabel(titles[source])
    }
    nonisolated static func drawerSourceLabel(_ title: String?) -> String {
        title.map(PaneContextPresentationRules.strippingTitleSpinners) ?? "Drawer pane"
    }
    private nonisolated static func noticeKind(_ importance: MessageImportance) -> MessageKind {
        switch importance {
        case .failure: .failure
        case .attention: .needsYou
        case .done: .done
        case .info: .info
        }
    }
    private nonisolated static func sharedKind(_ kind: MessageKind) -> KindChipModel.Kind {
        switch kind {
        case .failure: .failure
        case .needsYou: .needsYou
        case .done: .done
        case .info: .info
        }
    }
    private nonisolated static func groupKind(_ kind: MessageGroupKind) -> MessagesGroupModel.Kind {
        switch kind {
        case .failed: .failed
        case .needsYou: .needsYou
        case .done: .done
        case .info: .info
        case .resolved: .resolved
        }
    }
    private nonisolated static func header(
        _ kind: MessageGroupKind, counts: PaneMessageKindCounts, resolvedCount: Int
    ) -> MessagesGroupModel.Header {
        let messageKind: MessageKind
        switch kind {
        case .failed: messageKind = .failure
        case .needsYou: messageKind = .needsYou
        case .done: messageKind = .done
        case .info: messageKind = .info
        case .resolved: return .resolved(count: resolvedCount)
        }
        guard let chip = PaneContextPresentationRules.kindChips(counts).first(where: { $0.kind == messageKind }) else {
            return .plain
        }
        let model = PaneMessageKindChipProjection.model(chip)
        return .kindChip(model, PaneMessageKindChipProjection.control(model))
    }
    private nonisolated static func importance(_ importance: MessageImportance) -> MessageImportanceModel {
        switch importance {
        case .failure: .failure
        case .attention: .attention
        case .done: .done
        case .info: .info
        }
    }
    private nonisolated static func noticeState(_ state: NoticeState) -> NoticeStateModel {
        switch state {
        case .unread: .unread
        case .read: .read
        case .dismissed: .dismissed
        case .withdrawn: .withdrawn
        }
    }
}
