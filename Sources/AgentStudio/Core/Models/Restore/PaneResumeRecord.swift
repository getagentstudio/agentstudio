import Foundation

package enum PaneResumeSource: String, Sendable {
    case osc7577Reserved, providerHook, cliLaunch, detectedRule
}

/// Scoped to one durable pane/session binding. Only explicit CLI launches and
/// validated detection records are stored here. Sessions owns hook evidence.
package struct PaneResumeRecord: Equatable, Sendable {
    package let paneId: PaneId
    package let sessionId: ZmxSessionID
    package let invocation: ResumeInvocation
    package let capturedAt: Date

    package init(paneId: PaneId, sessionId: ZmxSessionID, invocation: ResumeInvocation, capturedAt: Date) {
        self.paneId = paneId
        self.sessionId = sessionId
        self.invocation = invocation
        self.capturedAt = capturedAt
    }

    package var source: PaneResumeSource {
        switch invocation {
        case .providerSession: .providerHook
        case .detectedCommand: .detectedRule
        case .cliLaunch: .cliLaunch
        }
    }
}
