import Foundation

package struct IPCActionControlMethodDescriptors: Sendable {
    package let paneStart: IPCMethodDescriptor<IPCPaneStartParams, IPCPaneStartReceipt>
    package let paneRestore: IPCMethodDescriptor<IPCPaneRestoreParams, IPCActionBatchReceipt>
    package let actionsRun: IPCMethodDescriptor<IPCActionBatchParams, IPCActionBatchReceipt>
    package let actionsStatus: IPCMethodDescriptor<IPCActionStatusParams, IPCActionStatusResult>

    init(representations: [String: any IPCMethodDescriptorRepresentation]) throws {
        paneStart = try Self.paneStartEntry.typedDescriptor(in: representations)
        paneRestore = try Self.paneRestoreEntry.typedDescriptor(in: representations)
        actionsRun = try Self.actionsRunEntry.typedDescriptor(in: representations)
        actionsStatus = try Self.actionsStatusEntry.typedDescriptor(in: representations)
    }

    static let paneStartEntry = IPCBuiltInMethodEntry<IPCPaneStartParams, IPCPaneStartReceipt>(
        name: "pane.start", summary: "Request approval to launch a terminal at an explicit destination.",
        modelCalls: [], correlationPolicy: .required, agentEligibility: .anyTarget,
        makeDescriptor: { name, summary, _, eligibility, inputs in
            let example = inputs.examples
            return try IPCBuiltInDescriptorSupport.mutation(
                name: name, description: summary, parameters: startExample(example),
                result: IPCPaneStartReceipt(
                    requestId: example.commandId, correlationId: example.correlationId,
                    result: .started(
                        paneId: example.paneId, tabId: example.tabId, workspaceId: example.workspaceId,
                        launchLabel: "Codex")),
                metadata: guardedMutation(eligibility, owner: .workspaceAction))
        })

    static let paneRestoreEntry = IPCBuiltInMethodEntry<IPCPaneRestoreParams, IPCActionBatchReceipt>(
        name: "pane.restore", summary: "Request approval to recover explicitly addressed terminal panes.",
        modelCalls: [], correlationPolicy: .required, agentEligibility: .anyTarget,
        makeDescriptor: { name, summary, _, eligibility, inputs in
            let example = inputs.examples
            return try IPCBuiltInDescriptorSupport.mutation(
                name: name, description: summary,
                parameters: IPCPaneRestoreParams(
                    paneIds: [example.paneId], allowLiveDaemonStop: false, correlationId: example.correlationId),
                result: IPCActionBatchReceipt(
                    requestId: example.commandId, correlationId: example.correlationId,
                    entries: [
                        .restored(paneId: example.paneId, scrollbackReplayed: true, resumedTool: "codex")
                    ]),
                metadata: guardedMutation(eligibility, owner: .workspaceAction))
        })

    static let actionsRunEntry = IPCBuiltInMethodEntry<IPCActionBatchParams, IPCActionBatchReceipt>(
        name: "actions.run", summary: "Request one approval for an ordered batch of pane actions.",
        modelCalls: [], correlationPolicy: .required, agentEligibility: .anyTarget,
        makeDescriptor: { name, summary, _, eligibility, inputs in
            let example = inputs.examples
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try IPCBuiltInDescriptorSupport.mutation(
                name: name, description: summary,
                parameters: IPCActionBatchParams(
                    correlationId: example.correlationId,
                    steps: [
                        IPCActionBatchStep(
                            stepIndex: 1, method: "pane.start",
                            parametersJSON: try encoder.encode(startExample(example)))
                    ]),
                result: IPCActionBatchReceipt(
                    requestId: example.commandId, correlationId: example.correlationId,
                    entries: [.applied(summary: "Started terminal", createdPaneId: example.paneId)]),
                metadata: guardedMutation(eligibility, owner: .permissionBroker))
        })

    static let actionsStatusEntry = IPCBuiltInMethodEntry<IPCActionStatusParams, IPCActionStatusResult>(
        name: "actions.status", summary: "Read the caller’s existing action request by correlation ID.",
        modelCalls: [], correlationPolicy: .notAccepted, agentEligibility: .anyTarget,
        makeDescriptor: { name, summary, _, eligibility, inputs in
            let example = inputs.examples
            return try IPCBuiltInDescriptorSupport.read(
                name: name, description: summary,
                parameters: IPCActionStatusParams(correlationId: example.correlationId),
                result: IPCActionStatusResult(
                    phase: .pending, requestId: example.commandId, correlationId: example.correlationId),
                privilege: .permissionRead, dataScope: .permissionState, exposure: .allChannels,
                owner: .permissionBroker, agentEligibility: eligibility)
        })

    private static func startExample(_ example: IPCBuiltInMethodExampleContext) -> IPCPaneStartParams {
        IPCPaneStartParams(
            placement: .newTab(workspaceId: example.workspaceId), cwd: "/tmp",
            launch: .preset(agent: .codex, extraArgs: []), correlationId: example.correlationId)
    }

    private static func guardedMutation(
        _ eligibility: IPCAgentEligibility?,
        owner: IPCExecutionOwner
    ) -> IPCBuiltInDescriptorSupport.MutationMetadata {
        .init(
            privilege: .layoutMutate, dataScope: .paneContext, targetKinds: [], owner: owner,
            semantics: .discriminated,
            errors: [
                IPCBuiltInDescriptorSupport.invalidParams,
                IPCBuiltInDescriptorSupport.unavailable,
                .init(reason: "approvalDenied", description: "The owner declined the action request."),
                .init(reason: "approvalExpired", description: "The approval deadline passed."),
                .init(reason: "conflictingCorrelationId", description: "The correlation ID names a different request."),
            ],
            exposure: .allChannels, agentEligibility: eligibility)
    }
}
