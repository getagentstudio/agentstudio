import Foundation

#if canImport(CryptoKit)
    import CryptoKit
#endif

/// The native providers whose sessions may report facts and deliver callback
/// answers through `native.session.event` and `native.request.ask`. The
/// identifiers are the wire provider identities the hook projections already
/// report, and the claim providers the CLI derives from a decoded hook payload.
package enum IPCNativeSessionProvider {
    package static let claudeCode = ClaudeCodeProviderIdentity.identifier
    package static let codex = "codex"
    package static let agy = "agy"

    package static let identifiers: Set<String> = [claudeCode, codex, agy]

    package static func isKnown(_ identifier: String) -> Bool { identifiers.contains(identifier) }
}

/// One actual native lifecycle or tool fact. It names no pane: the owning app
/// port validates the reporting process and session, discovers the native
/// connection and may associate a pane itself. It never infers a pane from a
/// working directory, focus or credential.
package struct IPCNativeSessionEventParams: Codable, Equatable, Sendable, IPCSchemaProviding {
    package let provider: IPCSessionProviderIdentity
    package let event: IPCSessionEventIdentity
    /// Metadata only: `IPCNativeToolSignature` of the native tool input for a
    /// pre-tool, permission or post-tool fact. The raw input is never sent.
    package let toolSignature: String?
    package let codexSocketPath: String?
    package let correlationId: UUID

    package init(
        provider: IPCSessionProviderIdentity, event: IPCSessionEventIdentity, toolSignature: String? = nil,
        codexSocketPath: String? = nil, correlationId: UUID
    ) {
        self.provider = provider
        self.event = event
        self.toolSignature = toolSignature
        self.codexSocketPath = codexSocketPath
        self.correlationId = correlationId
    }

    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(fields: [
            .init(
                name: "provider", description: "Native provider identity; one of claude-code, codex or agy",
                schema: try IPCSessionProviderIdentity.ipcSchema()),
            .init(
                name: "event", description: "Actual native lifecycle or tool fact",
                schema: try IPCSessionEventIdentity.ipcSchema()),
            .optional(
                "toolSignature",
                description: "Lowercase hex SHA-256 of the canonical sorted-key JSON tool input; metadata only",
                schema: IPCNativeToolSignature.schema),
            .optional(
                "codexSocketPath", description: "Codex native API endpoint reported by the provider, when known",
                schema: .string(minimumLength: 1)),
            IPCRequestSchemaFields.correlation,
        ])
    }
}

package enum IPCNativeSessionEventDisposition: String, Codable, CaseIterable, Equatable, Sendable,
    IPCSchemaProviding
{
    /// The owning port verified the reporting process and recorded the fact.
    case accepted
    /// The fact was well formed but the port had no use for it. Not a refusal.
    case ignored
}

package struct IPCNativeSessionEventResult: Codable, Equatable, Sendable, IPCSchemaProviding {
    package let disposition: IPCNativeSessionEventDisposition
    package let correlationId: UUID

    package init(disposition: IPCNativeSessionEventDisposition, correlationId: UUID) {
        self.disposition = disposition
        self.correlationId = correlationId
    }

    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(fields: [
            .init(
                name: "disposition", description: "Explicit acknowledgement of the reported fact",
                schema: try IPCNativeSessionEventDisposition.ipcSchema()),
            IPCRequestSchemaFields.correlation,
        ])
    }
}

/// One native provider callback waiting for an app submission. The answer is
/// delivered to this callback only; it is not proof that the provider accepted
/// it. Withdrawal, staleness, expiry and unavailability never mean allow.
package struct IPCNativeRequestAskParams: Codable, Equatable, Sendable, IPCSchemaProviding {
    /// The callback invocation's own UUIDv7.
    package let requestId: UUID
    package let provider: IPCSessionProviderIdentity
    package let conversationId: String
    /// The provider's own native turn identity from the callback payload, when
    /// present. A permission callback may carry no tool identity, so the app's
    /// strict join is process, session, this turn and tool identity or
    /// signature. Never inferred when the payload has none.
    package let turnId: String?
    package let toolId: String?
    package let toolSignature: String?
    package let toolName: String?
    package let body: String
    package let reason: IPCPaneAskReason
    package let form: IPCPaneAskForm
    package let deadline: Date
    package let correlationId: UUID

    package init(
        requestId: UUID, provider: IPCSessionProviderIdentity, conversationId: String, turnId: String? = nil,
        toolId: String?, toolSignature: String?, toolName: String?, body: String, reason: IPCPaneAskReason,
        form: IPCPaneAskForm, deadline: Date, correlationId: UUID
    ) {
        self.requestId = requestId
        self.provider = provider
        self.conversationId = conversationId
        self.turnId = turnId
        self.toolId = toolId
        self.toolSignature = toolSignature
        self.toolName = toolName
        self.body = body
        self.reason = reason
        self.form = form
        self.deadline = deadline
        self.correlationId = correlationId
    }

    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(fields: [
            .init(name: "requestId", description: "Callback invocation UUIDv7", schema: IPCSchemaScalars.uuid),
            .init(
                name: "provider", description: "Native provider identity; one of claude-code, codex or agy",
                schema: try IPCSessionProviderIdentity.ipcSchema()),
            .init(
                name: "conversationId", description: "Native session identity from the callback payload",
                schema: .string(minimumLength: 1)),
            .optional(
                "turnId", description: "Native turn identity from the callback payload, unchanged, when present",
                schema: .string(minimumLength: 1)),
            .optional("toolId", description: "Native tool identity, unchanged, when present", schema: .string()),
            .optional(
                "toolSignature",
                description: "Lowercase hex SHA-256 of the canonical sorted-key JSON tool input; metadata only",
                schema: IPCNativeToolSignature.schema),
            .optional("toolName", description: "Native tool name", schema: .string()),
            .init(name: "body", description: "Readable request; the pane ask body limits apply", schema: .string()),
            .init(name: "reason", description: "Why the provider is waiting", schema: try IPCPaneAskReason.ipcSchema()),
            .init(name: "form", description: "Answer form", schema: try IPCPaneAskForm.ipcSchema()),
            .init(name: "deadline", description: "Human answer deadline", schema: .number()),
            IPCRequestSchemaFields.correlation,
        ])
    }
}

/// The tool signature both sides compute: lowercase hexadecimal SHA-256 of the
/// canonical JSON text of a native tool input. Canonical text has no
/// insignificant whitespace; object keys sort by their UTF-8 bytes; strings
/// escape only `"`, `\` and control characters (`\b \f \n \r \t`, otherwise
/// `\u00XX`); integral numbers whose magnitude is below 2^53 print as integers;
/// other finite numbers print as Swift's shortest round-trip `Double`
/// description. It is a join key, never a credential or a stored input.
package enum IPCNativeToolSignature {
    package static let schema = IPCJSONSchema.string(minimumLength: 64, maximumLength: 64, pattern: "^[0-9a-f]{64}$")

    package enum Failure: Error, Equatable, Sendable {
        case notJSON
        case nonFiniteNumber
        case unsupportedValue
        case hashUnavailable
    }

    package static func signature(toolInputJSON data: Data) throws -> String {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw Failure.notJSON
        }
        return try signature(jsonObject: object)
    }

    package static func signature(jsonObject: Any) throws -> String {
        let canonical = try canonicalJSON(jsonObject)
        #if canImport(CryptoKit)
            return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
        #else
            throw Failure.hashUnavailable
        #endif
    }

    package static func canonicalJSON(_ value: Any) throws -> String {
        var output = ""
        try append(value, to: &output)
        return output
    }

    private static let exactIntegerBound = 9_007_199_254_740_992.0

    private static func append(_ value: Any, to output: inout String) throws {
        switch value {
        case is NSNull:
            output += "null"
        case let text as String:
            appendString(text, to: &output)
        case let number as NSNumber:
            try appendNumber(number, to: &output)
        case let array as [Any]:
            output += "["
            for (index, element) in array.enumerated() {
                if index > 0 { output += "," }
                try append(element, to: &output)
            }
            output += "]"
        case let object as [String: Any]:
            output += "{"
            let keys = object.keys.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
            for (index, key) in keys.enumerated() {
                if index > 0 { output += "," }
                appendString(key, to: &output)
                output += ":"
                guard let element = object[key] else { throw Failure.unsupportedValue }
                try append(element, to: &output)
            }
            output += "}"
        default:
            throw Failure.unsupportedValue
        }
    }

    private static func appendNumber(_ number: NSNumber, to output: inout String) throws {
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            output += number.boolValue ? "true" : "false"
            return
        }
        if !CFNumberIsFloatType(number), !(number is NSDecimalNumber) {
            output += String(number.int64Value)
            return
        }
        let double = number.doubleValue
        guard double.isFinite else { throw Failure.nonFiniteNumber }
        if double.rounded(.towardZero) == double, abs(double) < exactIntegerBound {
            output += String(Int64(double))
        } else {
            output += "\(double)"
        }
    }

    private static func appendString(_ text: String, to output: inout String) {
        output += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\u{08}": output += "\\b"
            case "\u{0C}": output += "\\f"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        output += "\""
    }
}
