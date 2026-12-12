import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

/// Everything one `agentstudio hook claude <Event>` invocation needs from its
/// process, named so tests drive it without a process.
package struct ClaudeCodeHookInvocationInputs {
    package let arguments: [String]
    package let environment: [String: String]
    package let standardInput: () throws -> Data
    package let identifierGenerator: () -> UUID
    package let diagnosticSink: (String) -> Void
    package let deadline: CallDeadline?
    package let wallNow: @Sendable () -> Date
    /// Receives only a verified native PermissionRequest decision.
    package let standardOutputSink: (String) -> Void
    /// `nil` uses the live compiled client when the installed wrapper marks
    /// the invocation for native reporting.
    package let nativeTransport: ProviderNativeRequestTransport?
    /// Starts the separate human-answer deadline for a native ask.
    package let askDeadline: (Duration) -> CallDeadline

    package init(
        arguments: [String],
        environment: [String: String],
        standardInput: @escaping () throws -> Data,
        identifierGenerator: @escaping () -> UUID,
        diagnosticSink: @escaping (String) -> Void,
        deadline: CallDeadline? = nil,
        wallNow: @escaping @Sendable () -> Date = { Date() },
        standardOutputSink: @escaping (String) -> Void = { _ in },
        nativeTransport: ProviderNativeRequestTransport? = nil,
        askDeadline: @escaping (Duration) -> CallDeadline = { CallDeadline(limit: $0) }
    ) {
        self.arguments = arguments
        self.environment = environment
        self.standardInput = standardInput
        self.identifierGenerator = identifierGenerator
        self.diagnosticSink = diagnosticSink
        self.deadline = deadline
        self.wallNow = wallNow
        self.standardOutputSink = standardOutputSink
        self.nativeTransport = nativeTransport
        self.askDeadline = askDeadline
    }
}

/// Runs one Claude Code hook: read the hook document from stdin once, submit
/// it as `session.event` over the pane's authenticated connection when the
/// pane identity exists, and, when the installed wrapper marked the call,
/// report the native fact through `native.session.event`.
///
/// The hook is a bystander in Claude Code's turn. It always exits 0. Standard
/// output stays empty except for one verified native PermissionRequest
/// decision, because Claude Code parses hook stdout as a decision document and
/// treats a non-zero exit as a hook failure the user sees. Every refusal,
/// missing credential and transport failure is therefore a silent success
/// here. Diagnostics go only to the CLI's private log.
package enum ClaudeCodeHookInvocation {
    package static let commandPrefix = ["hook", "claude"]

    /// - Returns: the process exit code when `arguments` address this command,
    ///   and `nil` when they belong to another command.
    package static func handle(_ inputs: ClaudeCodeHookInvocationInputs) -> Int32? {
        let reportedAt = inputs.wallNow()
        guard Array(inputs.arguments.prefix(commandPrefix.count)) == commandPrefix else {
            return nil
        }
        guard !PaneSessionReportingPolicy.isBackgroundSession(environment: inputs.environment) else { return 0 }
        let deadline = inputs.deadline ?? CallDeadline(limit: CLIPolicy.hookCallLimit)
        let remainder = Array(inputs.arguments.dropFirst(commandPrefix.count))
        guard remainder.count == 1, let announcedEvent = remainder.first, !announcedEvent.hasPrefix("--") else {
            inputs.diagnosticSink(IPCAgentConnectionRefusalReason.undecodablePayload.rawValue)
            return 0
        }
        let providerVersion = ClaudeSessionRelease.current(environment: inputs.environment)
        let paneReporting =
            inputs.environment["AGENTSTUDIO_PANE_TOKEN"].map({ !$0.isEmpty }) == true
            || ProviderHookStatusReporting.configuration(environment: inputs.environment) != nil
        let nativeReporting = ProviderNativeHookPolicy.isEnabled(environment: inputs.environment)
        guard paneReporting || nativeReporting else { return 0 }
        let input: Data
        do {
            input = try inputs.standardInput()
        } catch {
            if paneReporting {
                reportPayloadRefusal(
                    ProviderHookRefusalInvocation.reason(for: error), event: announcedEvent, inputs: inputs,
                    deadline: deadline)
            } else {
                inputs.diagnosticSink(IPCAgentConnectionRefusalReason.undecodablePayload.rawValue)
            }
            return 0
        }
        if paneReporting {
            submit(
                announcedEvent: announcedEvent, input: input, providerVersion: providerVersion, inputs: inputs,
                deadline: deadline, reportedAt: reportedAt)
        }
        if nativeReporting {
            ProviderHookNativeRequests(
                props: .init(
                    environment: inputs.environment, transport: inputs.nativeTransport ?? .live(),
                    identifierGenerator: inputs.identifierGenerator, diagnosticSink: inputs.diagnosticSink,
                    standardOutputSink: inputs.standardOutputSink, reportDeadline: deadline, wallNow: inputs.wallNow,
                    askDeadline: inputs.askDeadline)
            ).runClaude(announcedEvent: announcedEvent, input: input, providerVersion: providerVersion)
        }
        return 0
    }

    private static func submit(
        announcedEvent: String,
        input: Data,
        providerVersion: String,
        inputs: ClaudeCodeHookInvocationInputs,
        deadline: CallDeadline, reportedAt: Date
    ) {
        let payload: ClaudeCodeHookPayload
        do {
            payload = try JSONDecoder().decode(ClaudeCodeHookPayload.self, from: input)
        } catch {
            reportPayloadRefusal(
                ProviderHookRefusalInvocation.reason(for: error), event: announcedEvent, inputs: inputs,
                deadline: deadline)
            return
        }
        guard !payload.sessionId.isEmpty else {
            reportPayloadRefusal(.noSessionId, event: announcedEvent, inputs: inputs, deadline: deadline)
            return
        }
        guard let configuration = ProviderHookStatusReporting.configuration(environment: inputs.environment) else {
            inputs.diagnosticSink(IPCAgentConnectionRefusalReason.appUnavailable.rawValue)
            return
        }
        let correlationID = inputs.identifierGenerator()
        let delivery = ProviderHookDelivery.liveIPC(exampleIdentifierProvider: { correlationID })
        let outcome = ClaudeCodeHookProjection.project(
            payload: payload, providerVersion: providerVersion,
            correlationIdentifier: correlationID, freshOccurrenceIdentifier: inputs.identifierGenerator)
        guard case .projected(let params) = outcome else { return }
        ProviderHookStatusReporting(
            environment: inputs.environment, configuration: configuration, delivery: delivery,
            deadline: deadline, diagnosticSink: inputs.diagnosticSink
        ).event(params, reportedAt: reportedAt, lineAllowed: payload.agentId?.isEmpty != false)
    }

    private static func reportPayloadRefusal(
        _ reason: IPCSessionRefusalReason, event: String, inputs: ClaudeCodeHookInvocationInputs, deadline: CallDeadline
    ) {
        guard let configuration = ProviderHookStatusReporting.configuration(environment: inputs.environment) else {
            inputs.diagnosticSink(reason.rawValue)
            return
        }
        let correlationID = inputs.identifierGenerator()
        ProviderHookStatusReporting(
            environment: inputs.environment, configuration: configuration,
            delivery: .liveIPC(exampleIdentifierProvider: { correlationID }),
            deadline: deadline, diagnosticSink: inputs.diagnosticSink
        ).refusal(.init(handle: "self", reason: reason, event: event, correlationId: correlationID))
    }

}

package enum ClaudeCodeHookInvocationError: Error, Equatable, Sendable {
    case sessionEventUnavailable
    case reportRejected
}
