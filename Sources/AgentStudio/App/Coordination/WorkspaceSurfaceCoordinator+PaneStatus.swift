import AgentStudioCore
import Foundation

extension WorkspaceSurfaceCoordinator {
    func publishRestorePhase(_ phase: PaneRestorePresentationPhase, for pane: Pane) {
        guard isCurrentTerminalPane(pane) else { return }
        paneStatusReconciliation?.submitRestorePhase(phase, for: PaneId(existingUUID: pane.id))
    }
}

extension ColdStartOutcome {
    var restorePresentationPhase: PaneRestorePresentationPhase {
        switch self {
        case .handedOff, .unobservable: .settled
        case .failed: .restoreFailed
        }
    }
}
