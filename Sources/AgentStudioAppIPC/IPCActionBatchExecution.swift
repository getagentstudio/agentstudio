import AgentStudioProgrammaticControl
import Foundation

package struct IPCReviewedActionTarget: Sendable {
    package let workspaceId: UUID
    package let targetId: UUID
    package let preview: IPCApprovalActionPreview

    package init(workspaceId: UUID, targetId: UUID, preview: IPCApprovalActionPreview) {
        self.workspaceId = workspaceId
        self.targetId = targetId
        self.preview = preview
    }
}

package struct IPCPreparedAction: Sendable {
    package let targets: [IPCReviewedActionTarget]
    package let execute: @Sendable () async -> [IPCActionEntryOutcome]

    package init(
        targets: [IPCReviewedActionTarget], execute: @escaping @Sendable () async -> [IPCActionEntryOutcome]
    ) {
        self.targets = targets
        self.execute = execute
    }
}

package struct IPCPreparedPaneStart: Sendable {
    package let targets: [IPCReviewedActionTarget]
    package let execute: @Sendable () async -> IPCPaneStartResult

    package init(
        targets: [IPCReviewedActionTarget], execute: @escaping @Sendable () async -> IPCPaneStartResult
    ) {
        self.targets = targets
        self.execute = execute
    }

    var batchAction: IPCPreparedAction {
        IPCPreparedAction(targets: targets) {
            switch await execute() {
            case .started(let paneId, _, _, let launchLabel):
                [.applied(summary: "Started \(launchLabel)", createdPaneId: paneId)]
            case .refused(.targetStale):
                [.skippedStale(targetId: targets.first?.targetId.uuidString ?? "", reason: .targetStale)]
            case .refused(let reason):
                [.refused(reason: reason)]
            case .failed(let reason):
                [.failed(reason: reason, detail: nil)]
            case .uncertain(let paneId):
                [.uncertain(reason: .executionUncertain, detail: nil, paneId: paneId)]
            }
        }
    }
}

package protocol AppIPCActionControlPort: Sendable {
    func preparePaneStart(_ parameters: IPCPaneStartParams) async -> IPCPreparedPaneStart
    func preparePaneRestore(_ parameters: IPCPaneRestoreParams) async -> IPCPreparedAction
}

struct IPCPreparedActionBatch: Sendable {
    struct Step: Sendable {
        let stepIndex: Int
        let dependsOnStep: Int?
        let action: IPCPreparedAction
    }

    let steps: [Step]

    var targets: [IPCReviewedActionTarget] { steps.flatMap(\.action.targets) }
}

enum IPCActionBatchExecutor {
    static func execute(_ batch: IPCPreparedActionBatch) async -> [IPCActionEntryOutcome] {
        var successfulSteps = Set<Int>()
        var entries: [IPCActionEntryOutcome] = []
        for step in batch.steps {
            if let prerequisite = step.dependsOnStep, !successfulSteps.contains(prerequisite) {
                entries.append(.dependencySkipped(dependsOnStep: prerequisite))
                continue
            }

            let results = await step.action.execute()
            if !results.isEmpty, results.allSatisfy(\.satisfiesActionDependency) {
                successfulSteps.insert(step.stepIndex)
            }
            entries.append(contentsOf: results)
        }
        return entries
    }
}

extension IPCActionEntryOutcome {
    fileprivate var satisfiesActionDependency: Bool {
        switch self {
        case .applied, .restored, .restarted, .alreadyHealthy:
            true
        case .skippedStale, .dependencySkipped, .refused, .failed, .uncertain:
            false
        }
    }
}
