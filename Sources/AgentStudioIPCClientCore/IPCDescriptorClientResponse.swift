import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

package struct IPCDescriptorClientResponse: Sendable {
    package let descriptor: IPCAnyMethodDescriptor
    package let requestID: Int
    package let normalizedResult: IPCValidatedJSON
    let grantHandoff: IPCLegacySessionGrantHandoff?

    func cliResult() throws -> Data {
        guard let grantHandoff else { return normalizedResult.data }
        guard case .object(var fields) = try JSONDecoder().decode(JSONValue.self, from: normalizedResult.data) else {
            throw IPCDescriptorClientFailure(disposition: .deliveryUncertain, reason: .invalidTypedResult)
        }
        fields["grantedSessionToken"] = .string(grantHandoff.token)
        fields["grantExpiresAt"] = .number(grantHandoff.expiresAt.timeIntervalSinceReferenceDate)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(JSONValue.object(fields))
    }
}

/// A timed approval on an existing method adds a credential to its transport
/// result. The method's typed result remains independently validated.
struct IPCLegacySessionGrantHandoff: Sendable {
    let token: String
    let expiresAt: Date

    static func extract(from result: inout JSONValue, method: String) throws -> Self? {
        guard CLIPolicy.guardedLegacyMethods.contains(method), case .object(var fields) = result else { return nil }
        let token = fields.removeValue(forKey: "grantedSessionToken")
        let expiresAt = fields.removeValue(forKey: "grantExpiresAt")
        guard token != nil || expiresAt != nil else { return nil }
        guard case .string(let value) = token, !value.isEmpty,
            case .number(let deadline) = expiresAt, deadline.isFinite
        else { throw IPCDescriptorClientFailure(disposition: .deliveryUncertain, reason: .invalidTypedResult) }
        result = .object(fields)
        return Self(token: value, expiresAt: Date(timeIntervalSinceReferenceDate: deadline))
    }
}

package enum IPCDescriptorClientCallResult: Sendable {
    case success(IPCDescriptorClientResponse)
    case remoteFailure(IPCDescriptorRemoteFailure)
}

package enum IPCDescriptorClientStreamFrame: Sendable {
    case initialResponse(IPCDescriptorClientResponse)
    case notification(String)
    case remoteFailure(IPCDescriptorRemoteFailure)
}

package struct IPCDescriptorRemoteFailure: Error, Sendable {
    package let code: Int
    package let documentedReason: String?
    package let correction: IPCSchemaValidationError?
    package let requiredScope: IPCPermissionScope?
    package let agentRefusal: IPCAgentRefusal?
    package var commandCorrection: IPCCommandErrorCorrection?
}

package enum IPCCommandErrorCorrection: Equatable, Sendable {
    case invalidArguments(fieldPath: String, expected: String)
    case unknownCommand(commandId: String, closestMatches: [String])
}

/// The app refused a pane agent by name. Only the two agent outcomes and a
/// method or command identifier are kept; nothing else from the remote error.
package struct IPCAgentRefusal: Equatable, Sendable {
    package enum Reason: String, Equatable, Sendable {
        case notYetAllowed
        case refusedForAgent
    }

    package let reason: Reason
    /// The refused method or command identifier.
    package let name: String
}

package struct IPCDescriptorClientFailure: Error, Equatable, Sendable {
    package enum Disposition: Equatable, Sendable {
        case notSubmitted
        case endpointUnavailableBeforeSubmission
        case authenticationRejected
        case deliveryUncertain
    }

    package enum Reason: Equatable, Sendable {
        case socketNotFound
        case endpointConnectFailed(errnoCode: Int32)
        case localRequestEncoding
        case authenticationTransport
        case authenticationResponse
        case commandWrite
        case commandResponseMissing
        case responseIDMismatch
        case invalidResponse
        case invalidTypedResult
    }

    package let disposition: Disposition
    package let reason: Reason
}
