import AgentStudioInfrastructure
import Foundation
import GRDB
import Testing

@testable import AgentStudioCore

@Suite("Pane context clear resolved messages")
struct PaneContextClearResolvedMessagesTests {
    @Test("Clear resolved hides only retained history, without changing answer replay, receipt, or live records")
    func historyClearPreservesDurableRecords() async throws {
        try await withPaneContextService { fixture, service in
            let answered = fixture.ask()
            let open = fixture.ask()
            let withdrawn = fixture.message()
            let readAttention = fixture.message()
            let unread = fixture.message()
            let readInfo = PaneMessageSendRequest(
                paneId: fixture.paneId, messageId: .generateUUIDv7(), sender: fixture.sender,
                sourceOccurredAt: nil, importance: .info, body: "Retained info", why: nil, actions: [], shape: .notice)
            for request in [answered, open, withdrawn, readAttention, unread, readInfo] {
                try await fixture.sendCreated(request, to: service)
            }
            try #require(
                await service.answer(
                    .init(
                        messageId: answered.messageId, paneId: fixture.paneId, by: .localUser, value: .text("choice")))
                    == .answered)
            try #require(
                await service.withdraw(messageId: withdrawn.messageId, paneId: fixture.paneId, writer: fixture.sender)
                    == .withdrawn)
            try #require(await service.markRead(messageId: readAttention.messageId, paneId: fixture.paneId) == .done)
            try #require(await service.markRead(messageId: readInfo.messageId, paneId: fixture.paneId) == .done)
            let before = try await fixture.detail(service)
            let beforeChanges = try await fixture.changes(service)
            let revision = try await storedRevision(fixture, pane: fixture.paneId)

            let cleared = await service.clearResolvedMessages(
                paneId: fixture.paneId, includingDrawers: true, target: nil)

            #expect(cleared == .cleared(count: 3))
            let after = try await fixture.detail(service)
            #expect(Set(after.messages.map(\.id)) == Set([open.messageId, unread.messageId, readInfo.messageId]))
            #expect(
                after.messages
                    == before.messages.filter { row in
                        [open.messageId, unread.messageId, readInfo.messageId].contains(row.id)
                    })
            #expect(try await storedRevision(fixture, pane: fixture.paneId) == revision + 1)
            for request in [answered, withdrawn, readAttention] {
                #expect(await service.readMessage(source: fixture.paneId, message: request.messageId) == .notFound)
                let storedValue = try await fixture.databasePool.read { database in
                    try PaneContextStorage.message(database, paneId: fixture.paneId, messageId: request.messageId)
                }
                let stored = try #require(storedValue)
                #expect(stored.displayHidden)
                #expect(stored.detail == before.messages.first { $0.id == request.messageId })
            }
            #expect(await service.send(answered) == .existing(answered.messageId))
            #expect(try await fixture.changes(service).entries == beforeChanges.entries)
            _ = try await fixture.changes(service, after: beforeChanges.nextPosition.value)
            let confirmedValue = try await fixture.databasePool.read { database in
                try PaneContextStorage.message(database, paneId: fixture.paneId, messageId: answered.messageId)
            }
            let confirmed = try #require(confirmedValue)
            #expect(confirmed.displayHidden)
            #expect(
                confirmed.detail.shape
                    == .ask(
                        .question, .freeText(placeholder: nil), .nonBlocking,
                        .answered(by: .localUser, value: .text("choice"), receipt: .confirmed(at: fixture.time.now))))
        }
    }

    @Test("Bulk clear scopes each source at transaction admission; individual clear uses an exact pane and message")
    func scopeAndIdentity() async throws {
        try await withPaneContextService { fixture, service in
            let drawer = PaneId.generateUUIDv7()
            let outside = PaneId.generateUUIDv7()
            fixture.membership.setDrawers([drawer], for: fixture.paneId)
            fixture.membership.addPane(outside)
            let message = AgentMessageId.generateUUIDv7()
            for source in [fixture.paneId, drawer, outside] {
                try await fixture.sendCreated(fixture.message(id: message, paneId: source), to: service)
                try #require(
                    await service.withdraw(messageId: message, paneId: source, writer: fixture.sender) == .withdrawn)
            }
            let second = fixture.message()
            try await fixture.sendCreated(second, to: service)
            try #require(
                await service.withdraw(messageId: second.messageId, paneId: fixture.paneId, writer: fixture.sender)
                    == .withdrawn)
            let ownerRevision = try await storedRevision(fixture, pane: fixture.paneId)
            let drawerRevision = try await storedRevision(fixture, pane: drawer)
            let outsideRevision = try await storedRevision(fixture, pane: outside)

            #expect(
                await service.clearResolvedMessages(
                    paneId: fixture.paneId, includingDrawers: true, target: .init(paneId: drawer, messageId: message))
                    == .cleared(count: 1))
            #expect(try await storedRevision(fixture, pane: drawer) == drawerRevision + 1)
            #expect(try await storedRevision(fixture, pane: fixture.paneId) == ownerRevision)
            #expect(try await storedRevision(fixture, pane: outside) == outsideRevision)
            #expect(try await fixture.detail(service, paneId: drawer).messages.isEmpty)
            #expect(try await fixture.detail(service).messages.first { $0.id == message }?.shape == .notice(.withdrawn))
            #expect(try await fixture.detail(service, paneId: outside).messages.first?.shape == .notice(.withdrawn))

            let moved = fixture.message(paneId: drawer)
            try await fixture.sendCreated(moved, to: service)
            try #require(
                await service.withdraw(messageId: moved.messageId, paneId: drawer, writer: fixture.sender) == .withdrawn
            )
            let movedRevision = try await storedRevision(fixture, pane: drawer)
            let result = try await withHeldPaneContextWrite(
                fixture: fixture, name: "clear history before membership admission",
                operation: {
                    await service.clearResolvedMessages(paneId: fixture.paneId, includingDrawers: true, target: nil)
                },
                whileHeld: { fixture.membership.setDrawers([], for: fixture.paneId) })
            #expect(result == .cleared(count: 2))
            #expect(try await storedRevision(fixture, pane: fixture.paneId) == ownerRevision + 1)
            #expect(try await storedRevision(fixture, pane: drawer) == movedRevision)
            #expect(try await storedRevision(fixture, pane: outside) == outsideRevision)
            #expect(try await fixture.detail(service, paneId: drawer).messages.first?.id == moved.messageId)

            fixture.membership.setDrawers([drawer], for: fixture.paneId)
            let individual = try await withHeldPaneContextWrite(
                fixture: fixture, name: "clear exact drawer row before membership admission",
                operation: {
                    await service.clearResolvedMessages(
                        paneId: fixture.paneId, includingDrawers: true,
                        target: .init(paneId: drawer, messageId: moved.messageId))
                }, whileHeld: { fixture.membership.setDrawers([], for: fixture.paneId) })
            #expect(individual == .cleared(count: 0))
            #expect(try await storedRevision(fixture, pane: drawer) == movedRevision)
            #expect(try await fixture.detail(service, paneId: drawer).messages.first?.id == moved.messageId)
        }
    }

    @Test("Bulk clear changes only the owner and included drawers", arguments: [false, true])
    func bulkIncludesOnlyCurrentDrawers(includingDrawers: Bool) async throws {
        try await withPaneContextService { fixture, service in
            let drawer = PaneId.generateUUIDv7()
            let outside = PaneId.generateUUIDv7()
            fixture.membership.setDrawers([drawer], for: fixture.paneId)
            fixture.membership.addPane(outside)
            for pane in [fixture.paneId, drawer, outside] {
                let notice = fixture.message(paneId: pane)
                try await fixture.sendCreated(notice, to: service)
                try #require(
                    await service.withdraw(messageId: notice.messageId, paneId: pane, writer: fixture.sender)
                        == .withdrawn)
            }
            let ownerRevision = try await storedRevision(fixture, pane: fixture.paneId)
            let drawerRevision = try await storedRevision(fixture, pane: drawer)
            let outsideRevision = try await storedRevision(fixture, pane: outside)

            let result = await service.clearResolvedMessages(
                paneId: fixture.paneId, includingDrawers: includingDrawers, target: nil)

            #expect(result == .cleared(count: includingDrawers ? 2 : 1))
            #expect(try await storedRevision(fixture, pane: fixture.paneId) == ownerRevision + 1)
            #expect(try await storedRevision(fixture, pane: drawer) == drawerRevision + (includingDrawers ? 1 : 0))
            #expect(try await storedRevision(fixture, pane: outside) == outsideRevision)
            #expect(try await fixture.detail(service).messages.isEmpty)
            #expect(try await fixture.detail(service, paneId: drawer).messages.count == (includingDrawers ? 0 : 1))
            #expect(try await fixture.detail(service, paneId: outside).messages.count == 1)
        }
    }

    @Test("An aged-out or retired resolved message cannot be explicitly cleared")
    func invisibleHistoryIsNotClearable() async throws {
        try await withPaneContextService { fixture, service in
            let aged = fixture.message()
            try await fixture.sendCreated(aged, to: service)
            try #require(
                await service.withdraw(messageId: aged.messageId, paneId: fixture.paneId, writer: fixture.sender)
                    == .withdrawn)
            fixture.time.shiftWallTime(by: AppPolicies.PaneContext.settledMessageLifetime + 1)
            let revision = try await storedRevision(fixture, pane: fixture.paneId)
            #expect(
                await service.clearResolvedMessages(
                    paneId: fixture.paneId, includingDrawers: false,
                    target: .init(paneId: fixture.paneId, messageId: aged.messageId)) == .cleared(count: 0))
            #expect(try await storedRevision(fixture, pane: fixture.paneId) == revision)
            let retired = fixture.message()
            try await fixture.sendCreated(retired, to: service)
            try #require(
                await service.withdraw(messageId: retired.messageId, paneId: fixture.paneId, writer: fixture.sender)
                    == .withdrawn)
            service.retire([fixture.paneId])
            #expect(
                await service.clearResolvedMessages(
                    paneId: fixture.paneId, includingDrawers: true,
                    target: .init(paneId: fixture.paneId, messageId: retired.messageId)) == .cleared(count: 0))
            let stored = try await fixture.databasePool.read { database in
                try PaneContextStorage.message(database, paneId: fixture.paneId, messageId: retired.messageId)
            }
            #expect(stored?.displayHidden == false)
        }
    }

    @Test("Neither clearing an active message nor clearing history again changes revision or replay")
    func noOpClears() async throws {
        try await withPaneContextService { fixture, service in
            let ask = fixture.ask()
            let notice = fixture.message()
            for request in [ask, notice] { try await fixture.sendCreated(request, to: service) }
            let before = try await fixture.detail(service)
            for request in [ask, notice] {
                #expect(
                    await service.clearResolvedMessages(
                        paneId: fixture.paneId, includingDrawers: false,
                        target: .init(paneId: fixture.paneId, messageId: request.messageId)) == .cleared(count: 0))
            }
            #expect(
                await service.clearResolvedMessages(paneId: fixture.paneId, includingDrawers: false, target: nil)
                    == .cleared(count: 0))
            #expect(try await fixture.detail(service) == before)
            try #require(
                await service.withdraw(messageId: notice.messageId, paneId: fixture.paneId, writer: fixture.sender)
                    == .withdrawn)
            #expect(
                await service.clearResolvedMessages(paneId: fixture.paneId, includingDrawers: false, target: nil)
                    == .cleared(count: 1))
            let after = try await fixture.detail(service)
            #expect(
                await service.clearResolvedMessages(paneId: fixture.paneId, includingDrawers: false, target: nil)
                    == .cleared(count: 0))
            #expect(try await fixture.detail(service) == after)
        }
    }

    @Test("Clearing visible history cannot resurrect older history excluded by the settled cap")
    func cappedHistoryCannotReturn() async throws {
        try await withPaneContextService { fixture, service in
            for _ in 0...AppPolicies.PaneContext.maximumSettledMessages {
                let notice = fixture.message()
                try await fixture.sendCreated(notice, to: service)
                try #require(
                    await service.withdraw(messageId: notice.messageId, paneId: fixture.paneId, writer: fixture.sender)
                        == .withdrawn)
            }
            let result = await service.clearResolvedMessages(
                paneId: fixture.paneId, includingDrawers: false, target: nil)
            #expect(result == .cleared(count: AppPolicies.PaneContext.maximumSettledMessages))
            #expect(try await fixture.detail(service).messages.isEmpty)
            let hidden = try await fixture.databasePool.read { database in
                try Int.fetchOne(
                    database, sql: "SELECT COUNT(*) FROM pane_event WHERE kind = 'notice' AND display_hidden = 1")
            }
            #expect(hidden == AppPolicies.PaneContext.maximumSettledMessages + 1)
        }
    }

    @Test("A clear failure rolls back visibility and revision for the entire batch")
    func failureRollsBack() async throws {
        try await withPaneContextService { fixture, service in
            for _ in 0..<2 {
                let notice = fixture.message()
                try await fixture.sendCreated(notice, to: service)
                try #require(
                    await service.withdraw(messageId: notice.messageId, paneId: fixture.paneId, writer: fixture.sender)
                        == .withdrawn)
            }
            let before = try await fixture.detail(service)
            let beforeChanges = try await fixture.changes(service)
            let revision = try await storedRevision(fixture, pane: fixture.paneId)
            try await fixture.databasePool.write { database in
                try database.execute(
                    sql: """
                        CREATE TRIGGER test_reject_second_history_clear
                        BEFORE UPDATE OF display_hidden ON pane_event
                        WHEN NEW.kind = 'notice' AND NEW.display_hidden = 1
                          AND (SELECT COUNT(*) FROM pane_event WHERE kind = 'notice' AND display_hidden = 1) > 0
                        BEGIN SELECT RAISE(ABORT, 'forced test failure'); END
                        """)
            }
            #expect(
                await service.clearResolvedMessages(paneId: fixture.paneId, includingDrawers: true, target: nil)
                    == .unavailable(.commitFailed))
            #expect(try await fixture.detail(service) == before)
            #expect(try await fixture.changes(service).entries == beforeChanges.entries)
            #expect(try await storedRevision(fixture, pane: fixture.paneId) == revision)
        }
    }

    private func storedRevision(_ fixture: PaneContextServiceFixture, pane: PaneId) async throws -> UInt64 {
        try await fixture.databasePool.read { database in
            try PaneContextStorage.revision(database, paneId: pane).value
        }
    }
}
