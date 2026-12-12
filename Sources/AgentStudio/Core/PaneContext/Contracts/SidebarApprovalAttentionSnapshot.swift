import AgentStudioSharedComponents
import Foundation

package enum SidebarApprovalScope: Equatable, Sendable {
    case workspace(UUID)
    case app
}

package struct SidebarApprovalActionPreview: Equatable, Sendable {
    package let method: String
    package let destination: String
    package let summary: String
    package let stopsLiveDaemon: Bool
    package let targetPaneId: UUID?
    package let workspaceName: String?

    package init(
        method: String, destination: String, summary: String, stopsLiveDaemon: Bool = false,
        targetPaneId: UUID? = nil, workspaceName: String? = nil
    ) {
        self.method = method
        self.destination = destination
        self.summary = summary
        self.stopsLiveDaemon = stopsLiveDaemon
        self.targetPaneId = targetPaneId
        self.workspaceName = workspaceName
    }
}

package struct SidebarPendingApprovalPresentation: Equatable, Sendable {
    package let requestId: UUID
    package let requesterLabel: String
    package let callerSessionId: String?
    package let originPaneId: UUID?
    package let defaultScope: SidebarApprovalScope
    package let offersWholeAppScope: Bool
    package let actions: [SidebarApprovalActionPreview]
    package let createdAt: Date
    package let expiresAt: Date

    package init(
        requestId: UUID, requesterLabel: String, defaultScope: SidebarApprovalScope,
        offersWholeAppScope: Bool, actions: [SidebarApprovalActionPreview],
        createdAt: Date = .distantPast, expiresAt: Date = .distantPast,
        callerSessionId: String? = nil, originPaneId: UUID? = nil
    ) {
        self.requestId = requestId
        self.requesterLabel = requesterLabel
        self.callerSessionId = callerSessionId
        self.originPaneId = originPaneId
        self.defaultScope = defaultScope
        self.offersWholeAppScope = offersWholeAppScope
        self.actions = actions
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

package struct SidebarActiveGrantPresentation: Equatable, Sendable {
    package let grantId: UUID
    package let requesterLabel: String
    package let scope: SidebarApprovalScope
    package let workspaceName: String?
    package let grantedAt: Date
    package let expiresAt: Date

    package init(
        grantId: UUID, requesterLabel: String, scope: SidebarApprovalScope, grantedAt: Date, expiresAt: Date,
        workspaceName: String? = nil
    ) {
        self.grantId = grantId
        self.requesterLabel = requesterLabel
        self.scope = scope
        self.workspaceName = workspaceName
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
    }
}

package struct SidebarActionNotice: Equatable, Identifiable, Sendable {
    package enum Outcome: String, Equatable, Sendable {
        case approved
        case denied
        case cancelled
        case failed
        case revoked
        case other
    }

    package let id: UUID
    package let correlationId: UUID
    package let title: String
    package let entries: [String]
    package let createdAt: Date
    package let outcome: Outcome
    package let grantedWindowDurationSeconds: Int?
    package let caller: String?
    package let target: String?
    package let method: String?
    package let commandSummary: String?
    package let targetPaneId: UUID?

    package init(
        id: UUID, correlationId: UUID, title: String, entries: [String] = [], createdAt: Date = .distantPast,
        outcome: Outcome = .other, caller: String? = nil, target: String? = nil, method: String? = nil,
        commandSummary: String? = nil, targetPaneId: UUID? = nil, grantedWindowDurationSeconds: Int? = nil
    ) {
        self.id = id
        self.correlationId = correlationId
        self.title = title
        self.entries = entries
        self.createdAt = createdAt
        self.outcome = outcome
        self.grantedWindowDurationSeconds = grantedWindowDurationSeconds
        self.caller = caller
        self.target = target
        self.method = method
        self.commandSummary = commandSummary
        self.targetPaneId = targetPaneId
    }
}

package struct SidebarApprovalAttentionSnapshot: Equatable, Sendable {
    package let pendingApprovals: [SidebarPendingApprovalPresentation]
    package let activeGrants: [SidebarActiveGrantPresentation]
    package let recentNotices: [SidebarActionNotice]
    package let nativeRequests: [NativeRequestRowModel]

    package init(
        pendingApprovals: [SidebarPendingApprovalPresentation], activeGrants: [SidebarActiveGrantPresentation],
        recentNotices: [SidebarActionNotice], nativeRequests: [NativeRequestRowModel] = []
    ) {
        self.pendingApprovals = pendingApprovals
        self.activeGrants = activeGrants
        self.recentNotices = recentNotices
        self.nativeRequests = nativeRequests
    }

    package static let empty = Self(pendingApprovals: [], activeGrants: [], recentNotices: [])
}
