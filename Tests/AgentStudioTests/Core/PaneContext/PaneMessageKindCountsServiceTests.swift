import AgentStudioInfrastructure
import Foundation
import Testing

@testable import AgentStudioCore

@Suite("Pane message kind counts from SQLite")
struct PaneMessageKindCountsServiceTests {
    @Test("The real compact read retains all four notice kinds and an independent oldest ask")
    func compactCountsKeepEveryNoticeKind() async throws {
        try await withPaneContextService { fixture, service in
            var notices: [PaneMessageSendRequest] = []
            for importance: MessageImportance in [.failure, .attention, .done, .info] {
                let request = PaneMessageSendRequest(
                    paneId: fixture.paneId, messageId: .generateUUIDv7(), sender: .pane(fixture.paneId),
                    sourceOccurredAt: nil, importance: importance, body: "Notice", why: nil, actions: [], shape: .notice
                )
                try await fixture.sendCreated(request, to: service)
                notices.append(request)
            }
            let initial = try #require(await service.readDisplay(paneId: fixture.paneId))
            #expect(initial.own.kinds == .init(failure: 1, needsYou: 1, done: 1, info: 1))
            #expect(initial.own.kinds.unread == 4)
            #expect(initial.own.oldestOpenAsk == nil)
            let ask = fixture.ask()
            try await fixture.sendCreated(ask, to: service)
            let withAsk = try #require(await service.readDisplay(paneId: fixture.paneId))
            #expect(withAsk.own.kinds == .init(failure: 1, needsYou: 2, done: 1, info: 1))
            #expect(withAsk.own.oldestOpenAsk == .init(paneId: fixture.paneId, messageId: ask.messageId))

            for notice in notices {
                try #require(await service.markRead(messageId: notice.messageId, paneId: fixture.paneId) == .done)
            }
            let read = try #require(await service.readDisplay(paneId: fixture.paneId))
            #expect(read.own.kinds == .init(failure: 0, needsYou: 1, done: 0, info: 0))
            #expect(read.own.resolved == 2)
            #expect(read.own.oldestOpenAsk == .init(paneId: fixture.paneId, messageId: ask.messageId))
            try #require(await service.dismiss(messageId: ask.messageId, paneId: fixture.paneId) == .done)
            let resolved = try #require(await service.readDisplay(paneId: fixture.paneId))
            #expect(resolved.own.kinds == .zero)
            #expect(resolved.own.resolved == 3)
            #expect(resolved.own.oldestOpenAsk == nil)
        }
    }

    @Test("Resolved counts cover retained owner and drawer records beyond the first bounded payload")
    func resolvedCountCoversOmittedHistory() async throws {
        try await withPaneContextService { fixture, service in
            let drawer = PaneId.generateUUIDv7()
            fixture.membership.setDrawers([drawer], for: fixture.paneId)
            let limit = AppPolicies.PaneContext.maximumSettledMessages
            for source in [fixture.paneId, drawer] {
                for _ in 0..<limit {
                    let request = fixture.message(
                        paneId: source, sender: .pane(source), body: String(repeating: "x", count: 4096))
                    try await fixture.sendCreated(request, to: service)
                    try #require(
                        await service.withdraw(messageId: request.messageId, paneId: source, writer: .pane(source))
                            == .withdrawn)
                }
            }
            let display = try #require(await service.readDisplay(paneId: fixture.paneId))
            #expect(display.own.resolved == limit)
            #expect(display.includingDrawers.resolved == limit * 2)
            #expect(display.includingDrawers.kinds.unread == 0)
            let result = await service.readDetail(
                .init(paneId: fixture.paneId, page: .first), maximumDetailBytes: 0)
            guard case .detail(let detail) = result else {
                Issue.record("Expected a bounded detail: \(result)")
                return
            }
            #expect(detail.resolvedCountsBySource == [fixture.paneId: limit, drawer: limit])
            let loaded = detail.messages.count + detail.drawerMessages.reduce(0) { $0 + $1.messages.count }
            #expect(loaded < limit * 2, "The bounded payload must omit some retained history")
            fixture.time.shiftWallTime(by: AppPolicies.PaneContext.settledMessageLifetime)
            let expired = try await fixture.detail(service)
            #expect(expired.resolvedCountsBySource.isEmpty)
            let aged = try #require(await service.readDisplay(paneId: fixture.paneId))
            #expect(aged.includingDrawers.resolved == 0)
        }
    }

}
