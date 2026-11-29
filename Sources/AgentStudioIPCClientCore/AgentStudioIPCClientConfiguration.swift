import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

public struct AgentStudioIPCClientConfiguration: Equatable, Sendable {
    public let socketPath: String
    public let authToken: String?
    let sessionAuthentication: IPCClientSessionAuthentication?
    let sessionTokenCache: IPCClientSessionTokenCache?
    /// Requests this client composes stay inside the bound the server enforces
    /// on inbound frames.
    public let maxRequestFrameBytes: Int
    /// Responses are read against the larger outbound bound: the catalog the
    /// discovery path asks for is legitimately bigger than a request ever is.
    public let maxResponseFrameBytes: Int

    public init(
        socketPath: String,
        authToken: String? = nil,
        maxRequestFrameBytes: Int = IPCFramePolicy.maximumRequestFrameBytes,
        maxResponseFrameBytes: Int = IPCFramePolicy.maximumResponseFrameBytes
    ) {
        self.init(
            socketPath: socketPath, authToken: authToken, sessionAuthentication: nil, sessionTokenCache: nil,
            maxRequestFrameBytes: maxRequestFrameBytes, maxResponseFrameBytes: maxResponseFrameBytes)
    }

    init(
        socketPath: String, authToken: String?,
        sessionAuthentication: IPCClientSessionAuthentication?, sessionTokenCache: IPCClientSessionTokenCache?,
        maxRequestFrameBytes: Int = IPCFramePolicy.maximumRequestFrameBytes,
        maxResponseFrameBytes: Int = IPCFramePolicy.maximumResponseFrameBytes
    ) {
        self.socketPath = socketPath
        self.authToken = authToken
        self.sessionAuthentication = sessionAuthentication
        self.sessionTokenCache = sessionTokenCache
        self.maxRequestFrameBytes = maxRequestFrameBytes
        self.maxResponseFrameBytes = maxResponseFrameBytes
    }

    public func withAuthToken(_ authToken: String?) -> Self {
        Self(
            socketPath: socketPath,
            authToken: authToken,
            maxRequestFrameBytes: maxRequestFrameBytes,
            maxResponseFrameBytes: maxResponseFrameBytes
        )
    }

    var authenticationMethod: String? {
        if let sessionAuthentication { return sessionAuthentication.methodName }
        return authToken == nil ? nil : IPCAuthLoginMethodSyntax.methodName
    }

    var resolvedLoginToken: String? {
        switch sessionAuthentication {
        case .claim(_, _, let sessionToken, _): sessionToken ?? authToken
        case .paneLogin, .stdin, nil: authToken
        }
    }

    func loginParameters(token: String) -> IPCAuthLoginParams {
        switch sessionAuthentication {
        case .paneLogin(let claim):
            IPCAuthLoginParams(token: token, claim: claim)
        case .stdin(let claim, let paneToken), .claim(let claim, let paneToken, _, _):
            IPCAuthLoginParams(token: token, claim: claim, paneToken: paneToken == token ? nil : paneToken)
        case nil:
            IPCAuthLoginParams(token: token)
        }
    }
}

enum IPCClientSessionAuthentication: Equatable, Sendable {
    case paneLogin(IPCSessionClaim)
    case stdin(claim: IPCSessionClaim?, paneToken: String?)
    case claim(IPCSessionClaim?, paneToken: String?, sessionToken: String?, usesCachedToken: Bool)

    static let claimMethodName = "auth.claimLocalSession"

    var methodName: String {
        switch self {
        case .paneLogin, .stdin: IPCAuthLoginMethodSyntax.methodName
        case .claim: Self.claimMethodName
        }
    }
}

public struct AgentStudioIPCClientRuntimeMetadata: Decodable, Equatable, Sendable {
    public let socketPath: String
    public let `protocol`: String

    public init(socketPath: String, protocol: String) {
        self.socketPath = socketPath
        self.protocol = `protocol`
    }
}

public enum AgentStudioIPCClientDiscovery {
    public static func socketPath(
        explicitSocketPath: String?,
        environment: [String: String],
        metadataURL: URL?
    ) throws -> String {
        if let explicitSocketPath, !explicitSocketPath.isEmpty {
            return explicitSocketPath
        }
        if let environmentSocketPath = environment["AGENTSTUDIO_IPC_SOCKET"], !environmentSocketPath.isEmpty {
            return environmentSocketPath
        }
        let data =
            try metadataURL.map { try Data(contentsOf: $0) }
            ?? IPCClientDefaultRuntimeMetadata.read(environment: environment)
        let metadata = try JSONDecoder().decode(AgentStudioIPCClientRuntimeMetadata.self, from: data)
        guard metadata.protocol == IPCProtocolCatalogCompatibility.current.wireProtocolIdentifier,
            !metadata.socketPath.isEmpty
        else {
            throw AgentStudioIPCClientError(reason: .invalidArguments)
        }
        return metadata.socketPath
    }

    /// Debug intent is a separate discovery path from pane authority. The
    /// launcher names an owner-only escrow file, the debug app writes its
    /// endpoint and reusable credential into it, and an operator in an
    /// unrelated shell exports that same path. An explicit endpoint or a pane
    /// environment answers first and this file is never read.
    public static func debugEscrowCredential(
        explicitSocketPath: String?,
        environment: [String: String],
        metadataURL: URL?
    ) throws -> IPCDebugCredentialEscrowDocument? {
        let hasExplicitEndpoint =
            explicitSocketPath.map { !$0.isEmpty } ?? false
            || metadataURL != nil
            || environment["AGENTSTUDIO_IPC_SOCKET"].map { !$0.isEmpty } ?? false
        guard !hasExplicitEndpoint else { return nil }
        guard
            let escrowPath = environment[IPCDebugCredentialEscrowDocument.environmentVariableName]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !escrowPath.isEmpty
        else {
            return nil
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: escrowPath)),
            let document = try? JSONDecoder().decode(IPCDebugCredentialEscrowDocument.self, from: data)
        else {
            throw AgentStudioIPCClientError(reason: .debugAppNotRunning)
        }
        return document
    }
}

public struct AgentStudioIPCClientError: Error, Equatable, Sendable {
    public enum Reason: String, Equatable, Sendable {
        case socketNotFound
        case debugAppNotRunning
        case invalidArguments
        case emptyResponse
        case responseIdMismatch
        case authenticationFailed
    }

    public let reason: Reason

    public init(reason: Reason) {
        self.reason = reason
    }
}
