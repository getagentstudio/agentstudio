import AgentStudioCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation
import os.log

/// One verified native server connection owns its subscription and response capabilities.
/// Core owns the durable request lifecycle; no pane is required to subscribe or answer.
actor CodexNativeRequestConnection {
    typealias Association = @Sendable (String) async -> NativeRequestPaneAssociation?
    private struct Pending {
        let key: NativeRequestKey
        let waiter: Task<Void, Never>
    }
    private struct Envelope: Decodable {
        let id: CodexNativeRPCIdentifier?
        let method: String?
        let error: JSONValue?
        let params: Resolution?
    }
    private struct Resolution: Decodable {
        let threadId: String?
        let requestId: CodexNativeRPCIdentifier?
    }

    let connectionId: UUID
    private let service: PaneContextService
    private let origin: NativeProviderProcessOrigin
    private let socketPath: String
    private let association: Association
    private let logger = Logger(subsystem: "com.agentstudio", category: "NativeRequests")
    private var sender: UnixWebSocketSender?
    private var ready = false
    private var threads: Set<String> = []
    private var subscribed: Set<String> = []
    private var pending: [CodexNativeRPCIdentifier: Pending] = [:]
    private var runner: Task<Void, Never>?
    private var ended = false

    init(
        service: PaneContextService, origin: NativeProviderProcessOrigin, socketPath: String,
        association: @escaping Association
    ) {
        connectionId = UUIDv7.generate()
        self.service = service
        self.origin = origin
        self.socketPath = socketPath
        self.association = association
    }

    func attach(thread: String) async {
        guard !ended, origin.isCurrent() else { return }
        threads.insert(thread)
        if runner == nil {
            guard await service.beginNativeRequestConnection(connectionId: connectionId, provider: "codex") == .active
            else {
                ended = true
                return
            }
            guard !ended, runner == nil else { return }
            let origin = origin
            let path = socketPath
            let logger = logger
            runner = Task { [weak self] in
                do {
                    try await UnixWebSocketClient.run(
                        .init(
                            socketPath: path,
                            admitPeer: { actualPID in
                                let admitted = actualPID == origin.process.pid && origin.isCurrent()
                                if !admitted {
                                    logger.error(
                                        "Native Codex peer refused: expected PID \(origin.process.pid), observed PID \(actualPID)"
                                    )
                                }
                                return admitted
                            },
                            onConnected: { [weak self] sender in try await self?.connected(sender) },
                            onMessage: { [weak self] data in try await self?.received(data) }))
                } catch {
                    if !Task.isCancelled {
                        let label =
                            (error as? UnixWebSocketClient.Failure).map { String(describing: $0) }
                            ?? String(reflecting: type(of: error))
                        logger.error("Native Codex transport failed: \(label, privacy: .public)")
                    }
                }
                await self?.disconnected()
            }
        }
        try? await subscribeIfReady(thread)
    }

    func isUsable() -> Bool { !ended && origin.isCurrent() }

    func stop() async {
        ended = true
        let task = runner
        runner = nil
        task?.cancel()
        await sender?.close()
        await task?.value
        await disconnected()
    }

    private func connected(_ sender: UnixWebSocketSender) async throws {
        guard !ended else {
            await sender.close()
            return
        }
        self.sender = sender
        logger.notice("Native Codex peer connected: PID \(self.origin.process.pid)")
        try await send([
            "id": .string("agentstudio.initialize"), "method": .string("initialize"),
            "params": .object([
                "clientInfo": .object(["name": .string("agentstudio"), "version": .string("1")]),
                "capabilities": .object(["experimentalApi": .bool(true), "requiredHumanApproval": .bool(true)]),
            ]),
        ])
    }

    private func received(_ data: Data) async throws {
        // Route methods before IDs: server and client RPC identifiers occupy different namespaces.
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        if let method = envelope.method {
            if method == "serverRequest/resolved", let thread = envelope.params?.threadId,
                let request = envelope.params?.requestId, let active = pending[request],
                active.key.conversationId == thread
            {
                pending.removeValue(forKey: request)
                active.waiter.cancel()
                _ = await service.resolveNativeRequest(key: active.key)
            } else if method == "item/tool/requestUserInput" || method == "item/commandExecution/requestApproval" {
                try await open(data)
            }
            return
        }
        if envelope.id == .string("agentstudio.initialize") {
            guard envelope.error == nil else {
                logger.error(
                    "Native Codex initialize refused: code \(Self.errorCode(envelope.error), privacy: .public)")
                await sender?.close()
                return
            }
            try await send(["method": .string("initialized")])
            ready = true
            logger.notice("Native Codex initialize accepted")
            for thread in threads { try await subscribeIfReady(thread) }
        } else if case .string(let identifier)? = envelope.id,
            identifier.hasPrefix("agentstudio.resume."), envelope.error != nil
        {
            logger.error("Native Codex resume refused: code \(Self.errorCode(envelope.error), privacy: .public)")
        }
        // Failed resumes never invent requests or permissions; the native surface remains authoritative.
    }

    private func subscribeIfReady(_ thread: String) async throws {
        guard ready, !ended, !subscribed.contains(thread) else { return }
        // Reserve before the await. A SessionStart caused by resume cannot recursively subscribe.
        subscribed.insert(thread)
        try await send([
            "id": .string("agentstudio.resume.\(thread)"), "method": .string("thread/resume"),
            "params": .object(["threadId": .string(thread), "excludeTurns": .bool(true)]),
        ])
    }

    private func open(_ data: Data) async throws {
        guard !ended, let prompt = try? CodexNativeRequestCodec.decode(data),
            threads.contains(prompt.threadId), pending[prompt.requestId] == nil
        else { return }
        let identifier: NativeRequestIdentifier
        switch prompt.requestId {
        case .integer(let id): identifier = .integer(id)
        case .string(let id): identifier = .string(id)
        }
        let key = NativeRequestKey(
            connectionId: connectionId, provider: "codex", conversationId: prompt.threadId, requestId: identifier)
        let pane = await association(prompt.threadId)
        let draft = NativeRequestDraft(
            key: key, body: prompt.body, reason: PaneContextIPCMapping.reason(prompt.reason),
            form: try PaneContextIPCMapping.form(prompt.form), paneAssociation: pane)
        let record: NativeRequestRecord
        switch await service.openNativeRequest(draft) {
        case .created(let value), .existing(let value): record = value
        default: return
        }
        guard !ended, record.state == .open else { return }
        let service = service
        let waiter = Task { [weak self] in
            let decision = await service.waitForNativeRequestDecision(id: record.id, key: key)
            guard !Task.isCancelled, case .answer(let value) = decision else { return }
            await self?.submit(value, prompt: prompt, key: key)
        }
        pending[prompt.requestId] = Pending(key: key, waiter: waiter)
    }

    private func submit(_ answer: AskAnswerValue, prompt: CodexNativePrompt, key: NativeRequestKey) async {
        guard !ended, origin.isCurrent(), pending[prompt.requestId]?.key == key else { return }
        do { try await sender?.send(prompt.reply(to: PaneContextIPCMapping.answer(answer))) } catch {
            await sender?.close()
        }
        // Submission remains pending until the native server publishes resolution.
    }

    private func disconnected() async {
        if !ended { logger.notice("Native Codex transport ended; initialized=\(self.ready)") }
        ended = true
        ready = false
        sender = nil
        let waiters = pending.values.map(\.waiter)
        pending.removeAll()
        for waiter in waiters { waiter.cancel() }
        for waiter in waiters { await waiter.value }
        let service = service
        let connectionId = connectionId
        let settlement = Task { await service.interruptNativeRequestConnection(connectionId: connectionId) }
        _ = await settlement.value
    }

    private func send(_ fields: [String: JSONValue]) async throws {
        guard let sender else { throw UnixWebSocketClient.Failure.upgradeDeclined }
        try await sender.send(JSONEncoder().encode(JSONValue.object(fields)))
    }

    private nonisolated static func errorCode(_ error: JSONValue?) -> String {
        guard case .object(let fields)? = error, case .number(let code)? = fields["code"] else { return "unknown" }
        return String(code)
    }
}
