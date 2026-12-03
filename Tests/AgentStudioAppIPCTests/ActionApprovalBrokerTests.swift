import AgentStudioAppIPC
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestHarness
import AgentStudioTestSupport
import Foundation
import Synchronization
import Testing

@Suite("IPC action approval broker")
struct ActionApprovalBrokerTests {
    @Test("Retirement and shutdown publish cancellation without executing the action", arguments: [false, true])
    func pendingCancellationPublishesTypedNotice(shutsDown: Bool) async throws {
        let cancellations = Mutex<[UUID: UUID]>([:])
        let executeCount = Mutex(0)
        let fixture = ApprovalFixture(actionDidSettle: { settlement in
            if case .cancelled(let requestId, let correlationId) = settlement {
                cancellations.withLock { $0[correlationId] = requestId }
            }
        })
        let request = fixture.startApprovalSettlement(fixture.submission()) {
            executeCount.withLock { $0 += 1 }
            return .null
        }
        do {
            let prompt = try await fixture.firstPrompt()
            if shutsDown {
                await fixture.broker.shutdown()
            } else {
                await fixture.broker.retire(originPaneId: fixture.originPaneId)
            }
            #expect(await request.value.failureReason == .cancelled)
            #expect(cancellations.withLock { $0 } == [fixture.correlationId: prompt.requestId])
            #expect(executeCount.withLock { $0 } == 0)
        } catch {
            await fixture.broker.shutdown()
            _ = await request.value
            throw error
        }
        await fixture.broker.shutdown()
    }

    @Test(arguments: [false, true])
    func pendingProgressIsSentOnceAndRevocationPreservesTheInFlightAction(revokesGrant: Bool) async throws {
        let fixture = ApprovalFixture()
        let progress = HeldStep<Int>("connection's approval progress write")
        let executing = HeldStep<Void>("approved action entered its executor")
        let request = fixture.startApprovalSettlement(
            fixture.submission(waitSeconds: 45),
            onPending: { _, seconds in try? await progress.arrive(seconds) },
            onReturn: {
                executing.retire()
                progress.retire()
            },
            execute: {
                try await executing.arrive(())
                return .string("completed")
            }
        )
        do {
            let prompt = try await fixture.firstPrompt()
            let progressSeconds = try await progress.firstArrival()
            try #require(progressSeconds == 45)
            progress.release()
            let decision = IPCApprovalDecision.allowForWindow(
                durationSeconds: 300, scope: .workspace(fixture.workspaceId))
            let resolved = try await fixture.broker.resolve(requestId: prompt.requestId, decision: decision)
            try #require(resolved == decision)
            try await executing.firstArrival()
            let grants = await fixture.ledger.activeGrants()
            let grant = try #require(grants.first)
            #expect(grants.count == 1)
            if revokesGrant {
                await fixture.ledger.revoke(grantId: grant.grantId)
                #expect(
                    !(await fixture.ledger.hasActiveGrant(
                        for: grant.sessionKey, workspaceIds: [fixture.workspaceId])))
            }

            executing.release()
            let receipt = try await request.value.get()
            #expect(receipt.result == .string("completed"))
            #expect(receipt.grantExpiresAt == grant.expiresAt)
            if revokesGrant {
                #expect(receipt.sessionGrantToken == nil)
            } else {
                let token = try #require(receipt.sessionGrantToken)
                #expect(
                    await fixture.ledger.authenticate(token: token, claim: fixture.requester().claim)?.grant == grant)
                let replay = try await fixture.broker.submitOrAwaitApproval(fixture.submission()) { .null }
                #expect(replay.result == receipt.result)
                #expect(replay.sessionGrantToken == nil)
            }
            #expect(progress.recordedArrivals == [45])
        } catch {
            executing.retire()
            progress.retire()
            request.cancel()
            await fixture.broker.shutdown()
            _ = await request.value
            throw error
        }
        await fixture.broker.shutdown()
    }

    @Test
    func aDisconnectedCallerCanRecoverTheSingleExecutionReceipt() async throws {
        let fixture = ApprovalFixture()
        let executionCount = Mutex(0)
        let submission = fixture.submission()
        let disconnected = fixture.startApprovalSettlement(submission) {
            executionCount.withLock { $0 += 1 }
            return .string("first")
        }
        do {
            let prompt = try await fixture.firstPrompt()
            disconnected.cancel()
            #expect(await disconnected.value.isFailure(CancellationError.self))

            let changedPayload = fixture.submission(payload: "changed")
            await #expect(throws: ActionApprovalBroker.Refusal.conflictingCorrelationId) {
                try await fixture.broker.submitOrAwaitApproval(changedPayload) { .string("unexpected") }
            }
            let sibling = fixture.requester(sessionId: "other-thread")
            #expect(await fixture.broker.status(correlationId: fixture.correlationId, requester: sibling) == nil)
            #expect(await fixture.broker.pendingPrompts().map(\.requestId) == [prompt.requestId])

            let resolved = try await fixture.broker.resolve(requestId: prompt.requestId, decision: .approveOnce)
            try #require(resolved == .approveOnce)
            let repeatDecision = try await fixture.broker.resolve(
                requestId: prompt.requestId, decision: .allowForWindow(durationSeconds: 300, scope: .app))
            #expect(repeatDecision == .approveOnce)

            let replay = try await fixture.broker.submitOrAwaitApproval(submission) {
                executionCount.withLock { $0 += 1 }
                return .string("second")
            }
            #expect(replay.requestId == prompt.requestId)
            #expect(replay.result == .string("first"))
            #expect(replay.sessionGrantToken == nil)
            #expect(executionCount.withLock { $0 } == 1)
        } catch {
            disconnected.cancel()
            await fixture.broker.shutdown()
            _ = await disconnected.value
            throw error
        }
        await fixture.broker.shutdown()
    }

    @Test(arguments: [false, true])
    func denialOrTimeoutSettlesWithoutDispatch(expires: Bool) async throws {
        let fixture = ApprovalFixture()
        let executeCount = Mutex(0)
        let submission = fixture.submission(waitSeconds: 10)
        let request = fixture.startApprovalSettlement(submission) {
            executeCount.withLock { $0 += 1 }
            return .null
        }
        do {
            let prompt = try await fixture.firstPrompt()
            if expires {
                fixture.clock.advance(by: .seconds(10))
                // At the deadline, an owner click is too late even if the expiry wake has not run.
                let decision = try await fixture.broker.resolve(requestId: prompt.requestId, decision: .approveOnce)
                try #require(decision == .expired)
            } else {
                let denial = IPCApprovalDecision.deny(reason: nil)
                let decision = try await fixture.broker.resolve(requestId: prompt.requestId, decision: denial)
                try #require(decision == denial)
            }
            let refusal: ActionApprovalBroker.Refusal = expires ? .approvalExpired : .approvalDenied
            #expect(await request.value.failureReason == refusal)
            let status = await fixture.broker.status(
                correlationId: fixture.correlationId, requester: fixture.requester())
            guard case .settled(let requestId, let result) = status else {
                Issue.record("Expected the original request to settle after refusal")
                await fixture.broker.shutdown()
                return
            }
            #expect(requestId == prompt.requestId)
            #expect(result.failureReason == refusal)
            #expect(executeCount.withLock { $0 } == 0)
        } catch {
            request.cancel()
            await fixture.broker.shutdown()
            _ = await request.value
            throw error
        }
        await fixture.broker.shutdown()
    }

    @Test("Allowing for 1 hour mints a 3600-second grant while unsupported durations are rejected")
    func oneHourTimedGrantAndUnsupportedDurationRejection() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fixture = ApprovalFixture(wallNow: { now })
        let request = fixture.startApprovalSettlement(fixture.submission()) { .string("ok") }
        do {
            let prompt = try await fixture.firstPrompt()
            await #expect(throws: ActionApprovalBroker.Refusal.invalidDecision) {
                try await fixture.broker.resolve(
                    requestId: prompt.requestId,
                    decision: .allowForWindow(durationSeconds: 600, scope: .workspace(fixture.workspaceId)))
            }
            let decision = try await fixture.broker.resolve(
                requestId: prompt.requestId,
                decision: .allowForWindow(durationSeconds: 3600, scope: .workspace(fixture.workspaceId)))
            #expect(decision == .allowForWindow(durationSeconds: 3600, scope: .workspace(fixture.workspaceId)))
            let receipt = try await request.value.get()
            #expect(receipt.grantExpiresAt == now.addingTimeInterval(3600))
            let grants = await fixture.ledger.activeGrants()
            #expect(grants.count == 1)
            #expect(grants.first?.expiresAt == now.addingTimeInterval(3600))
        } catch {
            request.cancel()
            await fixture.broker.shutdown()
            _ = await request.value
            throw error
        }
        await fixture.broker.shutdown()
    }
}

private struct ApprovalFixture: Sendable {
    private enum Event: Sendable {
        case prompt(IPCApprovalPromptModel)
        case requestReturned
    }

    let broker: ActionApprovalBroker
    let ledger: IPCTimedGrantLedger
    let clock = TestPushClock()
    let workspaceId = UUIDv7.generate()
    let correlationId = UUIDv7.generate()
    let originPaneId = UUIDv7.generate()
    private let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation

    init(
        wallNow: @escaping @Sendable () -> Date = { Date() },
        actionDidSettle: @escaping @Sendable (ActionApprovalBroker.Settlement) -> Void = { _ in }
    ) {
        let (events, continuation) = AsyncStream.makeStream(of: Event.self)
        self.events = events
        self.continuation = continuation
        ledger = IPCTimedGrantLedger(clock: clock, wallNow: wallNow)
        broker = ActionApprovalBroker(
            grantLedger: ledger, clock: clock,
            pendingPromptsDidChange: { prompts in
                for prompt in prompts { continuation.yield(.prompt(prompt)) }
            }, actionDidSettle: actionDidSettle)
    }

    func requester(sessionId: String = "thread") -> ActionApprovalBroker.Requester {
        ActionApprovalBroker.Requester(
            claim: IPCSessionClaim(provider: "codex", sessionId: sessionId),
            originPaneId: originPaneId, sessionKey: nil, label: "Codex")
    }

    func submission(payload: String = "exact", waitSeconds: Int? = nil) -> ActionApprovalBroker.Submission {
        ActionApprovalBroker.Submission(
            correlationId: correlationId, payload: Data(payload.utf8), requester: requester(),
            prompt: .init(
                defaultScope: .workspace(workspaceId), offersWholeAppScope: false,
                actions: [.init(method: "terminal.send", destination: "Target pane", summary: "Send input")]),
            waitSeconds: waitSeconds)
    }

    func startApprovalSettlement(
        _ submission: ActionApprovalBroker.Submission,
        onPending: (@Sendable (IPCApprovalPromptModel, Int) async -> Void)? = nil,
        onReturn: @escaping @Sendable () -> Void = {},
        execute: @escaping @Sendable () async throws -> JSONValue
    ) -> Task<Result<ActionApprovalBroker.Receipt, any Error>, Never> {
        Task {
            defer {
                continuation.yield(.requestReturned)
                onReturn()
            }
            do {
                return .success(
                    try await broker.submitOrAwaitApproval(submission, onPending: onPending, execute: execute))
            } catch {
                return .failure(error)
            }
        }
    }

    func firstPrompt() async throws -> IPCApprovalPromptModel {
        var iterator = events.makeAsyncIterator()
        guard case .prompt(let prompt) = await iterator.next() else { throw FixtureError.requestEndedBeforePrompt }
        return prompt
    }

    private enum FixtureError: Error {
        case requestEndedBeforePrompt
    }
}

extension Result where Success == ActionApprovalBroker.Receipt, Failure == any Error {
    fileprivate var failureReason: ActionApprovalBroker.Refusal? {
        guard case .failure(let error) = self else { return nil }
        return error as? ActionApprovalBroker.Refusal
    }

    fileprivate func isFailure<Expected: Error>(_ expected: Expected.Type) -> Bool {
        guard case .failure(let error) = self else { return false }
        return error is Expected
    }
}
