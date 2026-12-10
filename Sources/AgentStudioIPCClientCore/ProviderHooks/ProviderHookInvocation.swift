import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

/// Delivers one projected provider event to the running app.
///
/// The live value is the ordinary authenticated client path: discover the
/// selected compiled contract, then call `session.event` with the pane credential the pane
/// environment already carries. It is a value rather than a direct call so the
/// hook runner can be proven without a socket.
package struct ProviderHookDelivery: Sendable {
    package let deliver:
        @Sendable (IPCSessionEventParams, AgentStudioIPCClientConfiguration, CallDeadline) throws -> Void
    package let recordRefusal:
        @Sendable (IPCSessionRefusalParams, AgentStudioIPCClientConfiguration, CallDeadline) throws -> Void

    package let reportStatus:
        @Sendable (IPCSessionStatusParams, AgentStudioIPCClientConfiguration, CallDeadline) throws -> Void
    package let prepareAgentLine: (@Sendable (ProviderHookAgentLine.Props) throws -> PreparedPaneCLIWrite?)?

    package init(
        deliver:
            @escaping @Sendable (IPCSessionEventParams, AgentStudioIPCClientConfiguration, CallDeadline) throws
            -> Void,
        recordRefusal:
            @escaping @Sendable (IPCSessionRefusalParams, AgentStudioIPCClientConfiguration, CallDeadline) throws ->
            Void,
        reportStatus:
            @escaping @Sendable (IPCSessionStatusParams, AgentStudioIPCClientConfiguration, CallDeadline) throws -> Void,
        prepareAgentLine: (@Sendable (ProviderHookAgentLine.Props) throws -> PreparedPaneCLIWrite?)? = nil
    ) {
        self.deliver = deliver
        self.recordRefusal = recordRefusal
        self.reportStatus = reportStatus
        self.prepareAgentLine = prepareAgentLine
    }

    package static func liveIPC(
        exampleIdentifierProvider: @escaping @Sendable () -> UUID
    ) -> Self {
        Self(
            deliver: { params, configuration, deadline in
                let examples = IPCBuiltInMethodExampleContext(
                    illustrativeIdentifier: exampleIdentifierProvider()
                )
                let descriptors = try IPCCompiledInvocationResolver().resolve(
                    arguments: ["session.event"], authenticated: configuration.authToken != nil,
                    inputs: .init(examples: examples))
                guard let descriptor = descriptors.first(where: { $0.metadata.name == "session.event" })
                else {
                    throw ProviderHookFailure.methodUnavailable
                }
                let invocation = try IPCDescriptorInvocation(
                    descriptor: descriptor,
                    normalizedParameters: descriptor.normalizeParameters(JSONEncoder().encode(params)),
                    presentation: .tooling
                )
                let client = AgentStudioIPCClient(
                    configuration: configuration, descriptors: descriptors, deadline: deadline)
                switch try client.call(invocation) {
                case .success:
                    return
                case .remoteFailure(let failure):
                    throw ProviderHookFailure.rejected(failure.documentedReason ?? "requestRejected")
                }
            },
            recordRefusal: { params, configuration, deadline in
                try ProviderHookRefusalInvocation.send(params: params, configuration: configuration, deadline: deadline)
            },
            reportStatus: { params, configuration, deadline in
                let descriptors = try IPCCompiledInvocationResolver().resolve(
                    arguments: ["session.status"], authenticated: false,
                    inputs: .init(examples: .init(illustrativeIdentifier: params.correlationId)))
                guard let descriptor = descriptors.first(where: { $0.metadata.name == "session.status" }) else {
                    throw ProviderHookFailure.methodUnavailable
                }
                let invocation = try IPCDescriptorInvocation(
                    descriptor: descriptor,
                    normalizedParameters: descriptor.normalizeParameters(JSONEncoder().encode(params)),
                    presentation: .tooling)
                let client = AgentStudioIPCClient(
                    configuration: configuration.withAuthToken(nil), descriptors: descriptors, deadline: deadline)
                if case .remoteFailure(let failure) = try client.call(invocation) { throw failure }
            },
            prepareAgentLine: { try ProviderHookAgentLine.prepare($0, identifiers: exampleIdentifierProvider) })
    }

    /// Only Codex SessionEnd is provider-forced synchronous. Interrupt stays
    /// async despite sharing the provider's lifecycle timeout cap.
    package static func codexCallLimit(for event: CodexHookEventName) -> Duration {
        switch event {
        case .sessionEnd: CLIPolicy.synchronousLifecycleHookLimit
        case .interrupt: CLIPolicy.asyncLifecycleHookLimit
        default: CLIPolicy.hookCallLimit
        }
    }
}

package enum ProviderHookFailure: Error, Equatable, Sendable {
    case methodUnavailable
    case rejected(String)

    package var reasonLabel: String {
        switch self {
        case .methodUnavailable: "session.event unavailable"
        case .rejected(let reason): reason
        }
    }
}

/// Runs one provider hook end to end: guard, read, project, deliver.
///
/// Every path returns `0`. A hook that fails must never block the provider, so
/// diagnostics go only to the CLI's private log, never the provider's streams.
package enum ProviderHookInvocation {
    package static let paneTokenVariable = "AGENTSTUDIO_PANE_TOKEN"
    package static let socketVariable = "AGENTSTUDIO_IPC_SOCKET"

    package struct Props: Sendable {
        package let eventName: String
        package let environment: [String: String]
        package let standardInput: @Sendable () throws -> Data
        package let correlationIdProvider: @Sendable () -> UUID
        package let delivery: ProviderHookDelivery
        package let standardErrorSink: @Sendable (String) -> Void
        package let deadline: CallDeadline?
        package let wallNow: @Sendable () -> Date
        package let lifecycleWriter: ProviderLifecycleOutboxWriter?

        package init(
            eventName: String,
            environment: [String: String],
            standardInput: @escaping @Sendable () throws -> Data,
            correlationIdProvider: @escaping @Sendable () -> UUID,
            delivery: ProviderHookDelivery,
            standardErrorSink: @escaping @Sendable (String) -> Void,
            deadline: CallDeadline? = nil,
            wallNow: @escaping @Sendable () -> Date = { Date() },
            lifecycleWriter: ProviderLifecycleOutboxWriter? = nil
        ) {
            self.eventName = eventName
            self.environment = environment
            self.standardInput = standardInput
            self.correlationIdProvider = correlationIdProvider
            self.delivery = delivery
            self.standardErrorSink = standardErrorSink
            self.deadline = deadline
            self.wallNow = wallNow
            self.lifecycleWriter = lifecycleWriter
        }
    }

    @discardableResult
    package static func runCodexHook(_ props: Props) -> Int32 {
        let reportedAt = props.wallNow()
        guard let eventName = CodexHookEventName(rawValue: props.eventName) else {
            props.standardErrorSink(IPCAgentConnectionRefusalReason.undecodablePayload.rawValue)
            return 0
        }
        let eventLimit = ProviderHookDelivery.codexCallLimit(for: eventName)
        let ingressDeadline = props.deadline ?? CallDeadline(limit: eventLimit)
        let deadline = ingressDeadline.capped(to: eventLimit)
        guard let configuration = ProviderHookStatusReporting.configuration(environment: props.environment) else {
            return 0
        }
        // The event may carry no Sessions meaning; then read nothing, say nothing.
        guard CodexHookProjection.isProjected(eventName) else { return 0 }
        let payload: CodexHookPayload
        do {
            payload = try JSONDecoder().decode(CodexHookPayload.self, from: try props.standardInput())
        } catch {
            recordPayloadRefusal(
                ProviderHookRefusalInvocation.reason(for: error), props: props, configuration: configuration,
                deadline: deadline)
            return 0
        }
        guard !payload.sessionId.isEmpty else {
            recordPayloadRefusal(.noSessionId, props: props, configuration: configuration, deadline: deadline)
            return 0
        }
        guard
            let projected = CodexHookProjection.project(
                eventName: eventName, payload: payload, freshOccurrenceIdentifier: props.correlationIdProvider)
        else {
            return 0
        }
        let parameters = IPCSessionEventParams(
            handle: "self", provider: projected.provider, event: projected.event,
            correlationId: props.correlationIdProvider())
        ProviderHookStatusReporting(
            environment: props.environment, configuration: configuration, delivery: props.delivery,
            deadline: deadline, diagnosticSink: props.standardErrorSink, lifecycleWriter: props.lifecycleWriter
        ).event(
            parameters, reportedAt: reportedAt,
            lineAllowed: payload.agentId?.isEmpty != false)
        return 0
    }

    @discardableResult
    package static func runCursorHook(_ props: Props) -> Int32 {
        let reportedAt = props.wallNow()
        guard let event = CursorHookEventName(rawValue: props.eventName) else { return 0 }
        let deadline = (props.deadline ?? CallDeadline(limit: CLIPolicy.hookCallLimit))
            .capped(to: CLIPolicy.hookCallLimit)
        guard let configuration = ProviderHookStatusReporting.configuration(environment: props.environment) else {
            return 0
        }
        let payload: CursorHookPayload
        do {
            payload = try JSONDecoder().decode(CursorHookPayload.self, from: try props.standardInput())
        } catch {
            recordPayloadRefusal(
                ProviderHookRefusalInvocation.reason(for: error), props: props, configuration: configuration,
                deadline: deadline)
            return 0
        }
        guard !payload.conversationId.isEmpty else {
            recordPayloadRefusal(.noSessionId, props: props, configuration: configuration, deadline: deadline)
            return 0
        }
        guard
            let projected = CursorHookProjection.project(
                eventName: event, payload: payload, freshOccurrenceIdentifier: props.correlationIdProvider)
        else {
            recordPayloadRefusal(.undecodablePayload, props: props, configuration: configuration, deadline: deadline)
            return 0
        }
        ProviderHookStatusReporting(
            environment: props.environment, configuration: configuration, delivery: props.delivery,
            deadline: deadline, diagnosticSink: props.standardErrorSink, lifecycleWriter: props.lifecycleWriter
        ).event(
            .init(
                handle: "self", provider: projected.provider, event: projected.event,
                correlationId: props.correlationIdProvider()), reportedAt: reportedAt)
        return 0
    }

    @discardableResult
    package static func runAgyHook(_ props: Props) -> Int32 {
        guard let event = AgyHookEventName(rawValue: props.eventName), event != .postInvocation,
            let configuration = ProviderHookStatusReporting.configuration(environment: props.environment)
        else { return 0 }
        let deadline = (props.deadline ?? CallDeadline(limit: CLIPolicy.asyncLifecycleHookLimit))
            .capped(to: CLIPolicy.asyncLifecycleHookLimit)
        let payload: AgyHookPayload
        do {
            payload = try JSONDecoder().decode(AgyHookPayload.self, from: try props.standardInput())
        } catch {
            recordPayloadRefusal(
                ProviderHookRefusalInvocation.reason(for: error), props: props, configuration: configuration,
                deadline: deadline)
            return 0
        }
        guard !payload.conversationId.isEmpty else {
            recordPayloadRefusal(.noSessionId, props: props, configuration: configuration, deadline: deadline)
            return 0
        }
        guard
            let projected = AgyHookProjection.project(
                eventName: event, payload: payload, occurrenceId: props.correlationIdProvider())
        else { return 0 }
        ProviderHookStatusReporting(
            environment: props.environment, configuration: configuration, delivery: props.delivery,
            deadline: deadline, diagnosticSink: props.standardErrorSink, lifecycleWriter: props.lifecycleWriter
        ).event(
            .init(
                handle: "self", provider: projected.provider, event: projected.event,
                correlationId: props.correlationIdProvider()), reportedAt: props.wallNow())
        return 0
    }

    private static func recordPayloadRefusal(
        _ reason: IPCSessionRefusalReason, props: Props,
        configuration: AgentStudioIPCClientConfiguration, deadline: CallDeadline
    ) {
        ProviderHookStatusReporting(
            environment: props.environment, configuration: configuration, delivery: props.delivery,
            deadline: deadline, diagnosticSink: props.standardErrorSink
        ).refusal(
            .init(handle: "self", reason: reason, event: props.eventName, correlationId: props.correlationIdProvider()))
    }
}
