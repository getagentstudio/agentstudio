import AgentStudioIPCTransport
import Foundation
import Testing

@testable import AgentStudio

/// Pure JSON builders for native `item/completed` items, outside the suite so attribute arguments can use them.
private enum AsyncItemJSON {
    static func agentMessage(id: String, delivery: String? = "async", questions: [JSONValue]) -> JSONValue {
        .object([
            "type": .string("agentMessage"), "id": .string(id), "text": .string("rendered"),
            "phase": .string("finalAnswer"), "memoryCitation": .null,
            "delivery": delivery.map(JSONValue.string) ?? .null, "questions": .array(questions),
        ])
    }

    static func userMessage(_ content: [JSONValue]) -> JSONValue {
        .object([
            "type": .string("userMessage"), "id": .string("user-1"), "clientId": .null, "content": .array(content),
        ])
    }

    static func text(_ value: String) -> JSONValue {
        .object(["type": .string("text"), "text": .string(value), "text_elements": .array([])])
    }
}

@Suite("Codex native asynchronous question contract")
struct CodexNativeAsyncQuestionsTests {
    private typealias Codec = CodexNativeAsyncQuestionCodec

    @Test("A completed async agent message becomes one question per native index with stable IDs")
    func asyncItemDecodesPerQuestion() throws {
        let colour: JSONValue = .object([
            "title": .string("Which colour?"), "options": .array([.string("Blue"), .string("Green")]),
        ])
        let note: JSONValue = .object(["title": .string("Any note?"), "options": .null])
        let event = try Self.decodeCompleted(AsyncItemJSON.agentMessage(id: "call-1", questions: [colour, note]))
        guard case .questions(let item)? = event else {
            Issue.record("Expected native async questions, got \(String(describing: event))")
            return
        }
        #expect(item.threadId == "thread-a")
        #expect(item.turnId == "turn-a")
        #expect(item.itemId == "call-1")
        #expect(
            item.questions.map(\.nativeId) == [
                #"["request_user_input_async","call-1",0]"#, #"["request_user_input_async","call-1",1]"#,
            ])
        #expect(item.questions.map(\.index) == [0, 1])
        #expect(item.questions[0].options == ["Blue", "Green"])
        #expect(item.questions[0].body == "Which colour?\n- Blue\n- Green")
        #expect(item.questions[1].body == "Any note?")
    }

    @Test("Question identity is compact JSON with serde_json escaping and round-trips as the native triple")
    func questionIdentityEscapesExactly() throws {
        let itemId = "a\"b\\c\nd é/\u{1}"
        let id = try #require(Codec.questionId(itemId: itemId, index: 2))
        #expect(id == #"["request_user_input_async","a\"b\\c\nd é/\u0001",2]"#)
        let decoded = try JSONDecoder().decode([JSONValue].self, from: Data(id.utf8))
        #expect(decoded == [.string("request_user_input_async"), .string(itemId), .number(2)])
    }

    @Test("An identity longer than 512 UTF-8 bytes is unrepresentable and opens nothing")
    func overlongIdentityIsRefused() throws {
        #expect(Codec.questionId(itemId: String(repeating: "x", count: 479), index: 0)?.utf8.count == 512)
        #expect(Codec.questionId(itemId: String(repeating: "x", count: 480), index: 0) == nil)
        let long = AsyncItemJSON.agentMessage(
            id: String(repeating: "x", count: 480), questions: [.object(["title": .string("Long?")])])
        #expect(try Self.decodeCompleted(long) == nil)
    }

    @Test(
        "Malformed, non-async, and unrelated notifications never become requests",
        arguments: [
            AsyncItemJSON.agentMessage(
                id: "call-1", delivery: nil, questions: [.object(["title": .string("Q?")])]),
            AsyncItemJSON.agentMessage(id: "call-1", questions: []),
            AsyncItemJSON.agentMessage(id: "call-1", questions: [.object(["title": .string("  ")])]),
            AsyncItemJSON.agentMessage(
                id: "call-1", questions: [.object(["title": .string("Q?"), "options": .array([])])]),
            AsyncItemJSON.agentMessage(
                id: "call-1", questions: [.object(["title": .string("Q?"), "options": .array([.string(" ")])])]),
            AsyncItemJSON.agentMessage(id: "", questions: [.object(["title": .string("Q?")])]),
            .object(["type": .string("agentMessage"), "id": .string("call-1"), "delivery": .string("async")]),
            .object(["type": .string("commandExecution"), "id": .string("cmd-1"), "command": .string("ls")]),
            .object(["type": .string("userMessage"), "id": .string("user-1")]),
        ])
    func invalidItemsAreIgnored(item: JSONValue) throws {
        #expect(try Self.decodeCompleted(item) == nil)
    }

    @Test("Notifications other than completed items and terminal turns are ignored")
    func unrelatedMethodsAreIgnored() throws {
        let item = AsyncItemJSON.agentMessage(id: "call-1", questions: [.object(["title": .string("Q?")])])
        #expect(Codec.decode(method: "item/started", data: try Self.completed(item)) == nil)
        #expect(Codec.decode(method: "item/completed", data: Data(#"{"method":"item/completed"}"#.utf8)) == nil)
        #expect(Codec.decode(method: "item/completed", data: Data("not json".utf8)) == nil)
    }

    @Test("The reply envelope is exact: field spelling, order, escaping, and normalized title")
    func replyEnvelopeIsExact() throws {
        let id = #"["request_user_input_async","call-1",0]"#
        let reply = try #require(Codec.reply(questionId: id, title: "Which\r\ncolour?", answer: "Grün \"teal\"\nlast"))
        let expected = #"""
            <send_user_message_question_reply>
            [{"answer":"Grün \"teal\"\nlast","question":"Which  colour?","questionItemId":"[\"request_user_input_async\",\"call-1\",0]"}]
            </send_user_message_question_reply>
            """#
        #expect(reply == expected)
        #expect(Codec.replyIds(text: reply) == [id])
    }

    @Test("Arbitrary UTF-8 answers survive the envelope unchanged")
    func arbitraryAnswerRoundTrips() throws {
        let id = #"["request_user_input_async","call-1",1]"#
        let answer = "選択肢 B 😀 \u{1}\t\\ / \"quoted\"\r\nnext"
        let reply = try #require(Codec.reply(questionId: id, title: "Note?", answer: answer))
        let json = reply.dropFirst(Codec.replyOpen.count).dropLast(Codec.replyClose.count)
        let decoded = try JSONDecoder().decode([[String: String]].self, from: Data(json.utf8))
        #expect(decoded == [["answer": answer, "question": "Note?", "questionItemId": id]])
    }

    @Test("Titles keep the longest prefix of at most 512 UTF-8 bytes on a scalar boundary")
    func titleIsBoundedOnScalarBoundary() {
        #expect(Codec.normalizedTitle(String(repeating: "é", count: 300)) == String(repeating: "é", count: 256))
        let emoji = Codec.normalizedTitle("a" + String(repeating: "😀", count: 200))
        #expect(emoji == "a" + String(repeating: "😀", count: 127))
        #expect(emoji.utf8.count == 509)
        #expect(Codec.normalizedTitle("one\ntwo\rthree") == "one two three")
    }

    @Test("Answers are delivered by turn/start with only the thread and one exact text input")
    func turnStartCarriesOnlyThreadAndInput() throws {
        let fields = Codec.turnStart(requestId: "agentstudio.answer.fixture", threadId: "thread-a", text: "reply")
        let decoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(JSONValue.object(fields)))
        guard case .object(let root) = decoded, case .object(let params)? = root["params"] else {
            Issue.record("Expected a JSON-RPC request object")
            return
        }
        #expect(root["id"] == .string("agentstudio.answer.fixture"))
        #expect(root["method"] == .string("turn/start"))
        #expect(Set(params.keys) == ["threadId", "input"])
        #expect(params["threadId"] == .string("thread-a"))
        #expect(
            params["input"]
                == .array([.object(["type": .string("text"), "text": .string("reply"), "text_elements": .array([])])]))
    }

    @Test("A completed user message carrying an envelope is native acceptance for its question IDs")
    func userMessageReplyIsAcceptance() throws {
        let id = #"["request_user_input_async","call-1",0]"#
        let reply = try #require(Codec.reply(questionId: id, title: "Which colour?", answer: "Blue"))
        let accepted = CodexNativeAsyncEvent.answers(threadId: "thread-a", ids: [id])
        #expect(try Self.decodeCompleted(AsyncItemJSON.userMessage([AsyncItemJSON.text(reply)])) == accepted)
        let skill: JSONValue = .object(["type": .string("skill"), "name": .string("s"), "path": .string("/s")])
        #expect(try Self.decodeCompleted(AsyncItemJSON.userMessage([skill, AsyncItemJSON.text(reply)])) == accepted)
        let prefixed = "# Context from my IDE setup:\nopen files\n## My request for Codex:\n\(reply)"
        #expect(try Self.decodeCompleted(AsyncItemJSON.userMessage([AsyncItemJSON.text(prefixed)])) == accepted)
    }

    @Test("A single reply object and the older whole-message identity are both recognised")
    func singleObjectReplyIsRecognised() {
        let text = """
            <send_user_message_question_reply>
            {"answer":"a","question":"q","questionItemId":"call-1"}
            </send_user_message_question_reply>
            """
        #expect(Codec.replyIds(text: text) == ["call-1"])
    }

    @Test("Text that is not exactly one complete envelope is ordinary input, never acceptance")
    func nonEnvelopeTextIsNotAcceptance() throws {
        let id = #"["request_user_input_async","call-1",0]"#
        let reply = try #require(Codec.reply(questionId: id, title: "Q?", answer: "A"))
        #expect(Codec.replyIds(text: "hello") == nil)
        #expect(Codec.replyIds(text: reply + " trailing") == nil)
        let empty = "\(Codec.replyOpen)\n[]\n\(Codec.replyClose)"
        #expect(Codec.replyIds(text: empty) == nil)
        let ordinary = CodexNativeAsyncEvent.ordinaryInput(threadId: "thread-a")
        let twoTexts = AsyncItemJSON.userMessage([AsyncItemJSON.text(reply), AsyncItemJSON.text(reply)])
        #expect(try Self.decodeCompleted(twoTexts) == ordinary)
        let trailing = AsyncItemJSON.userMessage([AsyncItemJSON.text(reply + " trailing")])
        #expect(try Self.decodeCompleted(trailing) == ordinary)
    }

    @Test("Ordinary native user input supersedes without naming or answering any question")
    func ordinaryUserMessageSupersedes() throws {
        let ordinary = CodexNativeAsyncEvent.ordinaryInput(threadId: "thread-a")
        #expect(try Self.decodeCompleted(AsyncItemJSON.userMessage([AsyncItemJSON.text("hello")])) == ordinary)
        // Prose that names a question ID or quotes an answer is still not a structured reply.
        let prose = AsyncItemJSON.text(#"My answer to ["request_user_input_async","call-1",0] is Blue"#)
        #expect(try Self.decodeCompleted(AsyncItemJSON.userMessage([prose])) == ordinary)
        // A valid envelope stays selective: it names only its own question.
        let id = #"["request_user_input_async","call-1",1]"#
        let reply = try #require(Codec.reply(questionId: id, title: "Second?", answer: "Green"))
        #expect(
            try Self.decodeCompleted(AsyncItemJSON.userMessage([AsyncItemJSON.text(reply)]))
                == .answers(threadId: "thread-a", ids: [id]))
    }

    @Test("Only interrupted or failed turns retire async questions; successful completion does not")
    func onlyAbandonedTurnsEndQuestions() {
        func turn(_ status: String) -> Data {
            Data(
                #"{"method":"turn/completed","params":{"threadId":"thread-a","turn":{"id":"turn-a","items":[],"status":"\#(status)"}}}"#
                    .utf8)
        }
        let abandoned = CodexNativeAsyncEvent.turnInterruptedOrFailed(threadId: "thread-a", turnId: "turn-a")
        for status in ["interrupted", "failed"] {
            #expect(Codec.decode(method: "turn/completed", data: turn(status)) == abandoned)
        }
        for status in ["completed", "inProgress", "somethingNew"] {
            #expect(Codec.decode(method: "turn/completed", data: turn(status)) == nil)
        }
    }

    @Test("Native acceptance seen before its question item suppresses only that question on the same thread")
    func acceptanceBeforeQuestionSuppressesReopen() throws {
        let item = try Self.item(id: "call-1", titles: ["First?", "Second?"])
        var ledger = CodexNativeAsyncQuestionLedger()
        ledger.recordAnswers(threadId: "other-thread", ids: [item.questions[0].nativeId])
        ledger.recordAnswers(threadId: "thread-a", ids: [item.questions[1].nativeId])
        let first = ledger.admit(item)
        let duplicate = ledger.admit(item)
        #expect(first?.map(\.nativeId) == [item.questions[0].nativeId])
        #expect(duplicate == nil)
    }

    @Test("An older whole-message acceptance suppresses every question in that item")
    func wholeMessageAcceptanceSuppressesItem() throws {
        let item = try Self.item(id: "call-2", titles: ["First?", "Second?"])
        var ledger = CodexNativeAsyncQuestionLedger()
        ledger.recordAnswers(threadId: "thread-a", ids: ["call-2"])
        let admitted = ledger.admit(item)
        #expect(admitted?.isEmpty == true)
    }

    // MARK: Fixtures

    private static func completed(_ item: JSONValue) throws -> Data {
        try JSONEncoder().encode(
            JSONValue.object([
                "method": .string("item/completed"),
                "params": .object([
                    "threadId": .string("thread-a"), "turnId": .string("turn-a"), "completedAtMs": .number(1),
                    "item": item,
                ]),
            ]))
    }

    private static func decodeCompleted(_ item: JSONValue) throws -> CodexNativeAsyncEvent? {
        Codec.decode(method: "item/completed", data: try completed(item))
    }

    private static func item(id: String, titles: [String]) throws -> CodexNativeAsyncItem {
        let data = try completed(
            AsyncItemJSON.agentMessage(id: id, questions: titles.map { .object(["title": .string($0)]) }))
        guard case .questions(let item)? = Codec.decode(method: "item/completed", data: data) else {
            throw FixtureFailure.notQuestions
        }
        return item
    }

    private enum FixtureFailure: Error { case notQuestions }
}
