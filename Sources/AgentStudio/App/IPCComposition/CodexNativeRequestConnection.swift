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
    /// One native async item. Its own Core lease keeps native per-question IDs apart from server-RPC IDs and
    /// lets an interrupted or failed turn, superseding input, session end, or failed delivery interrupt
    /// exactly this item.
    private struct AsyncItemKey: Hashable {
        let threadId: String
        let itemId: String
    }
    private struct AsyncQuestion {
        let key: NativeRequestKey
        let title: String
        let waiter: Task<Void, Never>
        var sent: Bool
    }
    private struct AsyncItem {
        let lease: UUID
        let turnId: String
        var questions: [String: AsyncQuestion]
    }
    private struct AsyncSend {
        let item: AsyncItemKey
        let lease: UUID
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
    private var asyncLedger = CodexNativeAsyncQuestionLedger()
    private var asyncItems: [AsyncItemKey: AsyncItem] = [:]
    /// Client RPC IDs minted only to correlate an answer's `turn/start` response; never native acceptance.
    private var asyncSends: [String: AsyncSend] = [:]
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
            } else if method == "item/completed" || method == "turn/completed",
                let thread = envelope.params?.threadId, subscribed.contains(thread)
            {
                await receivedAsync(CodexNativeAsyncQuestionCodec.decode(method: method, data: data))
            }
            return
        }
        if case .string(let identifier)? = envelope.id, let delivery = asyncSends.removeValue(forKey: identifier) {
            // A successful turn/start only means the input was submitted; acceptance is the native user message.
            if envelope.error != nil {
                let code = Self.errorCode(envelope.error)
                logger.error("Native Codex answer delivery refused: code \(code, privacy: .public)")
                if asyncItems[delivery.item]?.lease == delivery.lease { await retireAsyncItem(delivery.item) }
            }
        } else if envelope.id == .string("agentstudio.initialize") {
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
        guard !ended else { return }
        let prompt: CodexNativePrompt
        do {
            prompt = try CodexNativeRequestCodec.decode(data)
        } catch {
            let failureLabel =
                (error as? CodexNativeRequestCodec.Failure).map { String(describing: $0) } ?? "invalidEnvelope"
            logger.notice("Native Codex prompt left to native UI: \(failureLabel, privacy: .public)")
            return
        }
        guard threads.contains(prompt.threadId), pending[prompt.requestId] == nil else { return }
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
        let waiters =
            pending.values.map(\.waiter) + asyncItems.values.flatMap { $0.questions.values.map(\.waiter) }
        let leases = [connectionId] + asyncItems.values.map(\.lease)
        pending.removeAll()
        asyncItems.removeAll()
        asyncSends.removeAll()
        for waiter in waiters { waiter.cancel() }
        for waiter in waiters { await waiter.value }
        let service = service
        let settlement = Task {
            for lease in leases { _ = await service.interruptNativeRequestConnection(connectionId: lease) }
        }
        await settlement.value
    }

    // MARK: Native asynchronous questions

    private func receivedAsync(_ event: CodexNativeAsyncEvent?) async {
        guard !ended, let event else { return }
        switch event {
        case .questions(let item): await openAsync(item)
        case .answers(let thread, let ids): await acceptAsync(thread: thread, ids: ids)
        case .ordinaryInput(let thread):
            // Native follow-up input clears the thread's queued questions without answering any of them.
            await retireAsyncItems(thread: thread)
        case .turnInterruptedOrFailed(let thread, let turn):
            // Successful completion keeps questions open; only an interrupted or failed turn abandons them.
            let retiring = asyncItems.filter { $0.key.threadId == thread && $0.value.turnId == turn }.map(\.key)
            for key in retiring { await retireAsyncItem(key) }
        }
    }

    /// The native session for `thread` ended. Interrupts its async item leases and stops admitting new
    /// requests for it on this connection. Pending blocking RPC requests keep `serverRequest/resolved` as
    /// their only settlement authority; other conversations are untouched. Never connects or resumes.
    func endConversation(_ thread: String) async {
        threads.remove(thread)
        subscribed.remove(thread)
        guard !ended else { return }
        await retireAsyncItems(thread: thread)
    }

    /// Callers are received notifications and the broker's session end, never a waiter.
    private func retireAsyncItems(thread: String) async {
        let retiring = asyncItems.keys.filter { $0.threadId == thread }
        for key in retiring { await retireAsyncItem(key) }
    }

    /// Opens one ordinary free-text request per representable question under a fresh item lease.
    private func openAsync(_ item: CodexNativeAsyncItem) async {
        let itemKey = AsyncItemKey(threadId: item.threadId, itemId: item.itemId)
        guard asyncItems[itemKey] == nil, let questions = asyncLedger.admit(item), !questions.isEmpty else {
            return
        }
        let lease = UUIDv7.generate()
        // Reserve before awaiting so disconnect can see and retire this lease.
        asyncItems[itemKey] = AsyncItem(lease: lease, turnId: item.turnId, questions: [:])
        let service = service
        guard await service.beginNativeRequestConnection(connectionId: lease, provider: "codex") == .active else {
            if asyncItems[itemKey]?.lease == lease { asyncItems.removeValue(forKey: itemKey) }
            return
        }
        let pane = await association(item.threadId)
        for question in questions {
            guard !ended, asyncItems[itemKey]?.lease == lease else { break }
            let key = NativeRequestKey(
                connectionId: lease, provider: "codex", conversationId: item.threadId,
                requestId: .string(question.nativeId))
            let draft = NativeRequestDraft(
                key: key, body: question.body, reason: .question, form: .freeText(placeholder: nil),
                paneAssociation: pane)
            let record: NativeRequestRecord
            switch await service.openNativeRequest(draft) {
            case .created(let value), .existing(let value): record = value
            default: continue
            }
            guard !ended, asyncItems[itemKey]?.lease == lease else { break }
            guard record.state == .open else { continue }
            let nativeId = question.nativeId
            let waiter = Task { [weak self] in
                let decision = await service.waitForNativeRequestDecision(id: record.id, key: key)
                guard !Task.isCancelled, case .answer(let value) = decision else { return }
                await self?.submitAsync(value, item: itemKey, question: nativeId, key: key)
            }
            asyncItems[itemKey]?.questions[nativeId] = AsyncQuestion(
                key: key, title: question.title, waiter: waiter, sent: false)
        }
        if !ended, asyncItems[itemKey]?.lease == lease {
            if asyncItems[itemKey]?.questions.isEmpty == true { await retireAsyncItem(itemKey) }
        } else {
            // Disconnect won a race with this lease's activation; it must never stay active.
            let settlement = Task { await service.interruptNativeRequestConnection(connectionId: lease) }
            _ = await settlement.value
        }
    }

    /// Sends the app's answer candidate as the exact native reply. Core stays `submitted` until the
    /// native user message carrying this reply is observed.
    private func submitAsync(
        _ answer: AskAnswerValue, item: AsyncItemKey, question: String, key: NativeRequestKey
    ) async {
        guard !ended, origin.isCurrent(), let live = asyncItems[item], let entry = live.questions[question],
            entry.key == key, !entry.sent, case .text(let value) = answer,
            let text = CodexNativeAsyncQuestionCodec.reply(questionId: question, title: entry.title, answer: value)
        else { return }
        // Claim before awaiting so no second UI candidate can send for this question.
        asyncItems[item]?.questions[question]?.sent = true
        let request = "agentstudio.answer.\(UUIDv7.generate().uuidString.lowercased())"
        asyncSends[request] = AsyncSend(item: item, lease: live.lease)
        do {
            try await send(
                CodexNativeAsyncQuestionCodec.turnStart(requestId: request, threadId: item.threadId, text: text))
        } catch {
            await sender?.close()
        }
    }

    /// Native acceptance from any client, including the native TUI, settles the matching app records.
    /// Runs only from received native notifications, never from a waiter, so joining waiters cannot self-join.
    private func acceptAsync(thread: String, ids: [String]) async {
        asyncLedger.recordAnswers(threadId: thread, ids: ids)
        let answered = Set(ids)
        var keys: [NativeRequestKey] = []
        var waiters: [Task<Void, Never>] = []
        var emptied: [AsyncItemKey] = []
        for (itemKey, item) in asyncItems where itemKey.threadId == thread {
            let matched = item.questions.filter { answered.contains($0.key) || answered.contains(itemKey.itemId) }
            guard !matched.isEmpty else { continue }
            for (id, question) in matched {
                question.waiter.cancel()
                keys.append(question.key)
                waiters.append(question.waiter)
                asyncItems[itemKey]?.questions.removeValue(forKey: id)
            }
            if asyncItems[itemKey]?.questions.isEmpty == true { emptied.append(itemKey) }
        }
        let service = service
        let settlement = Task {
            for key in keys { _ = await service.resolveNativeRequest(key: key) }
        }
        await settlement.value
        for waiter in waiters { await waiter.value }
        for itemKey in emptied { await retireAsyncItem(itemKey) }
    }

    /// Interrupts only this item's still-pending questions and retires its lease. Callers are received
    /// notifications, RPC responses, `openAsync`, and session end, never a waiter, so joining waiters
    /// cannot self-join.
    private func retireAsyncItem(_ itemKey: AsyncItemKey) async {
        guard let item = asyncItems.removeValue(forKey: itemKey) else { return }
        let waiters = item.questions.values.map(\.waiter)
        for waiter in waiters { waiter.cancel() }
        asyncSends = asyncSends.filter { $0.value.lease != item.lease }
        let service = service
        let lease = item.lease
        let settlement = Task { await service.interruptNativeRequestConnection(connectionId: lease) }
        _ = await settlement.value
        for waiter in waiters { await waiter.value }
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
