import Observation

@MainActor
@Observable
package final class AgentApprovalPresentationAtom {
    package private(set) var snapshot: SidebarApprovalAttentionSnapshot = .empty

    package init() {}

    package func apply(_ snapshot: SidebarApprovalAttentionSnapshot) {
        guard self.snapshot != snapshot else { return }
        self.snapshot = snapshot
    }
}
