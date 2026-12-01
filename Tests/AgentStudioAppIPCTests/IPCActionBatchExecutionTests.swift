import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestSupport
import Foundation
import Synchronization
import Testing

@testable import AgentStudioAppIPC

@Suite("Ordered IPC action execution")
struct IPCActionBatchExecutionTests {
    @Test("A change during approval skips the stale action and its dependent action")
    func approvedBatchRechecksEachTargetAndPublishesItsActualReceipt() async throws {
        let workspaceId = UUIDv7.generate()
        let firstPane = UUIDv7.generate()
        let stalePane = UUIDv7.generate()
        let dependentPane = UUIDv7.generate()
        let lastPane = UUIDv7.generate()
        let destination = BatchDestination()
        let clock = TestPushClock()
        let notice = Mutex<[JSONValue]>([])
        let broker = ActionApprovalBroker(
            grantLedger: IPCTimedGrantLedger(clock: clock), clock: clock,
            actionDidSettle: { settlement in
                if case .receipt(let receipt) = settlement { notice.withLock { $0.append(receipt.result) } }
            })
        let batch = IPCPreparedActionBatch(steps: [
            .init(stepIndex: 1, dependsOnStep: nil, action: apply(firstPane, to: destination)),
            .init(stepIndex: 2, dependsOnStep: nil, action: apply(stalePane, to: destination)),
            .init(stepIndex: 3, dependsOnStep: 2, action: apply(dependentPane, to: destination)),
            .init(stepIndex: 4, dependsOnStep: nil, action: apply(lastPane, to: destination)),
        ])

        let receipt = try await broker.submitOrAwaitApproval(
            .init(
                correlationId: UUIDv7.generate(), payload: Data("ordered actions".utf8),
                requester: .init(claim: nil, originPaneId: nil, sessionKey: nil, label: "test requester"),
                prompt: .init(
                    defaultScope: .workspace(workspaceId), offersWholeAppScope: false,
                    actions: [
                        .init(method: "pane.start", destination: stalePane.uuidString, summary: "Start a terminal")
                    ])),
            onPending: { prompt, _ in
                await destination.remove(stalePane)
                do {
                    let decision = try await broker.resolve(requestId: prompt.requestId, decision: .approveOnce)
                    if decision != .approveOnce { await broker.shutdown() }
                } catch {
                    Issue.record("The approval callback could not resolve the pending request")
                    await broker.shutdown()
                }
            },
            execute: {
                let entries = await IPCActionBatchExecutor.execute(batch)
                return try JSONRPCCodec.encodeJSONValue(entries)
            })
        await broker.shutdown()

        let entries = try JSONDecoder().decode(
            [IPCActionEntryOutcome].self, from: JSONEncoder().encode(receipt.result))
        #expect(
            entries == [
                .applied(summary: "Started terminal", createdPaneId: firstPane),
                .skippedStale(targetId: stalePane.uuidString, reason: .targetStale),
                .dependencySkipped(dependsOnStep: 2),
                .applied(summary: "Started terminal", createdPaneId: lastPane),
            ])
        #expect(await destination.appliedPaneIds == [firstPane, lastPane])
        #expect(notice.withLock { $0 } == [receipt.result])
    }

    @Test("A timed grant still requires a fresh review before stopping a specific live daemon")
    func coveringGrantCannotBypassLiveStopDisclosure() {
        let workspaceId = UUIDv7.generate()
        let paneId = UUIDv7.generate()
        let ordinary = IPCReviewedActionTarget(
            workspaceId: workspaceId, targetId: paneId,
            preview: .init(method: "pane.restore", destination: paneId.uuidString, summary: "Restore terminal"))
        let liveStop = IPCReviewedActionTarget(
            workspaceId: workspaceId, targetId: paneId,
            preview: .init(
                method: "pane.restore", destination: paneId.uuidString, summary: "Restart terminal",
                stopsLiveDaemon: true))
        #expect(AppIPCBuiltInMethodRegistrations.actionReviewPrompt(targets: [ordinary], coveringGrant: true) == nil)
        let review = AppIPCBuiltInMethodRegistrations.actionReviewPrompt(
            targets: [ordinary, liveStop], coveringGrant: true)
        #expect(review?.actions == [ordinary.preview, liveStop.preview])
        #expect(review?.defaultScope == .workspace(workspaceId))
    }

    private func apply(_ paneId: UUID, to destination: BatchDestination) -> IPCPreparedAction {
        IPCPreparedAction(targets: []) { [destination] in await destination.apply(paneId) }
    }
}

private actor BatchDestination {
    private var removedPaneIds = Set<UUID>()
    private(set) var appliedPaneIds: [UUID] = []

    func remove(_ paneId: UUID) {
        removedPaneIds.insert(paneId)
    }

    func apply(_ paneId: UUID) -> [IPCActionEntryOutcome] {
        guard !removedPaneIds.contains(paneId) else {
            return [.skippedStale(targetId: paneId.uuidString, reason: .targetStale)]
        }
        appliedPaneIds.append(paneId)
        return [.applied(summary: "Started terminal", createdPaneId: paneId)]
    }
}
