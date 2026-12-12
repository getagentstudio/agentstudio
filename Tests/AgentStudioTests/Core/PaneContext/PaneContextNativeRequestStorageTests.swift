import AgentStudioInfrastructure
import Foundation
import GRDB
import Testing

@testable import AgentStudioCore

struct NativeRequestFormCase: Sendable, CustomTestStringConvertible {
    let name: String
    let form: AskForm
    let answer: AskAnswerValue
    var testDescription: String { name }
}

private func choiceForm(multiple: Bool) throws -> AskForm {
    .choice(
        options: [
            AskChoice(id: try AskChoiceId("keep"), label: "Keep"),
            AskChoice(id: try AskChoiceId("drop"), label: "Drop"),
        ],
        allowsMultiple: multiple)
}

private func elicitationForm() -> AskForm {
    let text = ElicitationStringConstraints(choices: nil, minLength: 1, maxLength: 20, format: nil)
    func string(_ format: ElicitationStringFormat) -> ElicitationPropertyType {
        .string(ElicitationStringConstraints(choices: nil, minLength: nil, maxLength: nil, format: format))
    }
    return .elicitation(
        ElicitationSchema(
            properties: [
                ElicitationProperty(name: "name", title: "Name", description: "Who", type: .string(text)),
                ElicitationProperty(name: "email", title: nil, description: nil, type: string(.email)),
                ElicitationProperty(name: "site", title: nil, description: nil, type: string(.uri)),
                ElicitationProperty(name: "day", title: nil, description: nil, type: string(.date)),
                ElicitationProperty(
                    name: "tier", title: nil, description: nil,
                    type: .string(
                        ElicitationStringConstraints(choices: ["a", "b"], minLength: nil, maxLength: nil, format: nil))),
                ElicitationProperty(
                    name: "ratio", title: nil, description: nil,
                    type: .number(ElicitationNumberConstraints(minimum: 0, maximum: 1.5))),
                ElicitationProperty(
                    name: "count", title: nil, description: nil,
                    type: .integer(ElicitationNumberConstraints(minimum: 1, maximum: nil))),
                ElicitationProperty(name: "ok", title: nil, description: nil, type: .boolean),
            ],
            required: ["name", "ok"]))
}

private func nativeFormCases() throws -> [NativeRequestFormCase] {
    [
        .init(name: "approve with reason", form: .approval, answer: .decision(.approve, reason: "Reviewed")),
        .init(name: "deny without reason", form: .approval, answer: .decision(.deny, reason: nil)),
        .init(
            name: "single choice", form: try choiceForm(multiple: false), answer: .choices([try AskChoiceId("drop")])),
        .init(
            name: "multiple choice", form: try choiceForm(multiple: true),
            answer: .choices([try AskChoiceId("drop"), try AskChoiceId("keep")])),
        .init(name: "free text with placeholder", form: .freeText(placeholder: "Why?"), answer: .text("Because")),
        .init(name: "free text without placeholder", form: .freeText(placeholder: nil), answer: .text("")),
        .init(
            name: "elicitation", form: elicitationForm(),
            answer: .form(
                ElicitationValues(properties: [
                    "name": .string("Ada"), "email": .string("ada@example.dev"), "site": .string("https://a.dev"),
                    "day": .string("2026-12-11"), "tier": .string("b"), "ratio": .number(0.1),
                    "count": .integer(3), "ok": .boolean(false),
                ]))),
    ]
}

@Suite("Native request storage, restart and pane association")
struct PaneContextNativeRequestStorageTests {
    @Test("verified native requests populate pane detail and Needs you counts; global-only requests do not")
    func paneDetailAndAttention() async throws {
        try await withNativeRequestService { fixture, service, _ in
            let connection = try await beginNativeConnection(service)
            let pane = NativeRequestPaneAssociation(
                paneId: fixture.paneId,
                bindingGeneration: try fixture.bindingGenerationId)
            let record = try await openNativeCreated(service, nativeDraft(nativeKey(connection), association: pane))
            _ = try await openNativeCreated(service, nativeDraft(nativeKey(connection, request: .integer(2))))
            let display = try #require(await service.readDisplay(paneId: fixture.paneId))
            #expect(display.own.kinds.needsYou == 1)
            guard case .detail(let detail) = await service.readDetail(.init(paneId: fixture.paneId, page: .first))
            else {
                Issue.record("The current pane must remain readable")
                return
            }
            #expect(detail.nativeRequests == [record])
            let before = await service.invalidationGenerations(for: [fixture.paneId])
            _ = await service.submitNativeRequestAnswer(id: record.id, value: .decision(.approve, reason: nil))
            #expect(await service.readDisplay(paneId: fixture.paneId)?.own.kinds.needsYou == 0)
            let after = await service.invalidationGenerations(for: [fixture.paneId])
            #expect((after[fixture.paneId] ?? 0) > (before[fixture.paneId] ?? 0))
            _ = await service.resolveNativeRequest(key: record.key)
            guard case .detail(let resolved) = await service.readDetail(.init(paneId: fixture.paneId, page: .first))
            else {
                Issue.record("The resolved pane must remain readable")
                return
            }
            #expect(resolved.nativeRequests.isEmpty)
        }
    }

    @Test("every supported form and answer round-trips through SQLite", arguments: try nativeFormCases())
    func formAndAnswerRoundTrip(_ input: NativeRequestFormCase) async throws {
        try await withNativeRequestService { fixture, service, _ in
            let connection = try await beginNativeConnection(service)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key, reason: .question, form: input.form))
            #expect(try await nativePending(service) == [record])
            #expect(record.form == input.form)

            let submitted = record.with(state: .submitted(input.answer))
            #expect(await service.submitNativeRequestAnswer(id: record.id, value: input.answer) == .changed(submitted))
            #expect(try await nativePending(service) == [submitted])

            let restarted = makeNativeRequestService(
                fixture, access: NativeRequestTestSQLiteAccess(base: fixture.sqliteAccess))
            let decision = await restarted.waitForNativeRequestDecision(id: record.id, key: key)
            await restarted.stop()
            #expect(decision == .answer(input.answer), "A decoded answer survives a fresh owner read")
        }
    }

    @Test("an answer that does not satisfy the request's form is refused and the request stays open")
    func invalidAnswerRefusal() async throws {
        try await withNativeRequestService { _, service, _ in
            let connection = try await beginNativeConnection(service)
            let approval = try await openNativeCreated(service, nativeDraft(nativeKey(connection)))
            let choice = try await openNativeCreated(
                service, nativeDraft(nativeKey(connection, request: .integer(2)), form: try choiceForm(multiple: false))
            )

            #expect(
                await service.submitNativeRequestAnswer(id: approval.id, value: .text("yes"))
                    == .refused(.invalidAnswer(.formMismatch)))
            let unknown = try AskChoiceId("other")
            #expect(
                await service.submitNativeRequestAnswer(id: choice.id, value: .choices([unknown]))
                    == .refused(.invalidAnswer(.unknownChoice(unknown))))
            #expect(
                await service.submitNativeRequestAnswer(
                    id: choice.id, value: .choices([try AskChoiceId("keep"), try AskChoiceId("drop")]))
                    == .refused(.invalidAnswer(.choiceCount)))
            let pending = try await nativePending(service)
            #expect(pending.count == 2)
            #expect(pending.allSatisfy { $0.state == .open })
        }
    }

    @Test("a restarted owner retires old leases and interrupts their requests; nothing can be recreated on them")
    func restartRetiresOldLeases() async throws {
        try await withNativeRequestService { fixture, service, access in
            let connection = try await beginNativeConnection(service)
            let draft = nativeDraft(nativeKey(connection))
            let record = try await openNativeCreated(service, draft)
            // The previous owner ends without settling, as a crash would leave it.
            await access.failWrites()
            await service.stop()

            let restarted = makeNativeRequestService(
                fixture, access: NativeRequestTestSQLiteAccess(base: fixture.sqliteAccess))
            do {
                #expect(try await nativePending(restarted).isEmpty)
                #expect(await restarted.waitForNativeRequestDecision(id: record.id, key: draft.key) == .interrupted)
                #expect(await restarted.openNativeRequest(draft) == .refused(.retiredConnection))
                #expect(
                    await restarted.beginNativeRequestConnection(connectionId: connection, provider: nativeTestProvider)
                        == .refused(.retiredConnection))
                await restarted.stop()
            } catch {
                await restarted.stop()
                throw error
            }
        }
    }

    @Test("an admitted, current pane association is kept; a stale or retired one is dropped without refusing")
    func associationAdmission() async throws {
        try await withNativeRequestService { fixture, service, _ in
            let connection = try await beginNativeConnection(service)
            let current = NativeRequestPaneAssociation(
                paneId: fixture.paneId, bindingGeneration: try fixture.bindingGenerationId)
            let stale = NativeRequestPaneAssociation(paneId: fixture.paneId, bindingGeneration: UUIDv7.generate())
            let unknownPane = NativeRequestPaneAssociation(
                paneId: .generateUUIDv7(), bindingGeneration: try fixture.bindingGenerationId)

            let kept = try await openNativeCreated(
                service, nativeDraft(nativeKey(connection, request: .integer(1)), association: current))
            let droppedStale = try await openNativeCreated(
                service, nativeDraft(nativeKey(connection, request: .integer(2)), association: stale))
            let droppedUnknown = try await openNativeCreated(
                service, nativeDraft(nativeKey(connection, request: .integer(3)), association: unknownPane))

            #expect(kept.paneAssociation == current)
            #expect(droppedStale.paneAssociation == nil)
            #expect(droppedUnknown.paneAssociation == nil)
            #expect(try await nativePending(service, paneId: fixture.paneId) == [kept])
            #expect(Set(try await nativePending(service).map(\.id)) == [kept.id, droppedStale.id, droppedUnknown.id])
        }
    }

    @Test("pane replacement and deletion remove only the pane projection; the global request and decision live on")
    func paneReplacementAndDeletionKeepGlobalRequest() async throws {
        try await withNativeRequestService { fixture, service, _ in
            let connection = try await beginNativeConnection(service)
            let original = NativeRequestPaneAssociation(
                paneId: fixture.paneId, bindingGeneration: try fixture.bindingGenerationId)
            let key = nativeKey(connection)
            let record = try await openNativeCreated(service, nativeDraft(key, association: original))
            #expect(try await nativePending(service, paneId: fixture.paneId) == [record])

            let replacement = AgentMessageSender.session(
                provider: try BridgeAgentProviderName("codex"),
                sessionRef: try BridgeAgentSessionRef("session-\(UUIDv7.generate())"),
                bindingGeneration: UUIDv7.generate())
            try await fixture.bind(replacement)
            #expect(try await nativePending(service, paneId: fixture.paneId).isEmpty)
            #expect(try await nativePending(service) == [record])
            let reopened = await service.openNativeRequest(
                nativeDraft(nativeKey(connection, request: .integer(2)), association: original))
            #expect(try requireNativeCreated(reopened).paneAssociation == nil, "A replaced binding grants nothing")

            fixture.membership.removePane(fixture.paneId)
            service.retire([fixture.paneId])
            await service.purgeRetired()
            #expect(try await nativePending(service, paneId: fixture.paneId).isEmpty)
            #expect(try await nativePending(service).map(\.id).contains(record.id))

            let answer = AskAnswerValue.decision(.approve, reason: nil)
            #expect(
                await service.submitNativeRequestAnswer(id: record.id, value: answer)
                    == .changed(record.with(state: .submitted(answer))))
            #expect(await service.waitForNativeRequestDecision(id: record.id, key: key) == .answer(answer))
        }
    }

    @Test("the native migration seeds one revision row and leaves legacy pane tables intact")
    func migrationCreatesNativeTables() throws {
        let queue = try SQLiteDatabaseFactory.makeInMemoryQueue()
        defer { try? queue.close() }
        try WorkspaceLocalMigrations.migrate(queue)
        try WorkspaceLocalMigrations.migrate(queue)

        let tables = try queue.read { database in
            try ["native_request_connection", "native_request", "pane_request", "pane_retirement"].filter {
                try !database.tableExists($0)
            }
        }
        let revision = try queue.read { try PaneContextNativeRequestStorage.revision($0) }
        #expect(tables.isEmpty, "Missing tables: \(tables)")
        #expect(revision == 0)
    }
}
