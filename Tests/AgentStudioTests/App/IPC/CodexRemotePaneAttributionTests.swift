import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSessions
import Foundation
import Synchronization
import Testing

@testable import AgentStudio

@MainActor
@Suite("Remote Codex pane attribution", .serialized)
struct CodexRemotePaneAttributionTests {
    enum Route: Sendable, CaseIterable { case exact, cwd, ambiguous, unmatched }

    @Test(arguments: Route.allCases)
    func hookNeverCreditsHost(route: Route) async throws {
        try await withFixture { harness, source in
            let targetId = harness.sparePaneId
            let conversation = UUIDv7.generate().uuidString
            let cwd = "/tmp/model-workspace"
            let client = CodexRemoteClient(conversationId: route == .exact ? conversation : nil, cwd: cwd)
            source.set([client], on: targetId)
            if route == .ambiguous {
                let extra = harness.commandHarness.store.createPane(title: "Second remote client")
                harness.commandHarness.store.appendTab(Tab(paneId: extra.id))
                source.set([client], on: extra.id)
                try #require(
                    harness.appDelegate.appIPCSessionsPaneContextComposition != nil)
            }
            var fields = IPCSessionProviderEventFields()
            fields.cwd = route == .unmatched ? "/tmp/different" : cwd

            let result = try await harness.sessionEvent(
                params: .init(
                    handle: harness.boundPaneId.uuidString,
                    provider: .init(identifier: "codex", version: "0.170.0", mode: "cli"),
                    event: .init(
                        name: .sessionStart, conversationId: conversation, turnId: nil, requestId: nil, toolId: nil,
                        subagentId: nil, occurrenceId: UUIDv7.generate(), providerFields: fields),
                    correlationId: UUIDv7.generate()))

            let expected: IPCSessionEventDisposition = route == .exact || route == .cwd ? .admitted : .ignored
            #expect(result.disposition == expected)
            #expect(try await harness.sessionQuery(paneId: harness.boundPaneId).sourceHealth == .unbound)
            if expected == .admitted {
                #expect(result.paneId == targetId)
                #expect(try await harness.sessionQuery(paneId: targetId).sourceHealth == .live)
            } else {
                #expect(try await harness.sessionQuery(paneId: targetId).sourceHealth == .unbound)
            }
        }
    }

    @Test("Explicit notices and live-session asks are written only to the remote pane")
    func writesUseAuthenticatedRemoteTarget() async throws {
        try await withFixture { harness, source in
            let conversation = UUIDv7.generate().uuidString
            let target = harness.sparePaneId
            source.set([.init(conversationId: conversation, cwd: nil)], on: target)
            let noticeId = UUIDv7.generate()
            let notice = IPCPaneMessageSendParams(
                handle: target.uuidString, messageId: noticeId, writer: nil,
                sourceOccurredAt: .now, importance: .info, body: "Remote notice", actions: [],
                shape: .notice, correlationId: UUIDv7.generate())
            try await assertSent(notice, harness: harness)
            let start = try await harness.sessionEvent(
                paneId: harness.boundPaneId,
                provider: .init(identifier: "codex", version: "0.170.0", mode: "cli"), name: "sessionStart",
                conversationId: conversation)
            #expect(start.paneId == target)
            try #require(try await harness.sessionQuery(paneId: target).sourceHealth == .live)
            for useExplicit in [false, true] {
                let ask = IPCPaneMessageSendParams(
                    handle: useExplicit ? target.uuidString : "self", messageId: UUIDv7.generate(),
                    writer: useExplicit ? nil : .init(provider: "codex", conversationId: conversation),
                    sourceOccurredAt: .now, importance: .attention, body: "Remote ask", actions: [],
                    shape: .ask(reason: .question, form: .freeText(placeholder: nil), waiting: .nonBlocking),
                    correlationId: UUIDv7.generate())
                try await assertSent(ask, harness: harness)
            }
            let misdirected = IPCPaneMessageSendParams(
                handle: "self", messageId: UUIDv7.generate(), writer: nil, sourceOccurredAt: .now,
                importance: .info, body: "Unattributed", actions: [], shape: .notice, correlationId: UUIDv7.generate())
            let result = try await harness.response(
                method: "pane.message.send",
                params: JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(misdirected)),
                authentication: .boundPane)
            #expect(result.error?.message.contains("--pane <pane-id>") == true)
            #expect(try await harness.sessionQuery(paneId: harness.boundPaneId).sourceHealth == .unbound)
        }
    }

    private func assertSent(_ message: IPCPaneMessageSendParams, harness: SessionsVerticalHarness) async throws {
        let result = try await harness.response(
            method: "pane.message.send",
            params: JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(message)),
            authentication: .boundPane)
        try #require(result.error == nil)
        let composition = try #require(harness.appDelegate.appIPCSessionsPaneContextComposition)
        let messageId = AgentMessageId(existingUUID: message.messageId)
        let target = PaneId(existingUUID: harness.sparePaneId)
        let host = PaneId(existingUUID: harness.boundPaneId)
        guard case .found = await composition.paneContextService.readMessage(source: target, message: messageId)
        else {
            Issue.record("The remote pane did not own the committed message")
            return
        }
        #expect(await composition.paneContextService.readMessage(source: host, message: messageId) == .notFound)
    }

    @Test("Only argv before prompt text can identify a remote Codex client")
    func remoteInvocationUsesQualifiedArguments() {
        let thread = UUIDv7.generate().uuidString
        let invocation = [
            "codex", "--profile", "codex-router", "--remote", "unix:///tmp/fixture.sock",
            "--cd", "/tmp/project", "resume", "--", thread,
        ]
        #expect(
            CodexRemoteClient.parse(arguments: invocation, processDirectory: "/tmp/other")
                == .init(conversationId: thread, cwd: "/tmp/project"))
        #expect(
            CodexRemoteClient.parse(
                arguments: ["codex", "prompt", "--remote", "unix:///tmp/fixture.sock"], processDirectory: "/tmp/project"
            )
                == nil)
    }

    private func withFixture(_ operation: (SessionsVerticalHarness, RemoteCodexProcessFixture) async throws -> Void)
        async throws
    {
        let source = RemoteCodexProcessFixture()
        let harness = try await SessionsVerticalHarness.make(processChainReader: source, terminalLeaderReader: source)
        do {
            try await operation(harness, source)
        } catch {
            await harness.tearDown()
            throw error
        }
        await harness.tearDown()
    }
}

private final class RemoteCodexProcessFixture: ProcessChainReading, PaneTerminalLeaderReading {
    private struct Entry {
        let session: ZmxSessionID
        let leader: ZmxProcessIncarnation
        let clients: [CodexRemoteClient]
    }

    private let entries = Mutex<[UUID: Entry]>([:])

    func set(_ clients: [CodexRemoteClient], on pane: UUID) {
        entries.withLock {
            $0[pane] = Entry(
                session: .generateUUIDv7(),
                leader: .init(pid: Int32($0.count + 100), startSeconds: 10, startMicroseconds: 0), clients: clients)
        }
    }

    func observe(peer: ProcessChainPeer?, provider: String) -> ProcessChainObservation { .unknown(.unrecognizedChain) }
    func codexOrigin(peer: ProcessChainPeer?) -> CodexIPCProcessOrigin { .sharedAppServer }

    func codexRemoteClients(in leader: ZmxProcessIncarnation) -> [CodexRemoteClient] {
        entries.withLock { $0.values.first(where: { $0.leader == leader })?.clients ?? [] }
    }

    func terminalSessionID(for paneId: UUID) async -> ZmxSessionID? { entries.withLock { $0[paneId]?.session } }

    func terminalLeader(for sessionID: ZmxSessionID) async -> ZmxProcessIncarnation? {
        entries.withLock { $0.values.first(where: { $0.session == sessionID })?.leader }
    }
}
