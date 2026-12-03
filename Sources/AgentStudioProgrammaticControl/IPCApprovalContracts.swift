import Foundation

public struct IPCSessionClaim: Hashable, Codable, Sendable {
    public let provider: String
    public let sessionId: String
    public let displayLabel: String?

    public init(provider: String, sessionId: String, displayLabel: String? = nil) {
        self.provider = provider
        self.sessionId = sessionId
        self.displayLabel = displayLabel
    }

    package static func identifiesSameSession(_ first: Self?, _ second: Self?) -> Bool {
        first?.provider == second?.provider && first?.sessionId == second?.sessionId
    }
}

public enum IPCSessionKey: Hashable, Codable, Sendable {
    case approvedSession(grantId: UUID)
}

public enum IPCGrantScope: Hashable, Codable, Sendable {
    case workspace(UUID)
    case app
}

public enum IPCApprovalDecision: Hashable, Codable, Sendable {
    case approveOnce
    case allowForWindow(durationSeconds: Int, scope: IPCGrantScope)
    case deny(reason: String?)
    case expired
    case cancelled
}

package enum IPCActionTimedGrantPolicy {
    package enum WindowOption: Int, CaseIterable, Hashable, Sendable {
        case fiveMinutes = 300
        case fifteenMinutes = 900
        case thirtyMinutes = 1800
        case oneHour = 3600

        package var durationSeconds: Int { rawValue }

        package var shortLabel: String {
            switch self {
            case .fiveMinutes: "5m"
            case .fifteenMinutes: "15m"
            case .thirtyMinutes: "30m"
            case .oneHour: "1h"
            }
        }

        package var buttonLabel: String {
            switch self {
            case .fiveMinutes: "Approve 5 min"
            case .fifteenMinutes: "Approve 15 min"
            case .thirtyMinutes: "Approve 30 min"
            case .oneHour: "Approve 1 hr"
            }
        }

        package var durationPhrase: String {
            switch self {
            case .fiveMinutes: "5 minutes"
            case .fifteenMinutes: "15 minutes"
            case .thirtyMinutes: "30 minutes"
            case .oneHour: "1 hour"
            }
        }

        package var grantPrefix: String {
            switch self {
            case .fiveMinutes: "5-min"
            case .fifteenMinutes: "15-min"
            case .thirtyMinutes: "30-min"
            case .oneHour: "1-hr"
            }
        }
    }

    package static let defaultWindow: WindowOption = .fiveMinutes
    package static let lifetimeSeconds = defaultWindow.durationSeconds
    package static let allowedDurationsSeconds: Set<Int> = Set(WindowOption.allCases.map(\.durationSeconds))

    package static func windowOption(forDurationSeconds seconds: Int) -> WindowOption? {
        WindowOption(rawValue: seconds)
    }

    package static func windowOption(forGrantInterval interval: TimeInterval) -> WindowOption {
        let rounded = Int(interval.rounded())
        if let exact = WindowOption(rawValue: rounded) { return exact }
        return WindowOption.allCases.min {
            abs($0.durationSeconds - rounded) < abs($1.durationSeconds - rounded)
        } ?? defaultWindow
    }
}

package enum IPCActionApprovalWait {
    package static func seconds(requested: Int?) -> Int {
        min(max(requested ?? 120, 1), 300)
    }
}

public struct IPCApprovalActionPreview: Equatable, Codable, Sendable {
    public let method: String
    public let destination: String
    public let summary: String
    public let stopsLiveDaemon: Bool
    package let targetPaneId: UUID?
    package let workspaceName: String?

    public init(method: String, destination: String, summary: String, stopsLiveDaemon: Bool = false) {
        self.init(
            method: method, destination: destination, summary: summary, stopsLiveDaemon: stopsLiveDaemon,
            targetPaneId: nil, workspaceName: nil)
    }

    package init(
        method: String, destination: String, summary: String, stopsLiveDaemon: Bool = false,
        targetPaneId: UUID?, workspaceName: String?
    ) {
        self.method = method
        self.destination = destination
        self.summary = summary
        self.stopsLiveDaemon = stopsLiveDaemon
        self.targetPaneId = targetPaneId
        self.workspaceName = workspaceName
    }

    // The presentation-only navigation fields stay in process.
    private enum CodingKeys: String, CodingKey {
        case method, destination, summary, stopsLiveDaemon
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            method: try fields.decode(String.self, forKey: .method),
            destination: try fields.decode(String.self, forKey: .destination),
            summary: try fields.decode(String.self, forKey: .summary),
            stopsLiveDaemon: try fields.decode(Bool.self, forKey: .stopsLiveDaemon))
    }
}

public struct IPCApprovalPromptModel: Equatable, Codable, Sendable {
    public let requestId: UUID
    public let correlationId: UUID
    public let requesterLabel: String
    public let requesterClaim: IPCSessionClaim?
    public let originPaneId: UUID?
    public let defaultScope: IPCGrantScope
    public let offersWholeAppScope: Bool
    public let actions: [IPCApprovalActionPreview]
    public let createdAt: Date
    public let expiresAt: Date

    package init(
        requestId: UUID, correlationId: UUID, requesterLabel: String, requesterClaim: IPCSessionClaim?,
        originPaneId: UUID?, defaultScope: IPCGrantScope, offersWholeAppScope: Bool,
        actions: [IPCApprovalActionPreview], createdAt: Date, expiresAt: Date
    ) {
        self.requestId = requestId
        self.correlationId = correlationId
        self.requesterLabel = requesterLabel
        self.requesterClaim = requesterClaim
        self.originPaneId = originPaneId
        self.defaultScope = defaultScope
        self.offersWholeAppScope = offersWholeAppScope
        self.actions = actions
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

public struct IPCTimedSessionGrant: Equatable, Codable, Sendable {
    public let grantId: UUID
    public let sessionKey: IPCSessionKey
    public let requesterLabel: String
    public let scope: IPCGrantScope
    public let grantedAt: Date
    public let expiresAt: Date

    package init(grantId: UUID, requesterLabel: String, scope: IPCGrantScope, grantedAt: Date, expiresAt: Date) {
        self.grantId = grantId
        sessionKey = .approvedSession(grantId: grantId)
        self.requesterLabel = requesterLabel
        self.scope = scope
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
    }
}
