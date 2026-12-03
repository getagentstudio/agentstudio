import AgentStudioProgrammaticControl
import Foundation

/// Spaced shell verbs select the same compiled descriptors as dotted RPC names.
enum IPCControlCLIVerb: String, CaseIterable {
    case startPane = "pane.start"
    case restorePane = "pane.restore"
    case runActions = "actions.run"
    case actionStatus = "actions.status"

    var shellCommand: String { rawValue.replacingOccurrences(of: ".", with: " ") }

    static func canonicalArguments(_ arguments: [String]) -> [String] {
        guard arguments.count >= 2,
            let verb = Self(rawValue: "\(arguments[0]).\(arguments[1])")
        else { return arguments }
        return [verb.rawValue] + arguments.dropFirst(2)
    }

    func waitSeconds(parameters: Data) throws -> Int? {
        switch self {
        case .startPane, .restorePane:
            IPCActionApprovalWait.seconds(requested: nil)
        case .runActions:
            try IPCActionApprovalWait.seconds(
                requested: JSONDecoder().decode(IPCActionBatchParams.self, from: parameters).waitTimeoutSeconds)
        case .actionStatus:
            nil
        }
    }

    /// Caches a minted timed grant when a session cache exists; returns true if a new grant was minted but could not be cached.
    @discardableResult
    func cacheGrant(
        from result: Data, for invocation: IPCDescriptorInvocation, in cache: IPCClientSessionTokenCache?,
        now: Date
    ) throws -> Bool {
        let decoder = JSONDecoder()
        let expectedCorrelationID = try decoder.decode(
            IPCActionStatusParams.self, from: invocation.normalizedParameters.data
        )
        .correlationId
        let grant: (token: String?, expiresAt: Date?, correlationID: UUID)
        switch self {
        case .startPane:
            let receipt = try decoder.decode(IPCPaneStartReceipt.self, from: result)
            grant = (receipt.grantedSessionToken, receipt.grantExpiresAt, receipt.correlationId)
        case .restorePane, .runActions:
            let receipt = try decoder.decode(IPCActionBatchReceipt.self, from: result)
            grant = (receipt.grantedSessionToken, receipt.grantExpiresAt, receipt.correlationId)
        case .actionStatus:
            let status = try decoder.decode(IPCActionStatusResult.self, from: result)
            grant = (nil, nil, status.correlationId)
        }
        guard grant.correlationID == expectedCorrelationID else {
            throw IPCDescriptorClientFailure(disposition: .deliveryUncertain, reason: .invalidTypedResult)
        }
        if let token = grant.token, let expiresAt = grant.expiresAt {
            if let cache {
                cache.store(token, expiresAt: expiresAt, now: now)
                return false
            }
            return true
        }
        return false
    }
}
