import AgentStudioProgrammaticControl
import Foundation

package struct AgentStudioIPCClientInvocation: Sendable {
    package let configuration: AgentStudioIPCClientConfiguration
    package let descriptorInvocation: IPCDescriptorInvocation
}

package struct IPCClientGlobalArguments: Sendable {
    package let configuration: AgentStudioIPCClientConfiguration
    package let methodArguments: [String]
    package let consumesTokenInput: Bool
    /// The endpoint came from the debug escrow file rather than a flag, the pane
    /// environment or runtime metadata. A stale escrow names a socket nobody is
    /// listening on, and that reads as "the debug app is gone", not as a
    /// transport fault the caller should decode.
    package let endpointCameFromDebugEscrow: Bool

    package init(
        configuration: AgentStudioIPCClientConfiguration,
        methodArguments: [String],
        consumesTokenInput: Bool,
        endpointCameFromDebugEscrow: Bool = false
    ) {
        self.configuration = configuration
        self.methodArguments = methodArguments
        self.consumesTokenInput = consumesTokenInput
        self.endpointCameFromDebugEscrow = endpointCameFromDebugEscrow
    }
}

/// The accepted auth.login method forms and where each obtains its parameters.
/// Global credential resolution remains owned by parseGlobal.
enum IPCAuthLoginMethodSyntax: CaseIterable {
    case resolvedCredential
    case jsonStandardInput

    static let methodName = "auth.login"

    var methodArguments: [String] {
        switch self {
        case .resolvedCredential: [Self.methodName]
        case .jsonStandardInput: [Self.methodName, "--stdin"]
        }
    }

    var commandLine: String { "agentstudio " + methodArguments.joined(separator: " ") }

    var inputDescription: String {
        switch self {
        case .resolvedCredential:
            "\(commandLine) uses the resolved session or pane credential. Supply a raw token with agentstudio --token-stdin \(Self.methodName)."
        case .jsonStandardInput:
            "\(commandLine) reads the JSON parameter object from standard input."
        }
    }

    init?(arguments: [String]) {
        guard let syntax = Self.allCases.first(where: { $0.methodArguments == arguments }) else { return nil }
        self = syntax
    }
}

package enum AgentStudioIPCClientArguments {
    package static func parseGlobal(
        _ arguments: [String],
        environment: [String: String],
        now: Date = Date(),
        sessionTokenCacheDirectory: URL? = nil,
        standardInputProvider: () throws -> Data
    ) throws -> IPCClientGlobalArguments {
        var index = 0
        var explicitSocketPath: String?
        var metadataURL: URL?
        var explicitSessionID: String?
        var consumesTokenInput = false
        while index < arguments.count, arguments[index].hasPrefix("--") {
            let option = arguments[index]
            index += 1
            switch option {
            case "--socket":
                explicitSocketPath = try takeValue(arguments, index: &index)
            case "--metadata":
                metadataURL = URL(fileURLWithPath: try takeValue(arguments, index: &index))
            case "--session-id":
                guard explicitSessionID == nil,
                    let sessionID = try Self.nonblankSessionID(takeValue(arguments, index: &index)),
                    !sessionID.hasPrefix("--")
                else { throw invalidArguments() }
                explicitSessionID = sessionID
            case "--token-stdin":
                guard !consumesTokenInput else { throw invalidArguments() }
                consumesTokenInput = true
            default:
                throw invalidArguments()
            }
        }
        guard index < arguments.count else { throw invalidArguments() }
        let methodArguments = IPCControlCLIVerb.canonicalArguments(Array(arguments[index...]))
        let method = methodArguments[0]
        let isPaneReporting = PaneSessionReportingPolicy.isPaneReportingMethod(method)
        if isPaneReporting, PaneSessionReportingPolicy.isBackgroundSession(environment: environment) {
            throw PaneCLICommandFailure.backgroundSession
        }
        guard !(consumesTokenInput && methodArguments.dropFirst().first == "--stdin") else {
            throw invalidArguments()
        }
        let debugEscrowCredential = try AgentStudioIPCClientDiscovery.debugEscrowCredential(
            explicitSocketPath: explicitSocketPath, environment: environment, metadataURL: metadataURL
        )
        let socket =
            try debugEscrowCredential?.socketPath
            ?? AgentStudioIPCClientDiscovery.socketPath(
                explicitSocketPath: explicitSocketPath, environment: environment, metadataURL: metadataURL
            )
        let claim = callerClaim(explicitSessionID: explicitSessionID, environment: environment)
        let stdinToken = try consumesTokenInput ? readToken(standardInputProvider) : nil
        let paneToken = nonempty(environment["AGENTSTUDIO_PANE_TOKEN"])
        let cache = IPCClientSessionTokenCache(socketPath: socket, claim: claim, directory: sessionTokenCacheDirectory)
        let explicitSessionToken = nonempty(environment["AGENTSTUDIO_SESSION_TOKEN"])
        let authentication: IPCClientSessionAuthentication?
        let hasDebugEscrow = debugEscrowCredential != nil
        // Legacy pane status calls and protected-verb refusals must reach the
        // app without a principal when the shell has no pane credential.
        let usesLegacyPaneAdmission = paneToken == nil && (isPaneReporting || isProtectedPaneContextMethod(method))
        let isAnonymousPreAuth = claim == nil && (method == "system.ping" || method == "auth.status")
        let canClaim = !hasDebugEscrow && !usesLegacyPaneAdmission && !isAnonymousPreAuth
        if stdinToken != nil {
            authentication = .stdin(claim: claim, paneToken: paneToken)
        } else if let explicitSessionToken {
            authentication = .claim(
                claim, paneToken: paneToken, sessionToken: explicitSessionToken, usesCachedToken: false)
        } else if canClaim, let cachedToken = cache?.token(now: now) {
            authentication = .claim(
                claim, paneToken: paneToken, sessionToken: cachedToken, usesCachedToken: true)
        } else if paneToken != nil {
            authentication = claim.map(IPCClientSessionAuthentication.paneLogin)
        } else if canClaim {
            authentication = .claim(claim, paneToken: nil, sessionToken: nil, usesCachedToken: false)
        } else {
            authentication = nil
        }
        return IPCClientGlobalArguments(
            configuration: .init(
                socketPath: socket, authToken: stdinToken ?? paneToken ?? debugEscrowCredential?.token,
                sessionAuthentication: authentication, sessionTokenCache: cache),
            methodArguments: methodArguments, consumesTokenInput: consumesTokenInput,
            endpointCameFromDebugEscrow: hasDebugEscrow
        )
    }

    package static func parse(
        _ arguments: [String],
        descriptors: [IPCAnyMethodDescriptor],
        environment: [String: String],
        correlationIDGenerator: @Sendable () -> UUID,
        standardInputProvider: () throws -> Data
    ) throws -> AgentStudioIPCClientInvocation {
        let global = try parseGlobal(arguments, environment: environment, standardInputProvider: standardInputProvider)
        return try parseMethod(
            global, descriptors: descriptors, correlationIDGenerator: correlationIDGenerator,
            standardInputProvider: standardInputProvider
        )
    }

    package static func parseMethod(
        _ global: IPCClientGlobalArguments,
        descriptors: [IPCAnyMethodDescriptor],
        correlationIDGenerator: @Sendable () -> UUID,
        standardInputProvider: () throws -> Data
    ) throws -> AgentStudioIPCClientInvocation {
        if global.methodArguments.first == IPCClientSessionAuthentication.claimMethodName,
            global.methodArguments != [IPCClientSessionAuthentication.claimMethodName, "--stdin"]
        {
            throw invalidArguments()
        }
        if global.methodArguments.first == IPCAuthLoginMethodSyntax.methodName {
            guard let syntax = IPCAuthLoginMethodSyntax(arguments: global.methodArguments) else {
                throw invalidArguments()
            }
            switch syntax {
            case .resolvedCredential:
                guard let token = global.configuration.resolvedLoginToken,
                    let descriptor = descriptors.first(where: {
                        $0.metadata.name == IPCAuthLoginMethodSyntax.methodName
                    })
                else { throw invalidArguments() }
                return try AgentStudioIPCClientInvocation(
                    configuration: global.configuration,
                    descriptorInvocation: IPCDescriptorInvocation(
                        descriptor: descriptor,
                        normalizedParameters: descriptor.normalizeParameters(
                            JSONEncoder().encode(global.configuration.loginParameters(token: token))),
                        presentation: .tooling))
            case .jsonStandardInput:
                break
            }
        }
        let readsMethodInput =
            descriptors.contains { $0.metadata.name == global.methodArguments.first }
            && global.methodArguments.dropFirst().first == "--stdin"
        guard !(global.consumesTokenInput && readsMethodInput) else { throw invalidArguments() }
        let input = try readsMethodInput ? standardInputProvider() : nil
        return try AgentStudioIPCClientInvocation(
            configuration: global.configuration,
            descriptorInvocation: IPCDescriptorInvocationParser.parse(
                global.methodArguments, descriptors: descriptors, correlationIDGenerator: correlationIDGenerator,
                standardInput: input
            )
        )
    }

    private static func takeValue(_ arguments: [String], index: inout Int) throws -> String {
        guard index < arguments.count else { throw invalidArguments() }
        defer { index += 1 }
        return arguments[index]
    }

    private static func isProtectedPaneContextMethod(_ method: String) -> Bool {
        if PaneCLIVerb(rawValue: method) != nil { return true }
        switch method {
        case "pane.message.withdraw", "pane.message.changes", "pane.context.get": return true
        default: return false
        }
    }

    private static func callerClaim(explicitSessionID: String?, environment: [String: String]) -> IPCSessionClaim? {
        let providerClaims: [IPCSessionClaim] = [
            ("codex", ["CODEX_THREAD_ID"]),
            ("claude-code", ["CLAUDE_CODE_SESSION_ID"]),
            ("cursor", ["CURSOR_CONVERSATION_ID"]),
            ("agy", ["ANTIGRAVITY_CONVERSATION_ID", "AGY_CONVERSATION_ID"]),
        ].compactMap { provider, variables in
            variables.lazy.compactMap { nonblankSessionID(environment[$0]) }.first
                .map { IPCSessionClaim(provider: provider, sessionId: $0) }
        }
        let providerClaim = providerClaims.count == 1 ? providerClaims.first : nil
        if let override = explicitSessionID ?? nonblankSessionID(environment["AGENTSTUDIO_AGENT_SESSION_ID"]) {
            return IPCSessionClaim(provider: providerClaim?.provider ?? "local", sessionId: override)
        }
        // A nested provider can inherit its parent's session variable. An
        // ambiguous environment must not silently reuse either named grant.
        return providerClaim
    }

    private static func readToken(_ standardInputProvider: () throws -> Data) throws -> String {
        guard let token = nonempty(String(data: try standardInputProvider(), encoding: .utf8)) else {
            throw invalidArguments()
        }
        return token
    }

    private static func nonblankSessionID(_ value: String?) -> String? {
        nonempty(value) == nil ? nil : value
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func invalidArguments() -> AgentStudioIPCClientError {
        AgentStudioIPCClientError(reason: .invalidArguments)
    }
}
