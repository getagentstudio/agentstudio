import AgentStudioIPCTransport
import Foundation

/// One native asynchronous question (`request_user_input_async`). Native async questions have no
/// server-request ID; their identity is the client convention `["request_user_input_async", itemId, index]`.
struct CodexNativeAsyncQuestion: Equatable, Sendable {
    let nativeId: String
    let index: Int
    let title: String
    let options: [String]

    /// Suggested options stay in the body so the free-text form still admits any native write-in.
    var body: String { ([title] + options.map { "- \($0)" }).joined(separator: "\n") }
}

/// One completed native agent message carrying `delivery: "async"` questions.
struct CodexNativeAsyncItem: Equatable, Sendable {
    let threadId: String
    let turnId: String
    let itemId: String
    let questions: [CodexNativeAsyncQuestion]
}

/// Native facts that drive asynchronous questions. None of them is a JSON-RPC server request.
enum CodexNativeAsyncEvent: Equatable, Sendable {
    /// A completed async agent message with at least one representable question.
    case questions(CodexNativeAsyncItem)
    /// A completed user message whose only text is a structured answer envelope. These IDs are the
    /// native acceptance signal; a successful `turn/start` response is not.
    case answers(threadId: String, ids: [String])
    /// A completed user message that is not a structured answer envelope. Its content is never read:
    /// it supersedes the thread's queued questions without answering any of them.
    case ordinaryInput(threadId: String)
    /// A `turn/completed` fact whose status is `interrupted` or `failed`. Successful completion only
    /// ends work; it neither answers nor cancels a pending async question.
    case turnInterruptedOrFailed(threadId: String, turnId: String)
}

/// Wire contract for native async questions and their structured replies. Grounded in upstream
/// `request_user_input_async.rs`, `answered_question.rs`, `async_question_reply.rs`, and the TUI's
/// `async_questions/state.rs`. Model-authored text never reaches logs from here.
enum CodexNativeAsyncQuestionCodec {
    static let toolName = "request_user_input_async"
    /// Upstream falls back to unmarked plain text for longer IDs, which no client can recognise as a reply.
    static let maximumIdentityBytes = 512
    /// Upstream `AnsweredQuestion` bounds the echoed title to this many UTF-8 bytes.
    static let maximumTitleBytes = 512
    /// The native TUI displays at most this many suggestions, each at most `maximumOptionBytes`.
    static let maximumOptions = 32
    static let maximumOptionBytes = 512
    static let replyOpen = "<send_user_message_question_reply>"
    static let replyClose = "</send_user_message_question_reply>"
    private static let contextPrefix = "# Context from my IDE setup:\n"
    private static let requestMarker = "\n## My request for Codex:\n"

    // MARK: Decoding

    private struct Notification<Params: Decodable>: Decodable { let params: Params }
    private struct ItemParams<Item: Decodable>: Decodable {
        let threadId: String
        let turnId: String
        let item: Item
    }
    private struct ItemHeader: Decodable { let type: String }
    private struct AgentMessage: Decodable {
        struct Question: Decodable {
            let title: String
            let options: [String]?
        }
        let id: String
        let delivery: String?
        let questions: [Question]?
    }
    private struct UserMessage: Decodable { let content: [Input] }
    private struct Input: Decodable {
        let type: String
        let text: String?
    }
    private struct TurnParams: Decodable {
        struct Turn: Decodable {
            let id: String
            let status: String
        }
        let threadId: String
        let turn: Turn
    }
    private struct Reply: Decodable {
        let questionItemId: String
        let question: String
        let answer: String
    }

    /// Returns nil for unrelated, malformed, or unrepresentable notifications. Never throws: a bad
    /// native item must not end the transport, and it never becomes a plain chat request.
    static func decode(method: String, data: Data) -> CodexNativeAsyncEvent? {
        switch method {
        case "turn/completed":
            // completed, inProgress, and unknown statuses never retire questions.
            guard let turn = decodeParams(TurnParams.self, data), !turn.threadId.isEmpty, !turn.turn.id.isEmpty,
                turn.turn.status == "interrupted" || turn.turn.status == "failed"
            else { return nil }
            return .turnInterruptedOrFailed(threadId: turn.threadId, turnId: turn.turn.id)
        case "item/completed":
            guard let header = decodeParams(ItemParams<ItemHeader>.self, data), !header.threadId.isEmpty else {
                return nil
            }
            switch header.item.type {
            case "agentMessage":
                return decodeParams(ItemParams<AgentMessage>.self, data).flatMap(questions)
            case "userMessage":
                guard let message = decodeParams(ItemParams<UserMessage>.self, data) else { return nil }
                // Only an exact envelope answers. Anything else the native server accepted is ordinary
                // input; it is never parsed for meaning and never becomes an answer.
                guard let ids = replyIds(message.item.content) else {
                    return .ordinaryInput(threadId: message.threadId)
                }
                return .answers(threadId: message.threadId, ids: ids)
            default: return nil
            }
        default: return nil
        }
    }

    private static func decodeParams<Params: Decodable>(_: Params.Type, _ data: Data) -> Params? {
        try? JSONDecoder().decode(Notification<Params>.self, from: data).params
    }

    private static func questions(_ params: ItemParams<AgentMessage>) -> CodexNativeAsyncEvent? {
        let message = params.item
        guard message.delivery == "async", let native = message.questions, !native.isEmpty,
            !message.id.isEmpty, !params.turnId.isEmpty
        else { return nil }
        var questions: [CodexNativeAsyncQuestion] = []
        for (index, question) in native.enumerated() {
            // Upstream refuses these arguments; an item carrying them is not a valid native question.
            guard !isBlank(question.title) else { return nil }
            if let options = question.options, options.isEmpty || options.contains(where: isBlank) { return nil }
            guard let id = questionId(itemId: message.id, index: index) else { continue }
            let options = (question.options ?? []).prefix(maximumOptions).filter {
                $0.utf8.count <= maximumOptionBytes
            }
            questions.append(.init(nativeId: id, index: index, title: question.title, options: Array(options)))
        }
        guard !questions.isEmpty else { return nil }
        return .questions(
            .init(threadId: params.threadId, turnId: params.turnId, itemId: message.id, questions: questions))
    }

    /// Mirrors the TUI's `parse_input`: skills and mentions are ignored, then exactly one text input must
    /// hold a complete envelope.
    private static func replyIds(_ content: [Input]) -> [String]? {
        let inputs = content.filter { $0.type != "skill" && $0.type != "mention" }
        guard inputs.count == 1, inputs[0].type == "text", let text = inputs[0].text else { return nil }
        return replyIds(text: text)
    }

    /// Mirrors the TUI's `async_question_reply::parse`: optional IDE context prefix, exact markers, then an
    /// array of replies or one reply object.
    static func replyIds(text: String) -> [String]? {
        var body = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if body.utf8.starts(with: contextPrefix.utf8) {
            guard let marker = body.range(of: requestMarker, options: [.backwards, .literal]) else { return nil }
            body = Substring(body[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let bytes = Array(body.utf8)
        let open = Array(replyOpen.utf8)
        let close = Array(replyClose.utf8)
        guard bytes.count >= open.count + close.count, bytes.starts(with: open),
            Array(bytes.suffix(close.count)) == close
        else { return nil }
        let json = Data(bytes[open.count..<(bytes.count - close.count)])
        let decoder = JSONDecoder()
        let replies: [Reply]
        if let many = try? decoder.decode([Reply].self, from: json) {
            replies = many
        } else if let one = try? decoder.decode(Reply.self, from: json) {
            replies = [one]
        } else {
            return nil
        }
        return replies.isEmpty ? nil : replies.map(\.questionItemId)
    }

    // MARK: Identity and replies

    /// Compact JSON exactly as `serde_json::json!([...]).to_string()` and `JSON.stringify` produce it.
    /// Nil when the identity exceeds what a structured reply can carry.
    static func questionId(itemId: String, index: Int) -> String? {
        guard index >= 0 else { return nil }
        let id = "[\(jsonString(toolName)),\(jsonString(itemId)),\(index)]"
        return id.utf8.count <= maximumIdentityBytes ? id : nil
    }

    /// The exact native reply text. Nil for an identity that upstream would not mark as a reply.
    static func reply(questionId: String, title: String, answer: String) -> String? {
        guard questionId.utf8.count <= maximumIdentityBytes else { return nil }
        let entry =
            "{\"answer\":\(jsonString(answer)),\"question\":\(jsonString(normalizedTitle(title))),"
            + "\"questionItemId\":\(jsonString(questionId))}"
        return "\(replyOpen)\n[\(entry)]\n\(replyClose)"
    }

    /// Upstream `AnsweredQuestion::new`: the longest UTF-8 prefix of at most 512 bytes ending on a scalar
    /// boundary, then each CR and LF scalar becomes one space. Works on scalars so CRLF yields two spaces.
    static func normalizedTitle(_ title: String) -> String {
        var used = 0
        var result = String.UnicodeScalarView()
        for scalar in title.unicodeScalars {
            let width = UTF8.width(scalar)
            guard used + width <= maximumTitleBytes else { break }
            used += width
            result.append(scalar == "\n" || scalar == "\r" ? " " : scalar)
        }
        return String(result)
    }

    /// `turn/start` steers an active turn or starts one when idle. Only thread and input are sent; model,
    /// effort, permissions, cwd, and sandbox stay whatever the native thread already uses.
    static func turnStart(requestId: String, threadId: String, text: String) -> [String: JSONValue] {
        [
            "id": .string(requestId), "method": .string("turn/start"),
            "params": .object([
                "threadId": .string(threadId),
                "input": .array([
                    .object(["type": .string("text"), "text": .string(text), "text_elements": .array([])])
                ]),
            ]),
        ]
    }

    /// serde_json string escaping: quote, backslash, and C0 controls only; `/` and non-ASCII stay literal.
    static func jsonString(_ value: String) -> String {
        var result = String.UnicodeScalarView()
        result.append("\"")
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": result.append(contentsOf: "\\\"".unicodeScalars)
            case "\\": result.append(contentsOf: "\\\\".unicodeScalars)
            case "\n": result.append(contentsOf: "\\n".unicodeScalars)
            case "\r": result.append(contentsOf: "\\r".unicodeScalars)
            case "\t": result.append(contentsOf: "\\t".unicodeScalars)
            case "\u{08}": result.append(contentsOf: "\\b".unicodeScalars)
            case "\u{0C}": result.append(contentsOf: "\\f".unicodeScalars)
            default:
                if scalar.value < 0x20 {
                    let hex = String(scalar.value, radix: 16)
                    let escaped = "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                    result.append(contentsOf: escaped.unicodeScalars)
                } else {
                    result.append(scalar)
                }
            }
        }
        result.append("\"")
        return String(result)
    }

    private static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Adapter-owned, per-live-connection memory of native async identities. Core owns request lifecycle;
/// this only prevents a duplicate or already-answered native item from opening a second request.
struct CodexNativeAsyncQuestionLedger: Sendable {
    private struct Key: Hashable, Sendable {
        let threadId: String
        let id: String
    }
    private var seen: Set<Key> = []
    private var answered: Set<Key> = []

    /// Nil for an item already seen on this connection. Otherwise the questions not yet answered natively,
    /// honouring both per-question IDs and the older whole-message reply form.
    mutating func admit(_ item: CodexNativeAsyncItem) -> [CodexNativeAsyncQuestion]? {
        guard seen.insert(.init(threadId: item.threadId, id: item.itemId)).inserted else { return nil }
        guard !answered.contains(.init(threadId: item.threadId, id: item.itemId)) else { return [] }
        return item.questions.filter { !answered.contains(.init(threadId: item.threadId, id: $0.nativeId)) }
    }

    /// Native acceptance may precede the question item (ordering or replay); remember it for this connection.
    mutating func recordAnswers(threadId: String, ids: [String]) {
        for id in ids { answered.insert(.init(threadId: threadId, id: id)) }
    }
}
