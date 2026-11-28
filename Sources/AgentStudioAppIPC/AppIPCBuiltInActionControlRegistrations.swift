import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation

extension AppIPCBuiltInMethodRegistrations {
    static func actionControlRegistrations(inputs: AppIPCBuiltInRegistrationInputs) throws
        -> [AnyAppIPCMethodRegistration]
    {
        let catalog = inputs.catalog.actionControl
        let actionControl = inputs.ports.actionControlPort
        return try [
            AppIPCTypedMethodRegistration(
                descriptorRepresentations: inputs.descriptorRepresentations(for: catalog.paneStart),
                correlation: .required { try validatedActionCorrelation($0.correlationId) },
                resolveTarget: { parameters, _, _ in AppIPCBuiltInRegistrationSupport.appTarget(parameters) },
                connectionHandler: { parameters, context, _ in
                    try await startPane(parameters, context: context, port: actionControl)
                },
                execution: .waitsBesideReader
            ).erase(),
            AppIPCTypedMethodRegistration(
                descriptorRepresentations: inputs.descriptorRepresentations(for: catalog.paneRestore),
                correlation: .required { try validatedActionCorrelation($0.correlationId) },
                resolveTarget: { parameters, _, _ in AppIPCBuiltInRegistrationSupport.appTarget(parameters) },
                connectionHandler: { parameters, context, _ in
                    try await restorePanes(parameters, context: context, port: actionControl)
                },
                execution: .waitsBesideReader
            ).erase(),
            AppIPCTypedMethodRegistration(
                descriptorRepresentations: inputs.descriptorRepresentations(for: catalog.actionsRun),
                correlation: .required { try validatedActionCorrelation($0.correlationId) },
                resolveTarget: { parameters, _, _ in AppIPCBuiltInRegistrationSupport.appTarget(parameters) },
                connectionHandler: { parameters, context, _ in
                    try await runActions(parameters, context: context, catalog: catalog, port: actionControl)
                },
                execution: .waitsBesideReader
            ).erase(),
            AppIPCTypedMethodRegistration(
                descriptorRepresentations: inputs.descriptorRepresentations(for: catalog.actionsStatus),
                correlation: .notRequired,
                resolveTarget: { parameters, _, _ in AppIPCBuiltInRegistrationSupport.appTarget(parameters) },
                connectionHandler: { parameters, context, _ in try await actionStatus(parameters, context: context) }
            ).erase(),
        ]
    }

    private static func startPane(
        _ parameters: IPCPaneStartParams, context: AppIPCConnectionContext, port: (any AppIPCActionControlPort)?
    ) async throws -> IPCPaneStartReceipt {
        guard let port else { throw actionControlUnavailable }
        let prepared = await port.preparePaneStart(parameters)
        let receipt = try await requestReviewedActionReceipt(
            method: "pane.start", parameters: parameters, correlationId: parameters.correlationId,
            targets: prepared.targets, context: context
        ) {
            try await JSONRPCCodec.encodeJSONValue(prepared.execute())
        }
        return IPCPaneStartReceipt(
            requestId: receipt.requestId, correlationId: receipt.correlationId,
            grantedSessionToken: receipt.sessionGrantToken, grantExpiresAt: receipt.grantExpiresAt,
            result: try decodeBrokerResult(IPCPaneStartResult.self, value: receipt.result))
    }

    private static func restorePanes(
        _ parameters: IPCPaneRestoreParams, context: AppIPCConnectionContext, port: (any AppIPCActionControlPort)?
    ) async throws -> IPCActionBatchReceipt {
        guard let port else { throw actionControlUnavailable }
        guard parameters.workspaceId != nil || !parameters.paneIds.isEmpty,
            Set(parameters.paneIds).count == parameters.paneIds.count
        else { throw AgentStudioAppIPCRequestError.invalidParams }
        let prepared = await port.preparePaneRestore(parameters)
        let receipt = try await requestReviewedActionReceipt(
            method: "pane.restore", parameters: parameters, correlationId: parameters.correlationId,
            targets: prepared.targets, context: context
        ) {
            try await JSONRPCCodec.encodeJSONValue(prepared.execute())
        }
        return try batchReceipt(receipt)
    }

    private static func runActions(
        _ parameters: IPCActionBatchParams, context: AppIPCConnectionContext,
        catalog: IPCActionControlMethodDescriptors, port: (any AppIPCActionControlPort)?
    ) async throws -> IPCActionBatchReceipt {
        guard let port else { throw actionControlUnavailable }
        let actions = try decodeBatchActions(parameters, catalog: catalog)
        var preparedSteps: [IPCPreparedActionBatch.Step] = []
        for (step, action) in zip(parameters.steps, actions) {
            let prepared: IPCPreparedAction
            switch action {
            case .start(let parameters): prepared = await port.preparePaneStart(parameters).batchAction
            case .restore(let parameters): prepared = await port.preparePaneRestore(parameters)
            }
            preparedSteps.append(
                .init(stepIndex: step.stepIndex, dependsOnStep: step.dependsOnStep, action: prepared))
        }
        let batch = IPCPreparedActionBatch(steps: preparedSteps)
        let receipt = try await requestReviewedActionReceipt(
            method: "actions.run", parameters: parameters, correlationId: parameters.correlationId,
            targets: batch.targets, context: context, waitSeconds: parameters.waitTimeoutSeconds
        ) {
            try await JSONRPCCodec.encodeJSONValue(IPCActionBatchExecutor.execute(batch))
        }
        return try batchReceipt(receipt)
    }

    private enum ReviewedActionParameters {
        case start(IPCPaneStartParams)
        case restore(IPCPaneRestoreParams)
    }

    private static func decodeBatchActions(
        _ parameters: IPCActionBatchParams, catalog: IPCActionControlMethodDescriptors
    ) throws -> [ReviewedActionParameters] {
        var earlierSteps = Set<Int>()
        return try parameters.steps.map { step in
            guard !earlierSteps.contains(step.stepIndex),
                step.dependsOnStep.map({ earlierSteps.contains($0) }) ?? true
            else { throw AgentStudioAppIPCRequestError.invalidParams }
            earlierSteps.insert(step.stepIndex)
            switch step.method {
            case catalog.paneStart.name:
                let start = try catalog.paneStart.contract.decodeParameters(from: step.parametersJSON)
                _ = try validatedActionCorrelation(start.correlationId)
                return .start(start)
            case catalog.paneRestore.name:
                let restore = try catalog.paneRestore.contract.decodeParameters(from: step.parametersJSON)
                _ = try validatedActionCorrelation(restore.correlationId)
                guard restore.workspaceId != nil || !restore.paneIds.isEmpty,
                    Set(restore.paneIds).count == restore.paneIds.count
                else { throw AgentStudioAppIPCRequestError.invalidParams }
                return .restore(restore)
            default:
                throw AgentStudioAppIPCRequestError(
                    code: -32_002, message: "action is unavailable in a batch",
                    data: .object(["reason": .string(IPCActionFailureReason.refusedForAgent.rawValue)]))
            }
        }
    }

    private static func requestReviewedActionReceipt<Parameters: Encodable>(
        method: String, parameters: Parameters, correlationId: UUID, targets: [IPCReviewedActionTarget],
        context: AppIPCConnectionContext, waitSeconds: Int? = nil,
        execute: @escaping @Sendable () async throws -> JSONValue
    ) async throws -> ActionApprovalBroker.Receipt {
        guard let broker = context.actionApprovalBroker, let requester = context.actionRequester else {
            throw actionControlUnavailable
        }

        let workspaceIds = Set(targets.map(\.workspaceId))
        let coveringGrant = await context.hasActionGrant(workspaceIds: workspaceIds)
        let prompt = actionReviewPrompt(targets: targets, coveringGrant: coveringGrant)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(ActionPayload(method: method, parameters: parameters))
        let submission = ActionApprovalBroker.Submission(
            correlationId: correlationId, payload: payload, requester: requester, prompt: prompt,
            waitSeconds: waitSeconds)
        do {
            return try await broker.submitOrAwaitApproval(
                submission,
                onPending: { prompt, timeoutSeconds in
                    await context.publishApprovalPending(prompt, timeoutSeconds: timeoutSeconds)
                }, execute: execute)
        } catch let refusal as ActionApprovalBroker.Refusal {
            throw AgentStudioAppIPCRequestError(
                code: -32_002, message: refusal.rawValue,
                data: .object(["reason": .string(refusal.rawValue)]))
        }
    }

    static func actionReviewPrompt(
        targets: [IPCReviewedActionTarget], coveringGrant: Bool
    ) -> ActionApprovalBroker.PromptDetails? {
        // A timed workspace grant does not identify the daemon the owner
        // would stop. That approval must disclose the specific live stop.
        guard let first = targets.first, !coveringGrant || targets.contains(where: \.preview.stopsLiveDaemon)
        else { return nil }
        return .init(
            defaultScope: .workspace(first.workspaceId),
            offersWholeAppScope: targets.contains { $0.workspaceId != first.workspaceId },
            actions: targets.map(\.preview))
    }

    private struct ActionPayload<Parameters: Encodable>: Encodable {
        let method: String
        let parameters: Parameters
    }

    private static func actionStatus(
        _ parameters: IPCActionStatusParams, context: AppIPCConnectionContext
    ) async throws -> IPCActionStatusResult {
        let correlationId = try validatedActionCorrelation(parameters.correlationId)
        guard let broker = context.actionApprovalBroker, let requester = context.actionRequester else {
            throw actionControlUnavailable
        }
        switch await broker.status(correlationId: correlationId, requester: requester) {
        case nil:
            return .init(phase: .notFound, requestId: nil, correlationId: correlationId)
        case .pending(let prompt):
            return .init(phase: .pending, requestId: prompt.requestId, correlationId: correlationId)
        case .executing(let requestId):
            return .init(phase: .executing, requestId: requestId, correlationId: correlationId)
        case .settled(let requestId, .success(let receipt)):
            return .init(
                phase: .settled, requestId: requestId, correlationId: correlationId,
                startResult: try? decodeBrokerResult(IPCPaneStartResult.self, value: receipt.result),
                entries: try? decodeBrokerResult([IPCActionEntryOutcome].self, value: receipt.result))
        case .settled(let requestId, .failure(let error)):
            return .init(phase: failurePhase(error), requestId: requestId, correlationId: correlationId)
        }
    }

    private static func failurePhase(_ error: any Error) -> IPCActionStatusResult.Phase {
        switch error as? ActionApprovalBroker.Refusal {
        case .approvalDenied: .denied
        case .approvalExpired: .expired
        case .cancelled: .cancelled
        case .conflictingCorrelationId, .capacityReached, .invalidDecision, .grantUnavailable, nil: .settled
        }
    }

    private static func batchReceipt(_ receipt: ActionApprovalBroker.Receipt) throws -> IPCActionBatchReceipt {
        IPCActionBatchReceipt(
            requestId: receipt.requestId, correlationId: receipt.correlationId,
            grantedSessionToken: receipt.sessionGrantToken, grantExpiresAt: receipt.grantExpiresAt,
            entries: try decodeBrokerResult([IPCActionEntryOutcome].self, value: receipt.result))
    }

    private static func decodeBrokerResult<Result: Decodable>(_ type: Result.Type, value: JSONValue) throws -> Result {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
    }

    private static func validatedActionCorrelation(_ correlationId: UUID) throws -> UUID {
        guard UUIDv7.isV7(correlationId) else { throw AgentStudioAppIPCRequestError.invalidParams }
        return correlationId
    }

    private static let actionControlUnavailable = AgentStudioAppIPCRequestError(
        code: -32_005, message: "action control is unavailable", data: .object(["reason": .string("unavailable")]))
}
