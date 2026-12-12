import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

enum CodexNativeRPCIdentifier: Hashable, Codable, Sendable {
    case string(String)
    case integer(Int64)

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            self = .integer(try container.decode(Int64.self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        }
    }
}

/// Native protocol values remain independent of a pane and of the app's IPC request IDs.
struct CodexNativePrompt: Sendable {
    enum ApprovalDenialBehavior: String, Sendable {
        case continueTurn = "decline"
        case cancelTurn = "cancel"

        var denialExplanation: String? {
            switch self {
            case .continueTurn: nil
            case .cancelTurn: "Denying this request cancels the current turn."
            }
        }
    }

    enum Response: Sendable {
        case questions(ids: [String])
        case approval(denialBehavior: ApprovalDenialBehavior)
    }

    let requestId: CodexNativeRPCIdentifier
    let threadId: String
    let turnId: String
    let itemId: String
    let body: String
    let reason: IPCPaneAskReason
    let form: IPCPaneAskForm
    let response: Response

    func reply(to answer: IPCPaneAskAnswerValue) throws -> Data {
        let result: CodexNativeRequestCodec.ReplyResult
        switch (response, answer) {
        case (.approval(let denialBehavior), .decision(let decision, _)):
            result = .approval(decision == .approve ? "accept" : denialBehavior.rawValue)
        case (.questions(let ids), .choices(let selected)) where ids.count == 1:
            result = .questions([ids[0]: .init(answers: selected)])
        case (.questions(let ids), .text(let value)) where ids.count == 1:
            result = .questions([ids[0]: .init(answers: [value])])
        case (.questions(let ids), .form(let values)):
            guard Set(values.properties.keys) == Set(ids) else { throw CodexNativeRequestCodec.Failure.invalidAnswer }
            var answers: [String: CodexNativeRequestCodec.QuestionAnswer] = [:]
            for id in ids {
                guard case .string(let value)? = values.properties[id] else {
                    throw CodexNativeRequestCodec.Failure.invalidAnswer
                }
                answers[id] = .init(answers: [value])
            }
            result = .questions(answers)
        default: throw CodexNativeRequestCodec.Failure.invalidAnswer
        }
        return try JSONEncoder().encode(CodexNativeRequestCodec.Reply(id: requestId, result: result))
    }
}

enum CodexNativeRequestCodec {
    enum Failure: Error { case unsupportedMethod, requiresTerminal, invalidQuestions, invalidAnswer }

    struct Envelope: Decodable {
        let id: CodexNativeRPCIdentifier
        let method: String
    }

    private struct Question: Decodable, Sendable {
        struct Option: Decodable, Sendable {
            let label: String
            let description: String
        }
        let id: String
        let header: String
        let question: String
        let isOther: Bool?
        let isSecret: Bool?
        let options: [Option]?
    }

    private struct QuestionParams: Decodable {
        let threadId: String
        let turnId: String
        let itemId: String
        let questions: [Question]
    }

    private struct ApprovalParams: Decodable {
        let threadId: String
        let turnId: String
        let itemId: String
        let command: String?
        let cwd: String?
        let reason: String?
        let availableDecisions: [JSONValue]?
        let additionalPermissions: JSONValue?
        let networkApprovalContext: JSONValue?
        let kind: String?
    }

    private struct Request<Parameters: Decodable>: Decodable {
        let id: CodexNativeRPCIdentifier
        let method: String
        let params: Parameters
    }

    static func decode(_ data: Data) throws -> CodexNativePrompt {
        let decoder = JSONDecoder()
        let envelope = try decoder.decode(Envelope.self, from: data)
        switch envelope.method {
        case "item/tool/requestUserInput":
            return try question(decoder.decode(Request<QuestionParams>.self, from: data))
        case "item/commandExecution/requestApproval":
            return try approval(decoder.decode(Request<ApprovalParams>.self, from: data))
        default: throw Failure.unsupportedMethod
        }
    }

    private static func question(_ request: Request<QuestionParams>) throws -> CodexNativePrompt {
        let params = request.params
        guard !params.questions.isEmpty,
            Set(params.questions.map(\.id)).count == params.questions.count,
            params.questions.allSatisfy({ !$0.id.isEmpty && !$0.question.isEmpty })
        else { throw Failure.invalidQuestions }
        guard !params.questions.contains(where: { $0.isSecret == true }) else { throw Failure.requiresTerminal }
        let body = params.questions.map { question in
            let choices = question.options?.map { "\($0.label): \($0.description)" }.joined(separator: "\n")
            return [question.header, question.question, choices].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: "\n")
        }.joined(separator: "\n\n")
        let form: IPCPaneAskForm
        if params.questions.count == 1, let only = params.questions.first {
            if let options = only.options, !options.isEmpty, only.isOther != true {
                form = .choice(options: options.map { .init(id: $0.label, label: $0.label) }, allowsMultiple: false)
            } else {
                form = .freeText(placeholder: nil)
            }
        } else {
            form = .elicitation(
                schema: .init(
                    properties: params.questions.map { question in
                        .init(
                            name: question.id, title: question.question, description: question.header,
                            type: .string(
                                choices: question.isOther == true ? nil : question.options?.map(\.label),
                                minLength: nil, maxLength: nil, format: nil))
                    }, required: params.questions.map(\.id)))
        }
        return .init(
            requestId: request.id, threadId: params.threadId, turnId: params.turnId, itemId: params.itemId,
            body: body, reason: .question, form: form, response: .questions(ids: params.questions.map(\.id)))
    }

    private static func approval(_ request: Request<ApprovalParams>) throws -> CodexNativePrompt {
        let params = request.params
        guard let command = params.command, !command.isEmpty else { throw Failure.requiresTerminal }
        // A managed `humanCommand` checkpoint requires a fresh one-time decision. Other kinds
        // (for example `writeStdin`) stay on the native surface.
        guard params.kind == nil || params.kind == "command" || params.kind == "humanCommand" else {
            throw Failure.requiresTerminal
        }
        let denialBehavior: CodexNativePrompt.ApprovalDenialBehavior
        if let decisions = params.availableDecisions {
            guard decisions.contains(.string("accept")) else {
                throw Failure.requiresTerminal
            }
            if decisions.contains(.string("decline")) {
                denialBehavior = .continueTurn
            } else if decisions.contains(.string("cancel")) {
                denialBehavior = .cancelTurn
            } else {
                throw Failure.requiresTerminal
            }
        } else {
            denialBehavior = .continueTurn
        }
        let body = [
            params.reason, denialBehavior.denialExplanation, params.cwd.map { "Directory: \($0)" }, command,
            try context("Additional permissions", params.additionalPermissions),
            try context("Network approval", params.networkApprovalContext),
        ].compactMap { $0 }
            .joined(separator: "\n\n")
        return .init(
            requestId: request.id, threadId: params.threadId, turnId: params.turnId, itemId: params.itemId,
            body: body, reason: .approval, form: .approval, response: .approval(denialBehavior: denialBehavior))
    }

    private static func context(_ title: String, _ value: JSONValue?) throws -> String? {
        guard let value, value != .null else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let text = String(data: try encoder.encode(value), encoding: .utf8) else {
            throw Failure.requiresTerminal
        }
        return "\(title):\n\(text)"
    }

    struct QuestionAnswer: Encodable { let answers: [String] }
    struct Reply: Encodable {
        let id: CodexNativeRPCIdentifier
        let result: ReplyResult
    }

    enum ReplyResult: Encodable {
        case questions([String: QuestionAnswer])
        case approval(String)
        private enum CodingKeys: String, CodingKey { case answers, decision }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .questions(let answers): try container.encode(answers, forKey: .answers)
            case .approval(let decision): try container.encode(decision, forKey: .decision)
            }
        }
    }
}
