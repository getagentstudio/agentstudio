import AgentStudioInfrastructure
import Foundation
import Testing

@testable import AgentStudioCore

@Suite("Native requests without panes")
struct PaneContextNativeRequestTests {
    @Test("a request opens with no pane and appears in the global pending snapshot")
    func panelessOpenAppearsInSnapshot() async throws {
        try await withNativeRequestService { fixture, service, _ in
            let connection = try await beginNativeConnection(service)
            let draft = nativeDraft(nativeKey(connection), body: "Run the migration?")
            let record = try await openNativeCreated(service, draft)

            #expect(record.key == draft.key)
            #expect(record.body == "Run the migration?")
            #expect(record.paneAssociation == nil)
            #expect(record.state == .open)
            #expect(record.createdAt == fixture.time.now)
            #expect(try await nativePending(service) == [record])
            #expect(try await nativePending(service, paneId: fixture.paneId).isEmpty)
        }
    }

    @Test("one connection holds independent conversations and requests; integer 0 and string \"0\" differ")
    func independentIdentitiesOnOneConnection() async throws {
        try await withNativeRequestService { fixture, service, _ in
            let connection = try await beginNativeConnection(service)
            let keys = [
                nativeKey(connection, conversation: "a", request: .integer(0)),
                nativeKey(connection, conversation: "a", request: .string("0")),
                nativeKey(connection, conversation: "b", request: .integer(0)),
                nativeKey(connection, conversation: "a", request: .callback(UUIDv7.generate())),
            ]
            var records: [NativeRequestRecord] = []
            for key in keys {
                // Distinct creation instants make the snapshot's createdAt order observable.
                fixture.time.shiftWallTime(by: 1)
                records.append(try await openNativeCreated(service, nativeDraft(key, body: "Body \(records.count)")))
            }

            #expect(Set(records.map(\.id)).count == keys.count)
            #expect(try await nativePending(service).map(\.key) == keys)
            #expect(await service.resolveNativeRequest(key: keys[0]) == .changed(records[0].with(state: .resolved)))
            #expect(try await nativePending(service).map(\.key) == Array(keys.dropFirst()))
        }
    }

    @Test("an identical replay returns the current record, including a terminal tombstone; changed intent conflicts")
    func duplicateAndConflictingReplay() async throws {
        try await withNativeRequestService { _, service, _ in
            let connection = try await beginNativeConnection(service)
            let draft = nativeDraft(nativeKey(connection), form: .freeText(placeholder: "Why?"))
            let record = try await openNativeCreated(service, draft)

            #expect(await service.openNativeRequest(draft) == .existing(record))
            let changedBody = nativeDraft(draft.key, body: "Different body", form: draft.form)
            #expect(await service.openNativeRequest(changedBody) == .refused(.conflict))
            let changedForm = nativeDraft(draft.key, body: draft.body, form: .approval)
            #expect(await service.openNativeRequest(changedForm) == .refused(.conflict))

            let resolved = record.with(state: .resolved)
            #expect(await service.resolveNativeRequest(key: draft.key) == .changed(resolved))
            #expect(await service.resolveNativeRequest(key: draft.key) == .existing(resolved))
            #expect(await service.openNativeRequest(draft) == .existing(resolved))
            #expect(try await nativePending(service).isEmpty, "A replay must never reopen a resolved request")
        }
    }

    @Test("an app answer is a candidate until the provider resolves; the callback receives the app answer")
    func appSubmissionThenNativeResolution() async throws {
        try await withNativeRequestService { _, service, _ in
            let connection = try await beginNativeConnection(service)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key))
            let answer = AskAnswerValue.decision(.approve, reason: "Reviewed")

            let submitted = record.with(state: .submitted(answer))
            #expect(await service.submitNativeRequestAnswer(id: record.id, value: answer) == .changed(submitted))
            #expect(try await nativePending(service) == [submitted], "A submitted answer is still pending")
            #expect(
                await service.submitNativeRequestAnswer(id: record.id, value: .decision(.deny, reason: nil))
                    == .refused(.alreadySubmitted))
            #expect(await service.waitForNativeRequestDecision(id: record.id, key: key) == .answer(answer))

            #expect(await service.resolveNativeRequest(key: key) == .changed(record.with(state: .resolved)))
            #expect(try await nativePending(service).isEmpty)
            #expect(
                await service.waitForNativeRequestDecision(id: record.id, key: key) == .answer(answer),
                "Native resolution never replaces the earlier app submission returned to the callback")
        }
    }

    @Test("a provider resolution first wakes the callback as resolved and refuses a later app answer")
    func nativeResolutionThenRejectedAnswer() async throws {
        try await withNativeRequestService { _, service, _ in
            let connection = try await beginNativeConnection(service)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key))

            #expect(await service.resolveNativeRequest(key: key) == .changed(record.with(state: .resolved)))
            #expect(
                await service.submitNativeRequestAnswer(id: record.id, value: .decision(.approve, reason: nil))
                    == .refused(.notPending))
            #expect(await service.waitForNativeRequestDecision(id: record.id, key: key) == .resolved)
        }
    }

    @Test("interrupting a connection retires only its lease and requests and refuses any resurrection")
    func connectionRetirementIsolatesAndPreventsResurrection() async throws {
        try await withNativeRequestService { _, service, _ in
            let first = try await beginNativeConnection(service)
            let second = try await beginNativeConnection(service)
            let firstDraft = nativeDraft(nativeKey(first, conversation: "shared", request: .integer(7)))
            let secondDraft = nativeDraft(nativeKey(second, conversation: "shared", request: .integer(7)))
            let firstRecord = try await openNativeCreated(service, firstDraft)
            let secondRecord = try await openNativeCreated(service, secondDraft)

            #expect(await service.interruptNativeRequestConnection(connectionId: first) == .retired)
            #expect(await service.interruptNativeRequestConnection(connectionId: first) == .retired)
            #expect(try await nativePending(service) == [secondRecord])
            #expect(
                await service.waitForNativeRequestDecision(id: firstRecord.id, key: firstDraft.key) == .interrupted)
            #expect(await service.openNativeRequest(firstDraft) == .refused(.retiredConnection))
            let freshOnRetired = nativeDraft(nativeKey(first, conversation: "shared", request: .integer(8)))
            #expect(await service.openNativeRequest(freshOnRetired) == .refused(.retiredConnection))
            #expect(
                await service.beginNativeRequestConnection(connectionId: first, provider: nativeTestProvider)
                    == .refused(.retiredConnection))
            #expect(
                await service.submitNativeRequestAnswer(id: firstRecord.id, value: .decision(.approve, reason: nil))
                    == .refused(.notPending))

            let answer = AskAnswerValue.decision(.deny, reason: nil)
            #expect(
                await service.submitNativeRequestAnswer(id: secondRecord.id, value: answer)
                    == .changed(secondRecord.with(state: .submitted(answer))))
        }
    }

    @Test("leases require the registered provider; repeating an active lease is idempotent")
    func leaseAdmission() async throws {
        try await withNativeRequestService { _, service, _ in
            let connection = try await beginNativeConnection(service)
            #expect(
                await service.beginNativeRequestConnection(connectionId: connection, provider: nativeTestProvider)
                    == .active)
            #expect(
                await service.beginNativeRequestConnection(connectionId: connection, provider: "claude")
                    == .refused(.wrongConnection))
            #expect(
                await service.beginNativeRequestConnection(connectionId: UUIDv7.generate(), provider: "")
                    == .refused(.invalidInput))
            let wrongProvider = nativeDraft(nativeKey(connection, provider: "claude"))
            #expect(await service.openNativeRequest(wrongProvider) == .refused(.wrongConnection))
            let unknownLease = nativeDraft(nativeKey(UUIDv7.generate()))
            #expect(await service.openNativeRequest(unknownLease) == .refused(.wrongConnection))
            #expect(
                await service.interruptNativeRequestConnection(connectionId: UUIDv7.generate())
                    == .refused(.notFound))
            #expect(await service.resolveNativeRequest(key: nativeKey(connection)) == .refused(.notFound))
            #expect(
                await service.submitNativeRequestAnswer(id: .generateUUIDv7(), value: .text("x"))
                    == .refused(.notFound))
        }
    }

    @Test("the ordinary ask limits apply, and the open-ask cap is per connection and ignores terminal replays")
    func existingLimitsApply() async throws {
        try await withNativeRequestService { _, service, _ in
            let connection = try await beginNativeConnection(service)
            let oversized = String(repeating: "x", count: AppPolicies.PaneContext.maximumBodyBytes + 1)
            #expect(
                await service.openNativeRequest(nativeDraft(nativeKey(connection), body: oversized))
                    == .refused(.tooLarge(.body)))
            let emptyChoice = AskForm.choice(options: [], allowsMultiple: false)
            #expect(
                await service.openNativeRequest(nativeDraft(nativeKey(connection), form: emptyChoice))
                    == .refused(.invalidInput))

            let cap = AppPolicies.PaneContext.maximumOpenAsks
            var drafts: [NativeRequestDraft] = []
            var records: [NativeRequestRecord] = []
            for number in 0..<cap {
                let draft = nativeDraft(nativeKey(connection, request: .integer(Int64(number))))
                records.append(try await openNativeCreated(service, draft))
                drafts.append(draft)
            }
            let overflow = nativeDraft(nativeKey(connection, request: .integer(Int64(cap))))
            #expect(await service.openNativeRequest(overflow) == .refused(.tooLarge(.openAsks)))
            let other = try await beginNativeConnection(service)
            _ = try await openNativeCreated(service, nativeDraft(nativeKey(other)))

            let resolved = records[0].with(state: .resolved)
            #expect(await service.resolveNativeRequest(key: drafts[0].key) == .changed(resolved))
            #expect(
                await service.openNativeRequest(drafts[0]) == .existing(resolved),
                "A terminal replay returns its tombstone without consuming capacity")
            _ = try await openNativeCreated(service, overflow)
            #expect(await service.openNativeRequest(drafts[0]) == .existing(resolved))
        }
    }
}
