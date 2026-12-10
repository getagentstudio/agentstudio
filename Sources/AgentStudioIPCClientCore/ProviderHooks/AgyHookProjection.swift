import AgentStudioProgrammaticControl
import Foundation

package enum AgyHookEventName: String, CaseIterable, Sendable {
    case sessionStart = "SessionStart"
    case preInvocation = "PreInvocation"
    case postInvocation = "PostInvocation"
    case preToolUse = "PreToolUse"
    case postToolUse = "PostToolUse"
    case stop = "Stop"

    static func isGrouped(_ event: String) -> Bool {
        event == preToolUse.rawValue || event == postToolUse.rawValue
    }
}

package struct AgyHookPayload: Decodable, Sendable {
    struct ToolCall: Decodable, Sendable {
        let id: String?
        let name: String?
    }

    let conversationId: String
    let hookEventName: String?
    let cwd: String?
    let modelName: String?
    let invocationNum: InvocationNumber?
    let stepIdx: InvocationNumber?
    let toolCall: ToolCall?
    let error: String?
    let terminationReason: String?
    let termination: String?
    let fullyIdle: Bool?

    // ProtoJSON may use a JSON string for a 64-bit invocation or step number.
    struct InvocationNumber: Decodable, Sendable {
        let identifier: String
        var decimalIdentifier: String? {
            guard !identifier.isEmpty, identifier.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return identifier
        }
        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(UInt64.self) {
                identifier = String(number)
            } else {
                identifier = try value.decode(String.self)
            }
        }
    }
}

package enum AgyHookProjection {
    package static let providerIdentifier = "agy"

    package static func project(
        eventName: AgyHookEventName, payload: AgyHookPayload, occurrenceId: UUID
    ) -> (provider: IPCSessionProviderIdentity, event: IPCSessionEventIdentity)? {
        guard !payload.conversationId.isEmpty,
            payload.hookEventName == nil || payload.hookEventName == eventName.rawValue
        else { return nil }
        let toolId: String?
        let name: IPCSessionEventName
        let failed = payload.error?.isEmpty == false
        switch eventName {
        case .sessionStart: (name, toolId) = (.sessionStart, nil)
        case .preInvocation: (name, toolId) = (.turnStart, nil)
        case .postInvocation: return nil
        case .preToolUse, .postToolUse:
            let identifier: String?
            if let explicit = payload.toolCall?.id, !explicit.isEmpty {
                identifier = explicit
            } else if let step = payload.stepIdx?.decimalIdentifier {
                identifier = "step-\(step)"
            } else {
                identifier = nil
            }
            guard let identifier else { return nil }
            if eventName == .preToolUse {
                name = payload.toolCall?.name == "ask_question" ? .question : .toolActivity
            } else {
                name = failed ? .toolFailed : .toolCompleted
            }
            toolId = identifier
        case .stop:
            switch (payload.terminationReason ?? payload.termination)?.uppercased() {
            case "USER_CANCELED", "CANCELED", "CANCELLED":
                name = .turnAbort
            case "ERROR":
                name = .turnFailed
            default:
                if failed {
                    name = .turnFailed
                } else if payload.fullyIdle == false {
                    return nil
                } else {
                    name = .turnDone
                }
            }
            toolId = nil
        }
        var fields = IPCSessionProviderEventFields()
        if toolId != nil { fields.toolName = payload.toolCall?.name }
        // Attention needs the real tool identity; the native terminal keeps the question and answers.
        if name == .question { fields.questions = [] }
        // Sessions needs a category. Avoid copying provider error content into telemetry.
        if name == .turnFailed || name == .toolFailed { fields.failureSummary = "providerError" }
        return (
            .init(identifier: providerIdentifier, version: "unknown", mode: "cli"),
            .init(
                name: name, conversationId: payload.conversationId,
                turnId: eventName == .sessionStart ? nil : payload.invocationNum?.identifier,
                requestId: nil, toolId: toolId, subagentId: nil, occurrenceId: occurrenceId, providerFields: fields)
        )
    }
}
