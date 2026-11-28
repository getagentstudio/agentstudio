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

    package init(method: String, destination: String, summary: String, stopsLiveDaemon: Bool = false) {
        self.method = method
        self.destination = destination
        self.summary = summary
        self.stopsLiveDaemon = stopsLiveDaemon
    }
}

package struct SidebarPendingApprovalPresentation: Equatable, Sendable {
    package let requestId: UUID
    package let requesterLabel: String
    package let defaultScope: SidebarApprovalScope
    package let offersWholeAppScope: Bool
    package let actions: [SidebarApprovalActionPreview]

    package init(
        requestId: UUID, requesterLabel: String, defaultScope: SidebarApprovalScope,
        offersWholeAppScope: Bool, actions: [SidebarApprovalActionPreview]
    ) {
        self.requestId = requestId
        self.requesterLabel = requesterLabel
        self.defaultScope = defaultScope
        self.offersWholeAppScope = offersWholeAppScope
        self.actions = actions
    }
}

package struct SidebarActiveGrantPresentation: Equatable, Sendable {
    package let grantId: UUID
    package let requesterLabel: String
    package let scope: SidebarApprovalScope
    package let grantedAt: Date
    package let expiresAt: Date

    package init(grantId: UUID, requesterLabel: String, scope: SidebarApprovalScope, grantedAt: Date, expiresAt: Date) {
        self.grantId = grantId
        self.requesterLabel = requesterLabel
        self.scope = scope
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
    }
}

package struct SidebarActionNotice: Equatable, Identifiable, Sendable {
    package let id: UUID
    package let correlationId: UUID
    package let title: String
    package let entries: [String]

    package init(id: UUID, correlationId: UUID, title: String, entries: [String] = []) {
        self.id = id
        self.correlationId = correlationId
        self.title = title
        self.entries = entries
    }
}

package struct SidebarApprovalAttentionSnapshot: Equatable, Sendable {
    package let pendingApprovals: [SidebarPendingApprovalPresentation]
    package let activeGrants: [SidebarActiveGrantPresentation]
    package let recentNotices: [SidebarActionNotice]

    package init(
        pendingApprovals: [SidebarPendingApprovalPresentation], activeGrants: [SidebarActiveGrantPresentation],
        recentNotices: [SidebarActionNotice]
    ) {
        self.pendingApprovals = pendingApprovals
        self.activeGrants = activeGrants
        self.recentNotices = recentNotices
    }

    package static let empty = Self(pendingApprovals: [], activeGrants: [], recentNotices: [])
}
