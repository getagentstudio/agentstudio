import AgentStudioProgrammaticControl
import Foundation

/// The hook's give-up limit is distinct from the warm-call performance budget.
package enum CLIPolicy {
    package static let hookCallLimit: Duration = .seconds(2)
    package static let asyncLifecycleHookLimit: Duration = .milliseconds(750)
    package static let synchronousLifecycleHookLimit: Duration = .milliseconds(250)
    package static let noticeQueueReserve: Duration = .milliseconds(250)
    package static let ordinaryCallLimit: Duration = .seconds(5)
    package static let defaultAskTimeout: Duration = .seconds(60)

    static let guardedLegacyMethods: Set<String> = [
        "pane.focus", "pane.split", "pane.close", "drawer.toggle", "drawer.addPane",
        "terminal.status", "terminal.snapshot", "terminal.send", "terminal.wait", "command.execute",
    ]

    static func descriptorCallLimit(_ invocation: IPCDescriptorInvocation) throws -> Duration {
        let method = invocation.descriptor.metadata.name
        if let verb = IPCControlCLIVerb(rawValue: method) {
            guard let waitSeconds = try verb.waitSeconds(parameters: invocation.normalizedParameters.data) else {
                return ordinaryCallLimit
            }
            return .seconds(waitSeconds) + ordinaryCallLimit
        }
        guard guardedLegacyMethods.contains(method) else { return ordinaryCallLimit }
        let approvalLimit = Duration.seconds(IPCActionApprovalWait.seconds(requested: nil)) + ordinaryCallLimit
        guard method == "terminal.wait" else { return approvalLimit }
        let parameters = try JSONDecoder().decode(
            IPCTerminalWaitParams.self, from: invocation.normalizedParameters.data)
        // The server starts its independently bounded runtime wait after approval.
        return approvalLimit + .seconds(min(parameters.timeoutSeconds, 86_400))
    }
}
