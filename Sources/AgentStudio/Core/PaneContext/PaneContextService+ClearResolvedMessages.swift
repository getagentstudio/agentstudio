import Foundation
import GRDB

private struct PaneContextClearResolvedCommit: Sendable {
    let count: Int
    let affectedSources: Set<PaneId>
}

extension PaneContextService {
    package func clearResolvedMessages(paneId: PaneId, includingDrawers: Bool, target: PaneContextMessageKey?) async
        -> ClearResolvedMessagesResult
    {
        do {
            try await ensureOpen()
            let membership = self.membership
            let admission = scopeAdmission()
            let now = wallNow
            let commit = try await sqliteAccess.write { database -> PaneContextClearResolvedCommit in
                guard try admission(paneId, database), let currentSources = membership.sources(for: paneId) else {
                    return .init(count: 0, affectedSources: [])
                }
                let scope = includingDrawers ? currentSources : [paneId]
                // A row can belong to a drawer that left the opening since the click.
                // Keep the opening owner and re-admit the exact source within this transaction.
                let targets: [PaneId]
                if let target {
                    guard scope.contains(target.paneId) else { return .init(count: 0, affectedSources: []) }
                    targets = [target.paneId]
                } else {
                    targets = scope
                }
                let instant = now()
                var affectedSources = Set<PaneId>()
                var count = 0
                for source in Set(targets) {
                    guard try admission(source, database) else { continue }
                    let cleared = try PaneContextStorage.clearVisibleResolvedMessages(
                        database, paneId: source, messageId: target?.messageId, now: instant)
                    if cleared > 0 {
                        try PaneContextStorage.bumpRevision(database, paneId: source)
                        affectedSources.insert(source)
                        count += cleared
                    }
                }
                return .init(count: count, affectedSources: affectedSources)
            }
            if !commit.affectedSources.isEmpty {
                recordInvalidations(commit.affectedSources)
                await refreshDeadline()
                await publishAffectedSources(commit.affectedSources)
            }
            return .cleared(count: commit.count)
        } catch { return .unavailable(storageFailure(error, writing: true)) }
    }
}

extension PaneContextStorage {
    static func clearVisibleResolvedMessages(
        _ database: Database, paneId: PaneId, messageId: AgentMessageId?, now: Date
    ) throws -> Int {
        let storedMessages = try messages(database, paneId: paneId)
        let retentionRows = storedMessages.map(PaneContextRetentionMessage.init)
        let policyHidden = hiddenPaneContextSettledKeys(retentionRows, now: now)
        let requested = Set(
            storedMessages.compactMap { message -> PaneContextRetentionMessage.Key? in
                let row = PaneContextRetentionMessage(message)
                guard !policyHidden.contains(row.key),
                    messageId == nil || message.detail.id == messageId,
                    PaneContextPresentationRules.messageGroup(for: message.detail) == .resolved
                else { return nil }
                return row.key
            })
        guard !requested.isEmpty else { return 0 }
        // Persist retention exclusions in this transaction before hiding retained history,
        // so clearing the recent items cannot bring previously capped history back into view.
        let hidden = policyHidden.union(requested)
        for row in retentionRows where hidden.contains(row.key) {
            let statement = try database.cachedStatement(
                sql: "UPDATE \(row.table.name) SET display_hidden = 1 WHERE id = ?")
            try statement.execute(arguments: [row.rowId.uuidString])
        }
        return requested.count
    }
}
