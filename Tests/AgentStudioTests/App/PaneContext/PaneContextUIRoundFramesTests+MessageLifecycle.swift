import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import AgentStudioTestSupport
import AppKit
import Foundation
import Testing

@testable import AgentStudio
@testable import AgentStudioCore
@testable import AgentStudioSessions

extension PaneContextUIRoundFramesTests {
    private struct LifecycleGalleryRow {
        let id: AgentMessageId
        let badge: String
    }

    private struct LifecycleGalleryScenario {
        let openQuestion: LifecycleGalleryRow
        let notice: AgentMessageId
        let history: [LifecycleGalleryRow]
    }

    @Test(
        "Native Messages lifecycle gallery shows separate history, receipts and explicit clearing",
        .enabled(if: ProcessInfo.processInfo.environment["AGENTSTUDIO_UI_ROUND_REVIEW"] == "1"))
    func renderMessageLifecycleGallery() async throws {
        installTestCoreAtomsIfNeeded()
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let time = PaneContextTestWallDate()
        let fixture = try await CompositionFactoryFixture.make(wallNow: { time.now })
        var mounted: PaneContextPreparedNativeHost?
        do {
            let scenario = try await seedLifecycleGallery(fixture, time: time)
            await fixture.composition.presentationLane.publishPending()
            let adapter = PaneContextUIAdapter(service: fixture.composition.paneContextService)
            let owners = PaneContextTestSourceOwners(
                sessionStatus: .init(), presentation: fixture.presentationAtom,
                pane: { _ in nil }, serviceProvider: { adapter })
            let host = owners.makeNativeHost(
                paneId: fixture.ownerId,
                entry: .messagesAction(PaneContextPopoverControlProjection.controls().messages, target: .top),
                wallNow: time.now, viewportWidth: 480)
            mounted = host
            host.native.window.appearance = NSAppearance(named: .darkAqua)
            try await host.open()
            for root in host.native.roots { root.window?.appearance = NSAppearance(named: .darkAqua) }
            try await host.bodyLayoutsPrepared()
            try await captureLifecycleGallery(host, pane: fixture.ownerId, scenario: scenario)
            try await host.close()
            mounted = nil
            try await fixture.close()
        } catch {
            try? await mounted?.close()
            try? await fixture.close()
            throw error
        }
    }

    private func seedLifecycleGallery(_ fixture: CompositionFactoryFixture, time: PaneContextTestWallDate) async throws
        -> LifecycleGalleryScenario
    {
        let service = fixture.composition.paneContextService
        let (writer, answerRows) = try await seedGalleryAnswerReceipts(fixture)
        let terminalRows = try await seedGalleryTerminals(fixture, writer: writer, time: time)
        let open = try await sendGalleryAsk(fixture, writer: writer, body: "Which branch should receive the fix?")
        let notice = AgentMessageId.generateUUIDv7()
        try #require(
            await service.send(
                .init(
                    paneId: fixture.ownerId, messageId: notice, sender: writer, sourceOccurredAt: nil,
                    importance: .info, body: "Verification report is ready.", why: nil, actions: [], shape: .notice))
                == .created(notice))
        return .init(
            openQuestion: .init(id: open, badge: "Question"), notice: notice, history: answerRows + terminalRows)
    }

    private func seedGalleryAnswerReceipts(_ fixture: CompositionFactoryFixture) async throws
        -> (AgentMessageSender, [LifecycleGalleryRow])
    {
        let service = fixture.composition.paneContextService
        let endedBinding = try await fixture.bind(paneId: fixture.ownerId)
        let endedWriter = try fixture.sender(endedBinding)
        let unconfirmed = try await sendGalleryAsk(
            fixture, writer: endedWriter, body: "Previous review question")
        try await answerGalleryAsk(fixture, id: unconfirmed, value: "Proceed")
        let ended = try await fixture.composition.liveSessionsAdapter.recordProviderEvent(
            paneId: fixture.ownerId.uuid,
            params: .init(
                handle: "self",
                provider: .init(
                    identifier: ClaudeCodeProviderIdentity.identifier,
                    version: ClaudeCodeProviderIdentity.supportedExactVersion,
                    mode: ClaudeCodeProviderIdentity.operatingMode),
                event: .init(
                    name: .sessionEnd, conversationId: endedBinding.providerConversationId,
                    turnId: nil, requestId: nil, toolId: nil, subagentId: nil, occurrenceId: UUIDv7.generate()),
                correlationId: UUIDv7.generate()), provenance: .matchingPane)
        try #require(ended.disposition == .admitted)

        let writer = try fixture.sender(await fixture.bind(paneId: fixture.ownerId))
        let confirmed = try await sendGalleryAsk(fixture, writer: writer, body: "Choose the branch label")
        try await answerGalleryAsk(fixture, id: confirmed, value: "Denied is the label")
        guard
            case .page(let first) = await service.changes(
                .init(paneId: fixture.ownerId, writer: writer, after: .init(0)))
        else { throw LifecycleGalleryFailure.missingReceipt }
        try #require(first.entries.contains { $0.messageId == confirmed })
        guard
            case .page = await service.changes(
                .init(paneId: fixture.ownerId, writer: writer, after: first.nextPosition))
        else { throw LifecycleGalleryFailure.missingReceipt }

        let pending = try await sendGalleryAsk(fixture, writer: writer, body: "Confirm the remaining review")
        try await answerGalleryAsk(fixture, id: pending, value: "Ready")
        return (
            writer,
            [
                .init(id: unconfirmed, badge: "Unconfirmed"),
                .init(id: confirmed, badge: "Answered"),
                .init(id: pending, badge: "Answer sent"),
            ]
        )
    }

    private func seedGalleryTerminals(
        _ fixture: CompositionFactoryFixture, writer: AgentMessageSender, time: PaneContextTestWallDate
    ) async throws -> [LifecycleGalleryRow] {
        let service = fixture.composition.paneContextService
        let pane = fixture.ownerId
        let withdrawn = try await sendGalleryAsk(fixture, writer: writer, body: "Withdrawn request")
        try #require(await service.withdraw(messageId: withdrawn, paneId: pane, writer: writer) == .withdrawn)
        let stale = try await sendGalleryAsk(
            fixture, writer: writer, body: "Interrupted blocking request",
            waiting: .blocking(deadline: time.now.addingTimeInterval(600)))
        try #require(await service.settleAsk(stale, paneId: pane, cause: .appStopping) == .settled(.stale))
        let expired = try await sendGalleryAsk(
            fixture, writer: writer, body: "Expired review window",
            waiting: .blocking(deadline: time.now.addingTimeInterval(5)))
        time.advance(by: 6)
        try #require(await service.settleAsk(expired, paneId: pane, cause: .deadline) == .settled(.expired))
        let dismissed = try await sendGalleryAsk(fixture, writer: writer, body: "Dismissed review request")
        try #require(await service.dismiss(messageId: dismissed, paneId: pane) == .done)
        let handedBack = try await sendGalleryAsk(
            fixture, writer: writer, body: "Handed back to terminal",
            waiting: .blocking(deadline: time.now.addingTimeInterval(600)))
        try #require(await service.dismiss(messageId: handedBack, paneId: pane) == .done)
        return [
            .init(id: withdrawn, badge: "Withdrawn"), .init(id: stale, badge: "Stale"),
            .init(id: expired, badge: "Expired"), .init(id: dismissed, badge: "Dismissed"),
            .init(id: handedBack, badge: "Handed back"),
        ]
    }

    private func sendGalleryAsk(
        _ fixture: CompositionFactoryFixture, writer: AgentMessageSender, body: String,
        waiting: AskWaiting = .nonBlocking
    ) async throws -> AgentMessageId {
        let id = AgentMessageId.generateUUIDv7()
        try #require(
            await fixture.composition.paneContextService.send(
                .init(
                    paneId: fixture.ownerId, messageId: id, sender: writer, sourceOccurredAt: nil,
                    importance: .attention, body: body, why: nil, actions: [],
                    shape: .ask(reason: .question, form: .freeText(placeholder: "Your reply"), waiting: waiting)))
                == .created(id))
        return id
    }

    private func answerGalleryAsk(_ fixture: CompositionFactoryFixture, id: AgentMessageId, value: String) async throws
    {
        try #require(
            await fixture.composition.paneContextService.answer(
                .init(messageId: id, paneId: fixture.ownerId, by: .localUser, value: .text(value))) == .answered)
    }

    private func captureLifecycleGallery(
        _ host: PaneContextPreparedNativeHost, pane: PaneId, scenario: LifecycleGalleryScenario
    ) async throws {
        let controls = PaneContextPopoverControlProjection.controls()
        let model = try #require(host.value?.shape?.messages)
        #expect(model.resolvedCount == 8)
        #expect(model.unreadCount == 2)
        #expect(host.interactions.selectedFilter == 31)
        try checkGalleryBadge(host, pane: pane, row: scenario.openQuestion)
        try #require(host.native.find(controls.clearAllResolved.identifier) != nil)
        try captureGalleryPanel(host, name: "lifecycle-all-messages-480")

        for filter in controls.filters.dropFirst().prefix(4) {
            try host.native.press(filter.identifier)
        }
        try await host.bodyLayoutsPrepared()
        #expect(host.interactions.selectedFilter == 16)
        #expect(host.native.find("pane-context.group.needsYou") == nil)
        #expect(host.native.find("pane-context.group.info") == nil)
        try #require(host.native.find("pane-context.group.resolved") != nil)
        for row in scenario.history {
            try checkGalleryBadge(host, pane: pane, row: row)
            try #require(host.native.find(controls.clearResolved.identifier(in: galleryScope(pane, row.id))) != nil)
        }
        try captureResolvedGalleryPages(host, pane: pane, history: scenario.history)

        try host.native.press(controls.filters[5].identifier)
        try host.native.press(controls.filters[1].identifier)
        try await host.bodyLayoutsPrepared()
        #expect(host.interactions.selectedFilter == 1)
        #expect(host.native.find("pane-context.group.resolved") == nil)
        try checkGalleryBadge(host, pane: pane, row: scenario.openQuestion)
        try captureGalleryPanel(host, name: "lifecycle-needs-you-only-480")

        try host.native.press(controls.clearAllResolved.identifier)
        try await host.actionCompleted()
        try await host.rendered()
        let cleared = try #require(host.value?.shape?.messages)
        #expect(cleared.resolvedCount == 0)
        #expect(cleared.unreadCount == 2)
        #expect(host.native.find(controls.clearAllResolved.identifier) == nil)
        for filter in controls.filters.dropFirst().dropFirst() {
            try host.native.press(filter.identifier)
        }
        try await host.bodyLayoutsPrepared()
        #expect(host.interactions.selectedFilter == 31)
        try checkGalleryBadge(host, pane: pane, row: scenario.openQuestion)
        #expect(host.native.find("pane-context.message-text." + galleryScope(pane, scenario.notice)) != nil)
        #expect(host.native.find("pane-context.group.resolved") == nil)
        try captureGalleryPanel(host, name: "lifecycle-after-clear-history-480")
    }

    private func checkGalleryBadge(_ host: PaneContextPreparedNativeHost, pane: PaneId, row: LifecycleGalleryRow)
        throws
    {
        let scope = galleryScope(pane, row.id)
        let badge = try #require(host.native.find("pane-context.message-badge." + scope) as? NSView)
        let age = try #require(host.native.find("pane-context.message-age." + scope) as? NSView)
        let title = try #require(host.native.find("pane-context.message-text." + scope) as? NSView)
        let panel = try #require(host.native.find("pane-context.popover-panel") as? NSView)
        #expect(badge.accessibilityLabel() == row.badge)
        let badgeFrame = badge.convert(badge.bounds, to: nil)
        let ageFrame = age.convert(age.bounds, to: nil)
        let titleFrame = title.convert(title.bounds, to: nil)
        let panelFrame = panel.convert(panel.bounds, to: nil)
        #expect(ageFrame.width <= AppStyles.Components.PaneContext.trailingMetadataWidth)
        #expect(abs(badgeFrame.midY - titleFrame.midY) <= 3, "Outcome badge shares the first title line")
        #expect(ageFrame.maxY <= titleFrame.minY, "Age stays on the second line below the title")
        if let settled = host.native.find("pane-context.settled." + scope) as? NSView {
            let settledFrame = settled.convert(settled.bounds, to: nil)
            #expect(abs(settledFrame.midY - ageFrame.midY) <= 3, "Settled description shares the age line")
        }
        let rightInset = AppStyles.Components.PopoverPanel.contentPadding + AppStyles.General.Spacing.loose
        #expect(abs(panelFrame.maxX - ageFrame.maxX - rightInset) <= 2, "Age keeps the body action's right inset")
    }

    private func captureGalleryPanel(_ host: PaneContextPreparedNativeHost, name: String) throws {
        let panel = try #require(host.native.find("pane-context.popover-panel") as? NSView)
        try applyLocalView(panel)
        #expect(panel.bounds.width == AppStyles.Components.PaneContext.messagesPopoverIdealWidth)
        try save(panel, name: name, opaqueBackground: .windowBackgroundColor)
    }

    private func captureResolvedGalleryPages(
        _ host: PaneContextPreparedNativeHost, pane: PaneId, history: [LifecycleGalleryRow]
    ) throws {
        let first = try #require(history.first)
        let leaf = try #require(
            host.native.find("pane-context.message-text." + galleryScope(pane, first.id)) as? NSView)
        let scroll = try #require(leaf.enclosingScrollView)
        let document = try #require(scroll.documentView)
        let maximum = max(0, document.bounds.height - scroll.contentView.bounds.height)
        // Capture overlapping pages of the actual scroll view so no history row is lost below the clip.
        let pageIntervals = max(1, Int(ceil(maximum / max(1, scroll.contentView.bounds.height / 2))))
        for index in 0...pageIntervals {
            let offset = maximum * CGFloat(index) / CGFloat(pageIntervals)
            scroll.contentView.scroll(to: .init(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            host.native.layout()
            try captureGalleryPanel(host, name: "lifecycle-resolved-page-\(index + 1)-480")
            if maximum == 0 { break }
        }
    }

    private func galleryScope(_ pane: PaneId, _ message: AgentMessageId) -> String {
        MessageRowModel.Key(sourcePaneId: pane.uuid, messageId: message.uuid).controlScope
    }
}

private enum LifecycleGalleryFailure: Error { case missingReceipt }
