import Foundation

public enum IPCAgentPreset: String, CaseIterable, Equatable, Codable, Sendable {
    case claude, codex, agy, cursor
}

public enum IPCPaneLaunchSpec: Equatable, Codable, Sendable {
    case preset(agent: IPCAgentPreset, extraArgs: [String])
    case command(executable: String, args: [String])

    private enum Keys: String, CodingKey {
        case kind, agent, extraArgs, executable, args
    }

    private enum Kind: String, Codable {
        case preset, command
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        switch try fields.decode(Kind.self, forKey: .kind) {
        case .preset:
            self = .preset(
                agent: try fields.decode(IPCAgentPreset.self, forKey: .agent),
                extraArgs: try fields.decode([String].self, forKey: .extraArgs))
        case .command:
            self = .command(
                executable: try fields.decode(String.self, forKey: .executable),
                args: try fields.decode([String].self, forKey: .args))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        switch self {
        case .preset(let agent, let extraArgs):
            try fields.encode(Kind.preset, forKey: .kind)
            try fields.encode(agent, forKey: .agent)
            try fields.encode(extraArgs, forKey: .extraArgs)
        case .command(let executable, let args):
            try fields.encode(Kind.command, forKey: .kind)
            try fields.encode(executable, forKey: .executable)
            try fields.encode(args, forKey: .args)
        }
    }
}

public enum IPCPanePlacement: Equatable, Codable, Sendable {
    case newTab(workspaceId: UUID)
    case split(targetPaneId: UUID, direction: IPCPaneSplitDirection)
    case drawer(parentPaneId: UUID)

    private enum Keys: String, CodingKey {
        case kind, workspaceId, targetPaneId, direction, parentPaneId
    }

    private enum Kind: String, Codable {
        case newTab, split, drawer
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        switch try fields.decode(Kind.self, forKey: .kind) {
        case .newTab:
            self = .newTab(workspaceId: try fields.decode(UUID.self, forKey: .workspaceId))
        case .split:
            self = .split(
                targetPaneId: try fields.decode(UUID.self, forKey: .targetPaneId),
                direction: try fields.decode(IPCPaneSplitDirection.self, forKey: .direction))
        case .drawer:
            self = .drawer(parentPaneId: try fields.decode(UUID.self, forKey: .parentPaneId))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        switch self {
        case .newTab(let workspaceId):
            try fields.encode(Kind.newTab, forKey: .kind)
            try fields.encode(workspaceId, forKey: .workspaceId)
        case .split(let targetPaneId, let direction):
            try fields.encode(Kind.split, forKey: .kind)
            try fields.encode(targetPaneId, forKey: .targetPaneId)
            try fields.encode(direction, forKey: .direction)
        case .drawer(let parentPaneId):
            try fields.encode(Kind.drawer, forKey: .kind)
            try fields.encode(parentPaneId, forKey: .parentPaneId)
        }
    }
}

public struct IPCPaneStartParams: Equatable, Codable, Sendable {
    public let placement: IPCPanePlacement
    public let cwd: String
    public let launch: IPCPaneLaunchSpec
    public let label: String?
    public let correlationId: UUID

    public init(
        placement: IPCPanePlacement, cwd: String, launch: IPCPaneLaunchSpec, label: String? = nil,
        correlationId: UUID
    ) {
        self.placement = placement
        self.cwd = cwd
        self.launch = launch
        self.label = label
        self.correlationId = correlationId
    }
}

public struct IPCPaneRestoreParams: Equatable, Codable, Sendable {
    public let workspaceId: UUID?
    public let paneIds: [UUID]
    public let allowLiveDaemonStop: Bool
    public let correlationId: UUID

    public init(workspaceId: UUID? = nil, paneIds: [UUID], allowLiveDaemonStop: Bool, correlationId: UUID) {
        self.workspaceId = workspaceId
        self.paneIds = paneIds
        self.allowLiveDaemonStop = allowLiveDaemonStop
        self.correlationId = correlationId
    }
}

public struct IPCActionBatchStep: Equatable, Codable, Sendable {
    public let stepIndex: Int
    public let dependsOnStep: Int?
    public let method: String
    public let parametersJSON: Data

    public init(stepIndex: Int, dependsOnStep: Int? = nil, method: String, parametersJSON: Data) {
        self.stepIndex = stepIndex
        self.dependsOnStep = dependsOnStep
        self.method = method
        self.parametersJSON = parametersJSON
    }
}

public struct IPCActionBatchParams: Equatable, Codable, Sendable {
    public let correlationId: UUID
    public let reason: String?
    public let waitTimeoutSeconds: Int?
    public let steps: [IPCActionBatchStep]

    public init(correlationId: UUID, reason: String? = nil, waitTimeoutSeconds: Int? = nil, steps: [IPCActionBatchStep])
    {
        self.correlationId = correlationId
        self.reason = reason
        self.waitTimeoutSeconds = waitTimeoutSeconds
        self.steps = steps
    }
}

public struct IPCActionStatusParams: Equatable, Codable, Sendable {
    public let correlationId: UUID

    public init(correlationId: UUID) {
        self.correlationId = correlationId
    }
}

public enum IPCActionFailureReason: String, CaseIterable, Equatable, Codable, Error, Sendable {
    case targetNotFound, targetStale, invalidWorkingDirectory, liveDaemonStopNotConfirmed
    case refusedForAgent, approvalDenied, approvalExpired, outsideGrantScope
    case dependencySkipped, conflictingCorrelationId, executionFailed, executionUncertain
}

public enum IPCPaneStartResult: Equatable, Sendable {
    case started(paneId: UUID, tabId: UUID, workspaceId: UUID, launchLabel: String)
    case failed(reason: IPCActionFailureReason)
    case refused(reason: IPCActionFailureReason)
    case uncertain(paneId: UUID)
}

public enum IPCActionEntryOutcome: Equatable, Sendable {
    case applied(summary: String, createdPaneId: UUID?)
    case restored(paneId: UUID, scrollbackReplayed: Bool, resumedTool: String?)
    case restarted(paneId: UUID, scrollbackReplayed: Bool, resumedTool: String?)
    case alreadyHealthy(paneId: UUID)
    case skippedStale(targetId: String, reason: IPCActionFailureReason)
    case dependencySkipped(dependsOnStep: Int)
    case refused(reason: IPCActionFailureReason)
    case failed(reason: IPCActionFailureReason, detail: String?, paneId: UUID? = nil)
    case uncertain(reason: IPCActionFailureReason, detail: String?, paneId: UUID? = nil)
}

public struct IPCActionBatchReceipt: Equatable, Codable, Sendable {
    public let requestId: UUID
    public let correlationId: UUID
    public let grantedSessionToken: String?
    public let grantExpiresAt: Date?
    public let entries: [IPCActionEntryOutcome]

    public init(
        requestId: UUID, correlationId: UUID, grantedSessionToken: String? = nil, grantExpiresAt: Date? = nil,
        entries: [IPCActionEntryOutcome]
    ) {
        self.requestId = requestId
        self.correlationId = correlationId
        self.grantedSessionToken = grantedSessionToken
        self.grantExpiresAt = grantExpiresAt
        self.entries = entries
    }
}

public struct IPCPaneStartReceipt: Equatable, Codable, Sendable {
    public let requestId: UUID
    public let correlationId: UUID
    public let grantedSessionToken: String?
    public let grantExpiresAt: Date?
    public let result: IPCPaneStartResult

    public init(
        requestId: UUID, correlationId: UUID, grantedSessionToken: String? = nil, grantExpiresAt: Date? = nil,
        result: IPCPaneStartResult
    ) {
        self.requestId = requestId
        self.correlationId = correlationId
        self.grantedSessionToken = grantedSessionToken
        self.grantExpiresAt = grantExpiresAt
        self.result = result
    }
}

/// Polling exposes the status and result of the caller's existing request.
public struct IPCActionStatusResult: Equatable, Codable, Sendable {
    public enum Phase: String, CaseIterable, Codable, Sendable {
        case pending, executing, settled, denied, expired, cancelled, notFound
    }

    public let phase: Phase
    public let requestId: UUID?
    public let correlationId: UUID
    public let startResult: IPCPaneStartResult?
    public let entries: [IPCActionEntryOutcome]?

    public init(
        phase: Phase, requestId: UUID?, correlationId: UUID,
        startResult: IPCPaneStartResult? = nil, entries: [IPCActionEntryOutcome]? = nil
    ) {
        self.phase = phase
        self.requestId = requestId
        self.correlationId = correlationId
        self.startResult = startResult
        self.entries = entries
    }
}

public enum IPCPaneRecoveryState: String, CaseIterable, Codable, Sendable {
    case healthy, missingSession, staleSocket, incompatibleDaemon, restoring, failed
}
