import Foundation

package struct MessagesPopoverModel: Sendable, Equatable {
    package var nativeRequests: [NativeRequestRowModel] = []
    package let groups: [MessagesGroupModel]
    package let pages: [MessagePageCursorModel]
    package let remainingLiveSources: Int
    package let nextSourcesAfter: UUID?
    package let hasNotices: Bool
    package let unreadCount: Int
    package let resolvedCount: Int
    package let filters: [MessagesFilterModel]

    package init(
        groups: [MessagesGroupModel], pages: [MessagePageCursorModel], remainingLiveSources: Int,
        nextSourcesAfter: UUID?, hasNotices: Bool, unreadCount: Int, resolvedCount: Int = 0,
        filters: [MessagesFilterModel]
    ) {
        self.groups = groups
        self.pages = pages
        self.remainingLiveSources = remainingLiveSources
        self.nextSourcesAfter = nextSourcesAfter
        self.hasNotices = hasNotices
        self.unreadCount = unreadCount
        self.resolvedCount = resolvedCount
        self.filters = filters
    }

    /// Age and body-layout refreshes update rows while preserving each selection's item order and membership.
    package func replacingGroups(_ groups: [MessagesGroupModel]) -> Self {
        let replacements = Dictionary(uniqueKeysWithValues: groups.map { ($0.kind, $0) })
        let refreshedItems = Dictionary(uniqueKeysWithValues: groups.flatMap(\.items).map { ($0.id, $0) })
        let filters = filters.map { filter in
            let filteredGroups = filter.groups.compactMap { group -> MessagesGroupModel? in
                guard let replacement = replacements[group.kind] else { return nil }
                return .init(
                    kind: replacement.kind, items: group.items.compactMap { refreshedItems[$0.id] },
                    omittedPromptCount: replacement.omittedPromptCount, header: replacement.header)
            }
            return MessagesFilterModel(
                id: filter.id, control: filter.control, groups: filteredGroups, kind: filter.kind,
                isEnabled: filter.isEnabled,
                noLoadedContent: filter.noLoadedContent)
        }
        var result = Self(
            groups: groups, pages: pages, remainingLiveSources: remainingLiveSources,
            nextSourcesAfter: nextSourcesAfter, hasNotices: hasNotices, unreadCount: unreadCount,
            resolvedCount: resolvedCount, filters: filters)
        result.nativeRequests = nativeRequests
        return result
    }
}

/// Each opening owns an include mask: five groups, zero shows no rows.
package struct MessagesFilterModel: Sendable, Equatable, Identifiable {
    package static let chipMemberships = [1, 2, 4, 8, 16]
    package static let allMemberships = 31
    package var includesNativeRequests: Bool { id & 1 != 0 }
    package let id: Int
    package let control: PaneContextControlModel
    package let groups: [MessagesGroupModel]
    package let kind: KindChipModel.Kind?
    package let isEnabled: Bool
    package let bodyLayoutsAreReady: Bool
    /// First open `Needs you` item highlighted with the leading accent bar when no reading pane is open.
    package let firstOpenAskKey: PaneContextTextBodyKey?
    package let noLoadedContent: PaneContextControlModel?
    package init(
        id: Int, control: PaneContextControlModel, groups: [MessagesGroupModel], kind: KindChipModel.Kind? = nil,
        isEnabled: Bool,
        noLoadedContent: PaneContextControlModel?
    ) {
        self.id = id
        self.control = control
        self.groups = groups
        bodyLayoutsAreReady = groups.allSatisfy { $0.items.allSatisfy(Self.hasPreparedBody) }
        firstOpenAskKey =
            groups.lazy
            .filter { $0.kind == .needsYou }
            .flatMap(\.items)
            .compactMap { item -> PaneContextTextBodyKey? in
                switch item {
                case .message(let row) where row.kind == .openAsk: .message(row.key)
                case .providerPrompt(let prompt): prompt.textBodyKey
                default: nil
                }
            }
            .first
        self.kind = kind
        self.isEnabled = isEnabled
        self.noLoadedContent = noLoadedContent
    }

    private static func hasPreparedBody(_ item: MessagesListItemModel) -> Bool {
        let layout: PaneContextMessageBodyLayout
        switch item {
        case .message(let row): layout = row.bodyLayout
        case .providerPrompt(let prompt): layout = prompt.bodyLayout
        }
        if case .ready = layout { return true }
        return false
    }
}

package struct MessagesGroupModel: Sendable, Equatable {
    package enum Header: Sendable, Equatable {
        case plain
        case kindChip(KindChipModel, PaneContextControlModel)
        case resolved(count: Int)
    }
    package enum Kind: String, Hashable, Sendable {
        case failed, needsYou, done, info, resolved
        package var title: String {
            switch self {
            case .failed: "Failed"
            case .needsYou: "Needs you"
            case .done: "Done"
            case .info: "Info"
            case .resolved: "Resolved"
            }
        }
    }
    package let kind: Kind
    package let items: [MessagesListItemModel]
    package let omittedPromptCount: Int
    package let header: Header
    package init(kind: Kind, items: [MessagesListItemModel], omittedPromptCount: Int, header: Header = .plain) {
        self.kind = kind
        self.items = items
        self.omittedPromptCount = omittedPromptCount
        self.header = header
    }
}

package enum MessagesListItemModel: Sendable, Equatable, Identifiable {
    package enum ItemIdentity: Hashable, Sendable {
        case message(MessageRowModel.Key)
        case providerPrompt(source: UUID, ordinal: Int)
    }
    case message(MessageRowModel)
    case providerPrompt(ProviderPromptRowModel)
    package var id: ItemIdentity {
        switch self {
        case .message(let row): .message(row.key)
        case .providerPrompt(let row): .providerPrompt(source: row.sourcePaneId, ordinal: row.ordinal)
        }
    }
}

package struct MessagePageCursorModel: Sendable, Equatable {
    package let sourcePaneId: UUID
    package let rank: Int
    package let position: UInt64
    package let openAsks: Int
    package let unreadNotices: Int
    package init(sourcePaneId: UUID, rank: Int, position: UInt64, openAsks: Int, unreadNotices: Int) {
        self.sourcePaneId = sourcePaneId
        self.rank = rank
        self.position = position
        self.openAsks = openAsks
        self.unreadNotices = unreadNotices
    }
}
