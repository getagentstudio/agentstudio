import AgentStudioInfrastructure
import AgentStudioTestHarness
import Foundation
import GRDB
import Testing

@testable import AgentStudioCore

@Suite("Native request decision ordering, waits and snapshot publication")
struct PaneContextNativeRequestOrderingTests {
    @Test("a connection start held before its transaction cannot commit after service stop")
    func stopRejectsHeldConnectionStart() async throws {
        try await withNativeRequestService { fixture, service, access in
            _ = try await beginNativeConnection(service)
            let connectionId = UUIDv7.generate()
            let outcome = try await withHeldPaneContextWrite(
                fixture: fixture, name: "native connection transaction before service stop",
                operation: {
                    await service.beginNativeRequestConnection(connectionId: connectionId, provider: "codex")
                },
                whileHeld: { await service.stop() })
            #expect(outcome == .refused(.retiredConnection))
            let active = try await access.read { database in
                try Int.fetchOne(
                    database, sql: "SELECT COUNT(*) FROM native_request_connection WHERE status = 'active'")
            }
            #expect(active == 0)
        }
    }

    @Test("a held app submission loses to a provider resolution that commits first")
    func resolutionCommitsBeforeHeldSubmission() async throws {
        try await withNativeRequestService { fixture, service, _ in
            let connection = try await beginNativeConnection(service)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key))

            let submission = try await withHeldPaneContextWrite(
                fixture: fixture, name: "app submission before its transaction",
                operation: { await service.submitNativeRequestAnswer(id: record.id, value: .text("late")) },
                whileHeld: {
                    #expect(await service.resolveNativeRequest(key: key) == .changed(record.with(state: .resolved)))
                })

            #expect(submission == .refused(.notPending))
            #expect(await service.waitForNativeRequestDecision(id: record.id, key: key) == .resolved)
        }
    }

    @Test("a held provider resolution after a committed app submission keeps the app answer as the decision")
    func submissionCommitsBeforeHeldResolution() async throws {
        try await withNativeRequestService { fixture, service, _ in
            let connection = try await beginNativeConnection(service)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key, form: .freeText(placeholder: nil)))
            let answer = AskAnswerValue.text("first")

            let resolution = try await withHeldPaneContextWrite(
                fixture: fixture, name: "provider resolution before its transaction",
                operation: { await service.resolveNativeRequest(key: key) },
                whileHeld: {
                    #expect(
                        await service.submitNativeRequestAnswer(id: record.id, value: answer)
                            == .changed(record.with(state: .submitted(answer))))
                })

            #expect(resolution == .changed(record.with(state: .resolved)))
            #expect(await service.waitForNativeRequestDecision(id: record.id, key: key) == .answer(answer))
            #expect(try await nativePending(service).isEmpty)
        }
    }

    @Test("a waiter registered before its read receives a submission committed between the read and the wait")
    func waiterRegistersBeforeItsRead() async throws {
        try await withNativeRequestService { _, service, access in
            let connection = try await beginNativeConnection(service)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key, form: .freeText(placeholder: nil)))
            let answer = AskAnswerValue.text("between read and wait")

            let decision = try await withHeldNativeRead(
                access: access, name: "callback read observed an open request",
                operation: { await service.waitForNativeRequestDecision(id: record.id, key: key) },
                whileHeld: { _ in
                    let hasWaiter = await service.nativeDecisionWaiters[record.id]?.isEmpty == false
                    try #require(hasWaiter, "The callback must register before reading its state")
                    #expect(
                        await service.submitNativeRequestAnswer(id: record.id, value: answer)
                            == .changed(record.with(state: .submitted(answer))))
                })

            #expect(decision == .answer(answer))
            #expect(await service.nativeDecisionWaiters.isEmpty)
        }
    }

    @Test("a waiter holding the wrong key never reads another caller's answer")
    func wrongKeyCannotReadDecision() async throws {
        try await withNativeRequestService { _, service, access in
            let connection = try await beginNativeConnection(service)
            let other = try await beginNativeConnection(service)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key, form: .freeText(placeholder: nil)))
            let answer = AskAnswerValue.text("private")
            let wrongKeys = [
                nativeKey(other),
                nativeKey(connection, conversation: "conversation-2"),
                nativeKey(connection, request: .string("1")),
            ]

            for wrongKey in wrongKeys {
                let decision = try await withHeldNativeRead(
                    access: access, name: "wrong-key callback read",
                    operation: { await service.waitForNativeRequestDecision(id: record.id, key: wrongKey) },
                    whileHeld: { _ in
                        _ = await service.submitNativeRequestAnswer(id: record.id, value: answer)
                    })
                #expect(decision == .interrupted, "Key \(wrongKey) must not observe the answer")
            }
            #expect(await service.waitForNativeRequestDecision(id: record.id, key: key) == .answer(answer))
        }
    }

    @Test("cancelling a callback ends its wait without changing the request")
    func callbackCancellationEndsWait() async throws {
        try await withNativeRequestService { _, service, access in
            let connection = try await beginNativeConnection(service)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key))

            let decision = try await withHeldNativeRead(
                access: access, name: "cancelled callback read",
                operation: { await service.waitForNativeRequestDecision(id: record.id, key: key) },
                whileHeld: { task in task.cancel() })

            #expect(decision == .interrupted)
            #expect(await service.nativeDecisionWaiters.isEmpty)
            #expect(try await nativePending(service) == [record])
        }
    }

    @Test("service stop interrupts pending requests, wakes callbacks, and finishes snapshot streams")
    func stopEndsWaitsAndStreams() async throws {
        try await withNativeRequestService { _, service, access in
            let connection = try await beginNativeConnection(service)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key))
            let stream = await service.nativeRequestSnapshots()

            let decision = try await withHeldNativeRead(
                access: access, name: "callback read before stop",
                operation: { await service.waitForNativeRequestDecision(id: record.id, key: key) },
                whileHeld: { _ in await service.stop() })

            #expect(decision == .interrupted)
            let observed = await collectNativeSnapshots(stream)
            let last = try requireNativeSnapshot(try #require(observed.last))
            #expect(last.pending.isEmpty, "The final published state is the committed settlement")
            #expect(await service.waitForNativeRequestDecision(id: record.id, key: key) == .interrupted)
            #expect(await collectNativeSnapshots(await service.nativeRequestSnapshots()).isEmpty)
        }
    }

    @Test("a stop whose settlement cannot commit reports unavailable to callbacks and snapshot streams")
    func failingStopSettlementIsUnavailable() async throws {
        try await withNativeRequestService { _, service, access in
            let connection = try await beginNativeConnection(service)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key))
            let stream = await service.nativeRequestSnapshots()

            let decision = try await withHeldNativeRead(
                access: access, name: "callback read before failing stop",
                operation: { await service.waitForNativeRequestDecision(id: record.id, key: key) },
                whileHeld: { _ in
                    await access.failWrites()
                    await service.stop()
                })

            #expect(decision == .unavailable(.commitFailed))
            let observed = await collectNativeSnapshots(stream)
            #expect(observed.last == .unavailable(.commitFailed), "Storage failure is never an empty pending view")
        }
    }

    @Test("a held initial snapshot read cannot replace a newer committed revision")
    func lateInitialReadCannotReplaceNewerRevision() async throws {
        try await withNativeRequestService { _, service, access in
            let connection = try await beginNativeConnection(service)
            let stale = try requireNativeSnapshot(await service.nativeRequestsSnapshot())
            #expect(stale.pending.isEmpty)

            let stream = try await withHeldNativeRead(
                access: access, name: "initial native snapshot read",
                operation: { await service.nativeRequestSnapshots() },
                whileHeld: { _ in
                    _ = try await openNativeCreated(service, nativeDraft(nativeKey(connection)))
                })
            let current = try requireNativeSnapshot(await service.nativeRequestsSnapshot())
            #expect(current.pending.count == 1)

            var iterator = stream.makeAsyncIterator()
            let first = try requireNativeSnapshot(try #require(await iterator.next()))
            #expect(first == current, "The held initial read (revision \(stale.revision)) must be discarded")
            await service.stop()
            var remaining: [NativeRequestSnapshotOutcome] = []
            while let outcome = await iterator.next() { remaining.append(outcome) }
            for outcome in remaining {
                #expect(try requireNativeSnapshot(outcome).revision > first.revision)
            }
        }
    }

    @Test("a cancelled snapshot subscriber is unregistered")
    func cancelledSubscriberIsUnregistered() async throws {
        try await withNativeRequestService { _, service, _ in
            let connection = try await beginNativeConnection(service)
            let stream = await service.nativeRequestSnapshots()
            #expect(await service.nativeSnapshotSubscribers.count == 1)

            let consumer = Task { await collectNativeSnapshots(stream) }
            consumer.cancel()
            _ = await consumer.value
            #expect(await service.nativeSnapshotSubscribers.values.allSatisfy { $0.subscriber.isEnded })
            _ = try await openNativeCreated(service, nativeDraft(nativeKey(connection)))
            #expect(await service.nativeSnapshotSubscribers.isEmpty)
        }
    }

    @Test("per-subscriber delivery discards older revisions, suppresses equal views, and recovers after failure")
    func snapshotDeliveryRevisionGuard() {
        let channel = AsyncStream<NativeRequestSnapshotOutcome>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { channel.continuation.finish() }
        var delivery = PaneContextNativeSnapshotDelivery(
            subscriber: PaneContextNativeSnapshotSubscriber(continuation: channel.continuation))
        let record = NativeRequestRecord(
            id: .generateUUIDv7(), key: nativeKey(UUIDv7.generate()), body: "Body", reason: .approval,
            form: .approval, paneAssociation: nil, state: .open, createdAt: Date(timeIntervalSince1970: 1))

        let initial = delivery.admit(.available(NativeRequestsSnapshot(revision: 4, pending: [record])))
        let older = delivery.admit(.available(NativeRequestsSnapshot(revision: 3, pending: [])))
        let equalView = delivery.admit(.available(NativeRequestsSnapshot(revision: 5, pending: [record])))
        let superseded = delivery.admit(.available(NativeRequestsSnapshot(revision: 4, pending: [])))
        let failure = delivery.admit(.unavailable(.databaseUnavailable))
        let equalFailure = delivery.admit(.unavailable(.databaseUnavailable))
        let recovered = delivery.admit(.available(NativeRequestsSnapshot(revision: 5, pending: [record])))
        let changed = delivery.admit(.available(NativeRequestsSnapshot(revision: 6, pending: [])))
        #expect(initial)
        #expect(!older, "Older is stale")
        #expect(!equalView, "Equal view")
        #expect(!superseded, "Superseded")
        #expect(failure)
        #expect(!equalFailure, "Equal failure")
        #expect(recovered, "Recovered")
        #expect(changed)
    }
}
