import AgentStudioAppIPC
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSessions
import Foundation
import Synchronization
import Testing

@testable import AgentStudio
@testable import AgentStudioCore

@MainActor
@Suite("Remote Codex pane attribution", .serialized)
struct CodexRemotePaneAttributionTests {
    enum Route: Sendable, CaseIterable { case exact, cwd, ambiguous, unmatched }
    enum BoundaryChange: Sendable, CaseIterable { case session, leader }

    @Test(arguments: Route.allCases)
    func hookNeverCreditsHost(route: Route) async throws {
        try await withFixture { harness, source in
            let targetId = harness.sparePaneId
            let conversation = UUIDv7.generate().uuidString
            let cwd = "/tmp/model-workspace"
            let client = CodexRemoteClient(
                conversationId: route == .exact ? conversation : nil, cwd: cwd,
                remoteEndpoint: RemoteCodexProcessFixture.defaultEndpoint)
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
            source.set(
                [
                    .init(
                        conversationId: conversation, cwd: nil,
                        remoteEndpoint: RemoteCodexProcessFixture.defaultEndpoint)
                ], on: target)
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
                == .init(conversationId: thread, cwd: "/tmp/project", remoteEndpoint: "unix:///tmp/fixture.sock"))
        let resumeWithTrailingFlags = [
            "codex", "resume", "--remote", "unix:///tmp/fixture.sock", "-C", "/tmp/project", thread,
        ]
        #expect(
            CodexRemoteClient.parse(arguments: resumeWithTrailingFlags, processDirectory: "/tmp/other")
                == .init(conversationId: thread, cwd: "/tmp/project", remoteEndpoint: "unix:///tmp/fixture.sock"))
        let resumePromptSpoof = [
            "codex", "resume", "describe", "--remote", "unix:///tmp/fixture.sock",
        ]
        #expect(CodexRemoteClient.parse(arguments: resumePromptSpoof, processDirectory: "/tmp/other") == nil)
        let appServer = CodexProcessInvocation(["codex", "app-server", "--listen", "unix:///tmp/fixture.sock"])
        #expect(appServer.isAppServer)
        #expect(appServer.listenEndpoint == "unix:///tmp/fixture.sock")
        #expect(
            CodexRemoteClient.normalizeEndpoint("unix://codex.sock", processDirectory: "/tmp/dir-a")
                == "unix:///tmp/dir-a/codex.sock")
        #expect(
            CodexRemoteClient.normalizeEndpoint("unix://codex.sock", processDirectory: "/tmp/dir-b")
                == "unix:///tmp/dir-b/codex.sock")
        #expect(CodexRemoteClient.normalizeEndpoint("unix://codex.sock", processDirectory: nil) == nil)
        #expect(CodexRemoteClient.normalizeEndpoint("unix://", processDirectory: "/tmp/dir-a") == nil)
        #expect(CodexRemoteClient.normalizeEndpoint("unix://~/codex.sock", processDirectory: "/tmp/dir-a") == nil)
        #expect(
            CodexRemoteClient.normalizeEndpoint("unix:///tmp/a.sock", processDirectory: nil)
                != CodexRemoteClient.normalizeEndpoint("unix:///tmp/a.sock ", processDirectory: nil))
        #expect(
            CodexRemoteClient.parse(
                arguments: ["codex", "prompt", "--remote", "unix:///tmp/fixture.sock"], processDirectory: "/tmp/project"
            )
                == nil)
    }

    @Test("Clients connected to a different app-server endpoint are rejected")
    func rejectsCrossEndpointRemoteClient() async throws {
        try await withFixture { harness, source in
            let conversation = UUIDv7.generate().uuidString
            let target = harness.sparePaneId
            source.set(
                [.init(conversationId: conversation, cwd: "/tmp/work", remoteEndpoint: "unix:///tmp/other.sock")],
                on: target)
            let result = try await harness.sessionEvent(
                paneId: harness.boundPaneId,
                provider: .init(identifier: "codex", version: "0.170.0", mode: "cli"), name: "sessionStart",
                conversationId: conversation)
            #expect(result.disposition == .ignored)
            let ask = IPCPaneMessageSendParams(
                handle: target.uuidString, messageId: UUIDv7.generate(), writer: nil,
                sourceOccurredAt: .now, importance: .info, body: "Wrong server", actions: [],
                shape: .notice, correlationId: UUIDv7.generate())
            let writeResponse = try await harness.response(
                method: "pane.message.send",
                params: JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(ask)),
                authentication: .boundPane)
            #expect(writeResponse.error?.message.contains("--pane <pane-id>") == true)
        }
    }

    @Test("Incomplete remote process inspection fails closed")
    func incompleteObservationFailsClosed() async throws {
        try await withFixture { harness, source in
            let conversation = UUIDv7.generate().uuidString
            let target = harness.sparePaneId
            source.set(
                [
                    .init(
                        conversationId: conversation, cwd: "/tmp/work",
                        remoteEndpoint: RemoteCodexProcessFixture.defaultEndpoint)
                ],
                on: target)
            let extra = harness.commandHarness.store.createPane(title: "Incomplete pane")
            harness.commandHarness.store.appendTab(Tab(paneId: extra.id))
            source.markIncomplete(pane: extra.id)
            let result = try await harness.sessionEvent(
                paneId: harness.boundPaneId,
                provider: .init(identifier: "codex", version: "0.170.0", mode: "cli"), name: "sessionStart",
                conversationId: conversation)
            #expect(result.disposition == .ignored)
        }
    }

    @Test("Unreadable terminal session or leader observation fails closed")
    func unreadableTerminalLeaderFailsClosed() async throws {
        try await withFixture { harness, source in
            let conversation = UUIDv7.generate().uuidString
            let target = harness.sparePaneId
            source.set(
                [
                    .init(
                        conversationId: conversation, cwd: "/tmp/work",
                        remoteEndpoint: RemoteCodexProcessFixture.defaultEndpoint)
                ],
                on: target)
            let extra = harness.commandHarness.store.createPane(title: "Unreadable leader pane")
            harness.commandHarness.store.appendTab(Tab(paneId: extra.id))
            source.markUnreadableLeader(pane: extra.id)
            let result = try await harness.sessionEvent(
                paneId: harness.boundPaneId,
                provider: .init(identifier: "codex", version: "0.170.0", mode: "cli"), name: "sessionStart",
                conversationId: conversation)
            #expect(result.disposition == .ignored)
        }
    }

    @Test("AppPaneTerminalLeaderReader distinguishes unreadable socket directories from absent sockets")
    func terminalLeaderReaderDistinguishesUnreadableFromAbsent() async throws {
        try await withFixture { harness, _ in
            let tempDir = FileManager.default.temporaryDirectory.appending(
                path: "zmx-perm-\(UUIDv7.generate().uuidString)")
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDir.path)
                try? FileManager.default.removeItem(at: tempDir)
            }
            let datastore = try #require(harness.appDelegate.workspaceSQLiteDatastore)
            let reader = AppPaneTerminalLeaderReader(datastore: datastore, zmxDirectory: tempDir.path)
            let session = ZmxSessionID.generateUUIDv7()
            #expect(await reader.observeTerminalLeader(for: session) == .absent)

            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: tempDir.path)
            #expect(await reader.observeTerminalLeader(for: session) == .unreadable)
        }
    }

    @Test("Unavailable process origin fails closed instead of writing to the credential pane")
    func unavailableOriginRejectsSelfWrite() async throws {
        try await withFixture { harness, source in
            source.setOrigin(.unavailable)
            let notice = IPCPaneMessageSendParams(
                handle: "self", messageId: UUIDv7.generate(), writer: nil,
                sourceOccurredAt: .now, importance: .info, body: "Unverified origin", actions: [],
                shape: .notice, correlationId: UUIDv7.generate())
            let response = try await harness.response(
                method: "pane.message.send",
                params: JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(notice)),
                authentication: .boundPane)
            #expect(response.error?.message.contains("--pane <pane-id>") == true)
        }
    }

    @Test("A pane-origin write does not inspect denied ancestors above its verified terminal shell")
    func ordinaryWriteStopsAtTerminalShell() async throws {
        try await withFixture { harness, source in
            // Arrange: login above the terminal is unreadable, as on the native target.
            source.set([], on: harness.boundPaneId)
            let session = try #require(await source.terminalSessionID(for: harness.boundPaneId))
            let shell = try #require(await source.terminalLeader(for: session))
            let facts = OrdinaryOriginFacts(shell: shell)
            source.setOriginReader(DarwinProcessChainReader(facts: facts, readLimit: 64))
            let notice = IPCPaneMessageSendParams(
                handle: "self", messageId: UUIDv7.generate(), writer: nil,
                sourceOccurredAt: .now, importance: .info, body: "Verified pane", actions: [],
                shape: .notice, correlationId: UUIDv7.generate())

            // Act through the real registered write and its real origin check.
            let response = try await harness.response(
                method: "pane.message.send",
                params: JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(notice)),
                authentication: .boundPane)

            // Assert that only the authenticated pane owns the committed message.
            try #require(response.error == nil)
            let composition = try #require(harness.appDelegate.appIPCSessionsPaneContextComposition)
            let message = AgentMessageId(existingUUID: notice.messageId)
            guard
                case .found = await composition.paneContextService.readMessage(
                    source: PaneId(existingUUID: harness.boundPaneId), message: message)
            else {
                Issue.record("The verified pane did not own its message")
                return
            }
            #expect(
                await composition.paneContextService.readMessage(
                    source: PaneId(existingUUID: harness.sparePaneId), message: message) == .notFound)
        }
    }

    @Test(
        "an ordinary write cannot use a terminal boundary replaced during observation",
        arguments: BoundaryChange.allCases)
    func replacedBoundaryRejectsWrite(change: BoundaryChange) async throws {
        try await withFixture { harness, source in
            source.set([], on: harness.boundPaneId)
            source.setOrigin(.ordinary)
            source.replaceBoundaryDuringNextOrigin(on: harness.boundPaneId, change: change)
            let notice = IPCPaneMessageSendParams(
                handle: "self", messageId: UUIDv7.generate(), writer: nil,
                sourceOccurredAt: .now, importance: .info, body: "Obsolete terminal", actions: [],
                shape: .notice, correlationId: UUIDv7.generate())

            let response = try await harness.response(
                method: "pane.message.send",
                params: JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(notice)),
                authentication: .boundPane)

            #expect(response.error != nil)
            let composition = try #require(harness.appDelegate.appIPCSessionsPaneContextComposition)
            #expect(
                await composition.paneContextService.readMessage(
                    source: PaneId(existingUUID: harness.boundPaneId),
                    message: AgentMessageId(existingUUID: notice.messageId)) == .notFound)
        }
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
    static let defaultEndpoint = "unix:///tmp/fixture.sock"

    private struct Entry {
        let session: ZmxSessionID
        let leader: ZmxProcessIncarnation
        let observation: CodexRemoteClientsObservation
        let unreadableLeader: Bool
    }

    private let entries = Mutex<[UUID: Entry]>([:])
    private let origin = Mutex<CodexIPCProcessOrigin>(.sharedAppServer(endpoint: defaultEndpoint))
    private let originReader = Mutex<(any ProcessChainReading)?>(nil)
    private let boundaryChange = Mutex<(pane: UUID, change: CodexRemotePaneAttributionTests.BoundaryChange)?>(nil)

    func setOrigin(_ value: CodexIPCProcessOrigin) {
        origin.withLock { $0 = value }
    }

    func setOriginReader(_ reader: any ProcessChainReading) {
        originReader.withLock { $0 = reader }
    }

    func replaceBoundaryDuringNextOrigin(on pane: UUID, change: CodexRemotePaneAttributionTests.BoundaryChange) {
        boundaryChange.withLock { $0 = (pane, change) }
    }

    func set(_ clients: [CodexRemoteClient], on pane: UUID) {
        entries.withLock {
            $0[pane] = Entry(
                session: .generateUUIDv7(),
                leader: .init(pid: Int32($0.count + 100), startSeconds: 10, startMicroseconds: 0),
                observation: .clients(clients), unreadableLeader: false)
        }
    }

    func markIncomplete(pane: UUID) {
        entries.withLock {
            $0[pane] = Entry(
                session: .generateUUIDv7(),
                leader: .init(pid: Int32($0.count + 100), startSeconds: 10, startMicroseconds: 0),
                observation: .incomplete, unreadableLeader: false)
        }
    }

    func markUnreadableLeader(pane: UUID) {
        entries.withLock {
            $0[pane] = Entry(
                session: .generateUUIDv7(),
                leader: .init(pid: Int32($0.count + 100), startSeconds: 10, startMicroseconds: 0),
                observation: .clients([]), unreadableLeader: true)
        }
    }

    func observe(peer: ProcessChainPeer?, provider: String) -> ProcessChainObservation { .unknown(.unrecognizedChain) }
    func codexOrigin(peer: ProcessChainPeer?, terminalLeader: ZmxProcessIncarnation?) -> CodexIPCProcessOrigin {
        let observed: CodexIPCProcessOrigin
        if let reader = originReader.withLock({ $0 }) {
            observed = reader.codexOrigin(peer: .init(pid: 50, pidVersion: 17), terminalLeader: terminalLeader)
        } else {
            observed = origin.withLock { $0 }
        }
        let replacement = boundaryChange.withLock { pending in
            let value = pending
            pending = nil
            return value
        }
        if let replacement {
            entries.withLock { entries in
                guard let current = entries[replacement.pane] else { return }
                entries[replacement.pane] = Entry(
                    session: replacement.change == .session ? .generateUUIDv7() : current.session,
                    leader: replacement.change == .leader
                        ? .init(
                            pid: current.leader.pid, startSeconds: current.leader.startSeconds + 1,
                            startMicroseconds: current.leader.startMicroseconds) : current.leader,
                    observation: current.observation, unreadableLeader: current.unreadableLeader)
            }
        }
        return observed
    }

    func codexRemoteClients(in leader: ZmxProcessIncarnation) -> [CodexRemoteClient] {
        switch codexRemoteClientsObservation(in: leader) {
        case .clients(let list): list
        case .incomplete: []
        }
    }

    func codexRemoteClientsObservation(in leader: ZmxProcessIncarnation) -> CodexRemoteClientsObservation {
        entries.withLock { $0.values.first(where: { $0.leader == leader })?.observation ?? .clients([]) }
    }

    func terminalSessionID(for paneId: UUID) async -> ZmxSessionID? { entries.withLock { $0[paneId]?.session } }

    func terminalLeader(for sessionID: ZmxSessionID) async -> ZmxProcessIncarnation? {
        entries.withLock { $0.values.first(where: { $0.session == sessionID })?.leader }
    }

    func observeTerminalLeader(for sessionID: ZmxSessionID) async -> PaneTerminalObservation<ZmxProcessIncarnation> {
        entries.withLock { map in
            guard let entry = map.values.first(where: { $0.session == sessionID }) else { return .absent }
            return entry.unreadableLeader ? .unreadable : .found(entry.leader)
        }
    }
}

private struct OrdinaryOriginFacts: ProcessChainFactsReading {
    let shell: ZmxProcessIncarnation

    func pidVersion(of pid: Int32) -> UInt32? { pid == 50 ? 17 : nil }

    func bsdInfo(of pid: Int32) -> ProcessChainProcessFacts? {
        switch pid {
        case 50:
            .init(
                incarnation: .init(pid: 50, startSeconds: 50, startMicroseconds: 0),
                parentPID: 40, executableName: "agentstudio-cli")
        case 40:
            .init(
                incarnation: .init(pid: 40, startSeconds: 40, startMicroseconds: 0),
                parentPID: shell.pid, executableName: "claude")
        case shell.pid:
            .init(incarnation: shell, parentPID: 20, executableName: "zsh")
        case 20:
            .init(
                incarnation: .init(pid: 20, startSeconds: 5, startMicroseconds: 0),
                parentPID: 10, executableName: "zmx")
        default: nil
        }
    }
}
