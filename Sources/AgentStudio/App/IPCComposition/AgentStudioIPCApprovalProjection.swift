import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioProgrammaticControl
import Foundation

/// Converts transport outputs on the IPC actor lanes before UI publication.
enum AgentStudioIPCApprovalProjection {
    static func pendingApproval(_ prompt: IPCApprovalPromptModel) -> SidebarPendingApprovalPresentation {
        let actions: [SidebarApprovalActionPreview] = prompt.actions.map {
            .init(
                method: $0.method, destination: $0.destination, summary: $0.summary,
                stopsLiveDaemon: $0.stopsLiveDaemon, targetPaneId: $0.targetPaneId, workspaceName: $0.workspaceName)
        }
        return .init(
            requestId: prompt.requestId, requesterLabel: prompt.requesterLabel,
            defaultScope: scope(prompt.defaultScope), offersWholeAppScope: prompt.offersWholeAppScope,
            actions: actions, createdAt: prompt.createdAt, expiresAt: prompt.expiresAt,
            callerSessionId: prompt.requesterClaim?.sessionId, originPaneId: prompt.originPaneId)
    }

    static func activeGrant(_ grant: IPCTimedSessionGrant) -> SidebarActiveGrantPresentation {
        .init(
            grantId: grant.grantId, requesterLabel: grant.requesterLabel, scope: scope(grant.scope),
            grantedAt: grant.grantedAt, expiresAt: grant.expiresAt)
    }

    static func notice(_ settlement: ActionApprovalBroker.Settlement) -> SidebarActionNotice {
        switch settlement {
        case .receipt(let receipt):
            return renderedReceipt(receipt)
        case .cancelled(let requestId, let correlationId):
            return .init(id: requestId, correlationId: correlationId, title: "Approval cancelled")
        case .failed(let requestId, let correlationId, let reason):
            return .init(id: requestId, correlationId: correlationId, title: describe(reason))
        }
    }

    private static func scope(_ scope: IPCGrantScope) -> SidebarApprovalScope {
        switch scope {
        case .workspace(let id): .workspace(id)
        case .app: .app
        }
    }

    private static func renderedReceipt(_ receipt: ActionApprovalBroker.Receipt) -> SidebarActionNotice {
        let title: String
        let renderedEntries: [String]
        let outcome: SidebarActionNotice.Outcome
        let data = try? JSONEncoder().encode(receipt.result)
        let decoder = JSONDecoder()
        if let data, let start = try? decoder.decode(IPCPaneStartResult.self, from: data) {
            title = startTitle(start)
            renderedEntries = []
            switch start {
            case .started: outcome = .approved
            case .refused, .failed: outcome = .failed
            case .uncertain: outcome = .other
            }
        } else if let data, let entries = try? decoder.decode([IPCActionEntryOutcome].self, from: data) {
            title = entries.isEmpty ? "No actions ran" : "\(entries.count) action results"
            renderedEntries = entries.enumerated().map { "Step \($0.offset + 1) · \(describe($0.element))" }
            outcome = outcomeForEntries(entries)
        } else {
            title = "Action completed"
            renderedEntries = []
            outcome = .approved
        }
        return .init(
            id: receipt.requestId, correlationId: receipt.correlationId,
            title: shorteningIdentifiers(in: title), entries: renderedEntries.map(shorteningIdentifiers(in:)),
            outcome: outcome)
    }

    private static func outcomeForEntries(_ entries: [IPCActionEntryOutcome]) -> SidebarActionNotice.Outcome {
        guard !entries.isEmpty else { return .other }
        let anyFailed = entries.contains {
            switch $0 {
            case .refused, .failed: true
            default: false
            }
        }
        if anyFailed { return .failed }
        let anySucceeded = entries.contains {
            switch $0 {
            case .applied, .restored, .restarted, .alreadyHealthy: true
            default: false
            }
        }
        return anySucceeded ? .approved : .other
    }

    private static func shorteningIdentifiers(in text: String) -> String {
        text.replacingOccurrences(
            of: #"(?i)[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{4}([0-9a-f]{8})"#,
            with: "…$1", options: .regularExpression)
    }

    private static func startTitle(_ start: IPCPaneStartResult) -> String {
        switch start {
        case .started(_, _, _, let launchLabel): "Started \(launchLabel)"
        case .refused(let reason): "Start refused · \(describe(reason))"
        case .failed(let reason): "Start failed · \(describe(reason))"
        case .uncertain: "Start outcome uncertain"
        }
    }

    private static func describe(_ outcome: IPCActionEntryOutcome) -> String {
        switch outcome {
        case .applied(let summary, _): "Applied · \(summary)"
        case .restored(let paneId, let replayed, let tool):
            recoveryDetail("Restored", paneId: paneId, replayed: replayed, tool: tool)
        case .restarted(let paneId, let replayed, let tool):
            recoveryDetail("Restarted", paneId: paneId, replayed: replayed, tool: tool)
        case .alreadyHealthy(let paneId): "Already healthy · \(paneId.uuidString)"
        case .skippedStale(let targetId, let reason): "Skipped stale · \(describe(reason)) · \(targetId)"
        case .dependencySkipped(let step): "Dependency skipped · Depends on step \(step)"
        case .refused(let reason): "Refused · \(describe(reason))"
        case .failed(let reason, _, _): "Failed · \(describe(reason))"
        case .uncertain(let reason, _, _): "Uncertain · \(describe(reason))"
        }
    }

    private static func recoveryDetail(_ status: String, paneId: UUID, replayed: Bool, tool: String?) -> String {
        let scrollback = replayed ? "Scrollback replayed" : "No scrollback replayed"
        let resumedTool = tool.map { " · Resumed \($0)" } ?? ""
        return "\(status) · \(paneId.uuidString) · \(scrollback)\(resumedTool)"
    }

    private static func describe(_ reason: IPCActionFailureReason) -> String {
        switch reason {
        case .targetNotFound: "Target unavailable"
        case .targetStale: "Target changed"
        case .invalidWorkingDirectory: "Invalid working directory"
        case .liveDaemonStopNotConfirmed: "Stopping the live daemon requires confirmation"
        case .refusedForAgent: "Unavailable to agents"
        case .approvalDenied: "Approval denied"
        case .approvalExpired: "Approval expired"
        case .outsideGrantScope: "Outside grant scope"
        case .dependencySkipped: "Prerequisite skipped"
        case .conflictingCorrelationId: "Request ID conflict"
        case .executionFailed: "Execution failed"
        case .executionUncertain: "Outcome unconfirmed"
        }
    }
}
