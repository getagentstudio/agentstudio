import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation

enum AppIPCActionAuthorization: Sendable {
    case direct
    case directOwnPane(AppIPCOwnPaneAssertion)
    case approvedExplicitTarget
}

@MainActor
package protocol AppIPCApprovalTargetLabeling: Sendable {
    func approvalTargetLabels(paneIds: [UUID], workspaceIds: Set<UUID>)
        -> (panes: [UUID: String], workspaces: [UUID: String])
}

package struct AppIPCActionPolicy: Sendable {
    static let directMethods: Set<String> = [
        "system.identify", "system.version", "system.capabilities", "window.list", "window.current",
        "workspace.list", "workspace.current", "tab.list", "pane.list", "pane.current", "pane.snapshot",
        "command.list", "drawer.browse",
    ]

    static let actionControlMethods: Set<String> = ["pane.start", "pane.restore", "actions.run", "actions.status"]

    static let guardedMethods: Set<String> = [
        "pane.focus", "pane.split", "pane.close", "drawer.toggle", "drawer.addPane",
        "terminal.status", "terminal.snapshot", "terminal.wait", "terminal.send",
    ]

    let queryPort: any AppIPCQueryPort
    let ownPaneScopePort: any AppIPCOwnPaneScopePort

    func handles(_ request: AppIPCMethodAuthorizationRequest) -> Bool {
        Self.directMethods.contains(request.methodName) || Self.actionControlMethods.contains(request.methodName)
            || Self.guardedMethods.contains(request.methodName) || Self.isLayoutCommand(request)
    }

    static func isLayoutCommand(_ request: AppIPCMethodAuthorizationRequest) -> Bool {
        request.methodName == AppIPCMethodNames.commandExecute
            && request.additionalScopes.contains { $0.privilege == .layoutMutate }
    }

    func run(
        _ input: AppIPCActionInvocation,
        execute: @escaping @Sendable (AppIPCActionAuthorization) async throws -> AppIPCInvocationResult
    ) async throws -> AppIPCInvocationResult {
        let methodName = input.request.methodName
        guard let requester = input.context.actionRequester, let broker = input.context.actionApprovalBroker else {
            throw AuthorizationError(reason: .unauthorized)
        }
        let request = input.request
        let actionName = request.commandId ?? methodName
        if case .closesPane(let closingPane) = request.agentArgumentRule, closingPane == requester.originPaneId {
            throw AuthorizationError.refusedForAgent(actionName)
        }
        if case .addsDrawerChild(_, let content) = request.agentArgumentRule {
            switch content {
            case .bridge, .codeViewer: throw AuthorizationError.refusedForAgent(actionName)
            case .terminal, .browser: break
            }
        }
        if let assertion = try await authorizeOwnPane(input) {
            return try await execute(.directOwnPane(assertion))
        }
        let workspaceIds = try await resolveWorkspaceIds(request)
        let hasGrant = await input.context.hasActionGrant(workspaceIds: workspaceIds)
        let prompt = hasGrant ? nil : await approvalPrompt(for: input, workspaceIds: workspaceIds)
        let receipt = try await broker.submitOrAwaitApproval(
            .init(
                correlationId: input.correlationId, payload: input.payload, requester: requester,
                prompt: prompt),
            onPending: { await input.context.publishApprovalPending($0, timeoutSeconds: $1) },
            execute: {
                guard try await resolveWorkspaceIds(request) == workspaceIds else {
                    throw AppIPCQueryError(reason: .targetNotFound)
                }
                switch try await execute(.approvedExplicitTarget) {
                case .value(let value): return value
                case .encoded(let bytes): return try JSONDecoder().decode(JSONValue.self, from: bytes)
                }
            })
        if let token = receipt.sessionGrantToken, case .object(var result) = receipt.result {
            result["grantedSessionToken"] = .string(token)
            if let expiresAt = receipt.grantExpiresAt {
                result["grantExpiresAt"] = try JSONRPCCodec.encodeJSONValue(expiresAt)
            }
            return .value(.object(result))
        }
        return .value(receipt.result)
    }

    private func authorizeOwnPane(_ input: AppIPCActionInvocation) async throws -> AppIPCOwnPaneAssertion? {
        guard let assertion = AppIPCOwnPaneAssertion(principal: input.context.principal),
            !input.request.resolvedPaneIds.isEmpty,
            let scope = await ownPaneScopePort.ownPaneScope(boundPaneId: assertion.boundPaneId),
            input.request.resolvedPaneIds.allSatisfy({ scope.membership(of: $0) != .outside })
        else { return nil }
        if input.request.agentArgumentRule == .credentialPaneOnly,
            input.request.resolvedPaneIds != [assertion.boundPaneId]
        {
            return nil
        }
        try AppIPCPaneAgentAuthorization.checkArgumentRule(
            input.request.agentArgumentRule, scope: scope,
            refusedName: input.request.commandId ?? input.request.methodName)
        return assertion
    }

    private func resolveWorkspaceIds(_ request: AppIPCMethodAuthorizationRequest) async throws -> Set<UUID> {
        var workspaceIds: Set<UUID> = []
        if case .workspace(let id) = request.target { workspaceIds.insert(id) }
        for paneId in request.resolvedPaneIds {
            let pane = try await queryPort.snapshotPane(paneId, ownPaneAssertion: nil)
            workspaceIds.insert(pane.workspace.id)
        }
        if request.target == .app && request.resolvedPaneIds.isEmpty { return [] }
        return workspaceIds
    }

    private func approvalPrompt(
        for input: AppIPCActionInvocation, workspaceIds: Set<UUID>
    ) async -> ActionApprovalBroker.PromptDetails {
        let request = input.request
        let scope: IPCGrantScope =
            if workspaceIds.count == 1, request.target != .app, let workspaceId = workspaceIds.first {
                .workspace(workspaceId)
            } else {
                .app
            }
        let labels = await (queryPort as? any AppIPCApprovalTargetLabeling)?.approvalTargetLabels(
            paneIds: request.resolvedPaneIds, workspaceIds: workspaceIds)
        let destinations: [(label: String, paneId: UUID?)]
        if !request.resolvedPaneIds.isEmpty {
            destinations = request.resolvedPaneIds.map {
                (IPCApprovalPreviewText.destination("Pane", title: labels?.panes[$0], id: $0), $0)
            }
        } else if case .workspace(let workspaceId) = scope {
            destinations = [
                (
                    IPCApprovalPreviewText.destination(
                        "Workspace", title: labels?.workspaces[workspaceId], id: workspaceId), nil
                )
            ]
        } else {
            destinations = [("All workspaces", nil)]
        }
        let summary =
            input.terminalSendInput.map(IPCApprovalPreviewText.terminalInput)
            ?? request.commandId ?? request.methodName
        let workspaceName = workspaceIds.count == 1 ? workspaceIds.first.flatMap { labels?.workspaces[$0] } : nil
        return .init(
            defaultScope: scope, offersWholeAppScope: workspaceIds.count != 1,
            actions: destinations.map {
                IPCApprovalActionPreview(
                    method: request.methodName, destination: $0.label, summary: summary,
                    targetPaneId: $0.paneId, workspaceName: workspaceName)
            })
    }
}

struct AppIPCActionInvocation: Sendable {
    let context: AppIPCConnectionContext
    let request: AppIPCMethodAuthorizationRequest
    let correlationId: UUID
    let payload: Data
    let terminalSendInput: String?
}
