import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation
import Testing

@testable import AgentStudio

@Suite("Codex native request and answer contract")
struct CodexNativeRequestCodecTests {
    @Test("A numeric native request ID survives beyond the JSON double exact range")
    func integerIdentifierIsExact() throws {
        let input = Data(
            #"{"id":9007199254740993,"method":"item/tool/requestUserInput","params":{"threadId":"thread-a","turnId":"turn-a","itemId":"item-a","questions":[{"id":"pick","header":"Fixture","question":"Alpha or Beta?","options":[{"label":"Alpha","description":"First"},{"label":"Beta","description":"Second"}]}]}}"#
                .utf8)
        let prompt = try CodexNativeRequestCodec.decode(input)
        #expect(prompt.requestId == .integer(9_007_199_254_740_993))
        #expect(prompt.threadId == "thread-a")
        #expect(
            prompt.form
                == .choice(
                    options: [.init(id: "Alpha", label: "Alpha"), .init(id: "Beta", label: "Beta")],
                    allowsMultiple: false))
        let reply = try prompt.reply(to: .choices(ids: ["Beta"]))
        #expect(String(bytes: reply, encoding: .utf8)?.contains("9007199254740993") == true)
        let decoded = try JSONDecoder().decode(Reply.self, from: reply)
        #expect(decoded.id == .integer(9_007_199_254_740_993))
        #expect(decoded.result.answers?["pick"]?.answers == ["Beta"])
    }

    @Test("Multiple native questions retain their own answer IDs and free text")
    func multipleQuestionsRetainIdentity() throws {
        let input = Data(
            #"{"id":"native-7","method":"item/tool/requestUserInput","params":{"threadId":"thread-b","turnId":"turn-b","itemId":"item-b","questions":[{"id":"colour","header":"Colour","question":"Which colour?","options":[{"label":"Blue","description":"Cool"}]},{"id":"note","header":"Note","question":"What note?","isOther":true,"options":null}]}}"#
                .utf8)
        let prompt = try CodexNativeRequestCodec.decode(input)
        guard case .elicitation(let schema) = prompt.form else {
            Issue.record("Expected a form for both questions")
            return
        }
        #expect(schema.required == ["colour", "note"])
        let reply = try prompt.reply(
            to: .form(values: .init(properties: ["colour": .string(value: "Blue"), "note": .string(value: "α, β")])))
        let decoded = try JSONDecoder().decode(Reply.self, from: reply)
        #expect(decoded.id == .string("native-7"))
        #expect(decoded.result.answers?["colour"]?.answers == ["Blue"])
        #expect(decoded.result.answers?["note"]?.answers == ["α, β"])
        #expect(throws: (any Error).self) {
            try prompt.reply(to: .form(values: .init(properties: ["other-question": .string(value: "wrong")])))
        }
    }

    @Test("A native secret question is not projected into ordinary persisted app forms")
    func secretRequiresNativeSurface() {
        let input = Data(
            #"{"id":1,"method":"item/tool/requestUserInput","params":{"threadId":"t","turnId":"u","itemId":"i","questions":[{"id":"secret","header":"Secret","question":"Enter credential","isSecret":true}]}}"#
                .utf8)
        #expect(throws: (any Error).self) { try CodexNativeRequestCodec.decode(input) }
    }

    @Test(
        "Command approval exposes requested permissions and returns a one-time native decision",
        arguments: [IPCPaneApprovalDecision.approve, .deny])
    func approvalDoesNotCreateGrant(decision: IPCPaneApprovalDecision) throws {
        let input = Data(
            #"{"id":"approval-1","method":"item/commandExecution/requestApproval","params":{"threadId":"t","turnId":"u","itemId":"i","command":"printf fixture","cwd":"/fixture","reason":"Run fixture","availableDecisions":["accept","acceptForSession","decline"],"additionalPermissions":{"network":true},"networkApprovalContext":{"host":"fixture.invalid"}}}"#
                .utf8)
        let prompt = try CodexNativeRequestCodec.decode(input)
        #expect(prompt.form == .approval)
        #expect(prompt.body.contains("printf fixture"))
        #expect(prompt.body.contains("Additional permissions"))
        #expect(prompt.body.contains("fixture.invalid"))
        let decoded = try JSONDecoder().decode(
            Reply.self, from: prompt.reply(to: .decision(decision: decision, reason: nil)))
        #expect(decoded.result.decision == (decision == .approve ? "accept" : "decline"))
    }

    @Test(
        "A managed humanCommand checkpoint is the same explicit one-time accept or decline",
        arguments: [IPCPaneApprovalDecision.approve, .deny])
    func humanCommandIsOneTimeDecision(decision: IPCPaneApprovalDecision) throws {
        let input = Data(
            #"{"id":"approval-h","method":"item/commandExecution/requestApproval","params":{"kind":"humanCommand","threadId":"t","turnId":"u","itemId":"i","startedAtMs":1,"approvalId":"a-1","command":"deploy fixture","cwd":"/fixture","availableDecisions":["accept","decline","cancel"]}}"#
                .utf8)
        let prompt = try CodexNativeRequestCodec.decode(input)
        #expect(prompt.form == .approval)
        #expect(prompt.body.contains("deploy fixture"))
        let decoded = try JSONDecoder().decode(
            Reply.self, from: prompt.reply(to: .decision(decision: decision, reason: nil)))
        #expect(decoded.id == .string("approval-h"))
        #expect(decoded.result.decision == (decision == .approve ? "accept" : "decline"))
    }

    @Test(
        "An accept-or-cancel command approval remains answerable without creating a policy grant",
        arguments: [IPCPaneApprovalDecision.approve, .deny])
    func cancellationDenialUsesAdvertisedDecision(decision: IPCPaneApprovalDecision) throws {
        let input = Data(
            #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"kind":"command","threadId":"thread-cancel","turnId":"turn-cancel","itemId":"command-cancel","command":"printf native-command-deny-fixture","cwd":"/fixture","availableDecisions":["accept",{"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["printf","native-command-deny-fixture"]}},"cancel"]}}"#
                .utf8)

        let prompt = try CodexNativeRequestCodec.decode(input)
        let decoded = try JSONDecoder().decode(
            Reply.self, from: prompt.reply(to: .decision(decision: decision, reason: nil)))

        #expect(prompt.form == .approval)
        #expect(decoded.id == .integer(0))
        #expect(decoded.result.decision == (decision == .approve ? "accept" : "cancel"))
    }

    @Test("Unsupported approval kinds and decision sets stay on the native surface")
    func unsupportedApprovalsRequireTerminal() {
        let stdin = Data(
            #"{"id":2,"method":"item/commandExecution/requestApproval","params":{"kind":"writeStdin","threadId":"t","turnId":"u","itemId":"i","command":"y"}}"#
                .utf8)
        #expect(throws: (any Error).self) { try CodexNativeRequestCodec.decode(stdin) }
        let requiresSessionGrant = Data(
            #"{"id":3,"method":"item/commandExecution/requestApproval","params":{"kind":"command","threadId":"t","turnId":"u","itemId":"i","command":"deploy","availableDecisions":["acceptForSession","cancel"]}}"#
                .utf8)
        #expect(throws: (any Error).self) { try CodexNativeRequestCodec.decode(requiresSessionGrant) }
        let noDenial = Data(
            #"{"id":4,"method":"item/commandExecution/requestApproval","params":{"kind":"command","threadId":"t","turnId":"u","itemId":"i","command":"deploy","availableDecisions":["accept"]}}"#
                .utf8)
        #expect(throws: (any Error).self) { try CodexNativeRequestCodec.decode(noDenial) }
    }

    private struct Reply: Decodable {
        struct Result: Decodable {
            struct Answer: Decodable { let answers: [String] }
            let answers: [String: Answer]?
            let decision: String?
        }
        let id: CodexNativeRPCIdentifier
        let result: Result
    }
}
