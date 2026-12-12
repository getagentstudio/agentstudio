import Foundation

/// What a pane-bound agent may do with one method or command, declared once
/// beside its catalog entry. A later layer widens access by changing this
/// value, never by adding a second agent-only surface.
///
/// A method that declares no eligibility keeps its established Agent IPC v2
/// admission (bound-pane baseline privileges) unchanged.
package enum IPCAgentEligibility: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// Runs only against targets inside the agent's own pane: its terminal and,
    /// for a main-layout terminal, that pane's drawer children.
    case ownPane
    /// No target restriction. Read-only listing of windows, tabs and panes,
    /// and one mutating method, `drawer.browse`, which may name any main pane.
    case anyTarget
    /// Recognized, but refused for pane agents in this layer.
    case notYetAllowed
    /// Caller-scoped native provider reporting and answer delivery. It admits a
    /// `spawnedPaneAgent` or `sameUIDLocal` principal only while that principal
    /// carries exactly one session claim for a known native provider, and only
    /// against the app target. It is not an app action: it confers no pane
    /// target, terminal control, timed grant, approval authority or other
    /// method, and the owning port still verifies the native provider process
    /// before any effect. Commands can never use it.
    case providerSession

    /// An agent must reach every eligible method on every channel, so an
    /// eligible entry cannot be debug-only.
    package var requiresAllChannelExposure: Bool {
        switch self {
        case .ownPane, .anyTarget, .providerSession:
            true
        case .notYetAllowed:
            false
        }
    }
}

extension IPCAgentEligibility: IPCSchemaProviding {}
