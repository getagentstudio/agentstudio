import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

/// Named limits for native provider reporting and the one native callback ask.
package enum ProviderNativeHookPolicy {
    /// Set only by the installed wrapper scripts. A direct, unmarked hook
    /// invocation never discovers or reports to the user's running app.
    package static let markerVariable = "AGENTSTUDIO_NATIVE_HOOKS"
    /// The existing human ask policy. It is a separate human wait, never an
    /// extension of the short activity-reporting deadline.
    package static let humanAnswerWait: Duration = CLIPolicy.defaultAskTimeout
    /// Transport margin for the ask call, matching the pane ask CLI.
    package static let askTransportMargin: Duration = .seconds(2)
    /// Room for process start, wrapper shell and stdout after the ask returns.
    package static let claudePermissionWrapperMargin: Duration = .seconds(3)

    /// Claude's synchronous PermissionRequest handler timeout: the original
    /// short reporting limit, then the human wait, its transport margin and
    /// the wrapper margin. Claude kills the handler at this bound, which is
    /// the same silent no-decision outcome as any other failure.
    package static var claudePermissionHandlerTimeoutSeconds: Double {
        (CLIPolicy.hookCallLimit + humanAnswerWait + askTransportMargin + claudePermissionWrapperMargin)
            / .seconds(1)
    }

    package static func isEnabled(environment: [String: String]) -> Bool {
        environment[markerVariable] == "1"
    }
}

/// The copied environment one native call authenticates with. The session
/// claim comes from the decoded hook payload, never from inherited variables:
/// every other provider-session variable and explicit session token is
/// cleared so a nested or parent identity cannot be reused. Socket discovery,
/// pane credentials and debug fixtures pass through unchanged.
package enum ProviderNativeHookEnvironment {
    static let inheritedSessionVariables = [
        "CODEX_THREAD_ID", "CLAUDE_CODE_SESSION_ID", "CURSOR_CONVERSATION_ID", "ANTIGRAVITY_CONVERSATION_ID",
        "AGY_CONVERSATION_ID", "AGENTSTUDIO_AGENT_SESSION_ID", "AGENTSTUDIO_SESSION_TOKEN",
    ]

    static func claimVariable(provider: String) -> String? {
        switch provider {
        case IPCNativeSessionProvider.claudeCode: "CLAUDE_CODE_SESSION_ID"
        case IPCNativeSessionProvider.codex: "CODEX_THREAD_ID"
        case IPCNativeSessionProvider.agy: "ANTIGRAVITY_CONVERSATION_ID"
        default: nil
        }
    }

    package static func derive(environment: [String: String], provider: String, sessionId: String)
        -> [String: String]?
    {
        guard let variable = claimVariable(provider: provider),
            !sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        var copy = environment
        for name in inheritedSessionVariables { copy.removeValue(forKey: name) }
        copy[variable] = sessionId
        return copy
    }

    /// The Codex app-server control socket this hook process's Codex home
    /// implies, as upstream app-server-transport `transport/mod.rs` defines it:
    /// `<CODEX_HOME>/app-server-control/app-server-control.sock`, with the home
    /// defaulting to `~/.codex` when `CODEX_HOME` is unset or empty.
    ///
    /// It is a candidate only. The app prefers the observed native server
    /// `--listen` endpoint and verifies the socket peer is the observed provider
    /// process before any call. Nothing here scans, connects, starts a server
    /// or reads credentials. A relative or NUL-bearing home is malformed: it
    /// yields no candidate rather than a guess at a different home.
    package static func codexSocketCandidate(environment: [String: String], homeDirectory: String) -> String? {
        let home: String
        if let custom = environment["CODEX_HOME"], !custom.isEmpty {
            home = custom
        } else {
            home = (homeDirectory as NSString).appendingPathComponent(".codex")
        }
        guard home.hasPrefix("/"), !home.unicodeScalars.contains("\u{0}") else { return nil }
        return ((home as NSString).appendingPathComponent("app-server-control") as NSString)
            .appendingPathComponent("app-server-control.sock")
    }
}

/// The two compiled native methods behind one seam so hook behavior is proven
/// without a socket. The live value is the ordinary global client argument and
/// authentication resolver plus the compiled descriptors.
package struct ProviderNativeRequestTransport: Sendable {
    package let report:
        @Sendable (IPCNativeSessionEventParams, [String: String], CallDeadline) throws -> IPCNativeSessionEventResult
    package let ask: @Sendable (IPCNativeRequestAskParams, [String: String], CallDeadline) throws -> IPCPaneAskOutcome

    package init(
        report:
            @escaping @Sendable (IPCNativeSessionEventParams, [String: String], CallDeadline) throws ->
            IPCNativeSessionEventResult,
        ask: @escaping @Sendable (IPCNativeRequestAskParams, [String: String], CallDeadline) throws -> IPCPaneAskOutcome
    ) {
        self.report = report
        self.ask = ask
    }

    package static func live(
        sessionTokenCacheDirectory: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }
    ) -> Self {
        Self(
            report: { params, environment, deadline in
                let data = try call(
                    method: IPCNativeRequestMethodDescriptors.sessionEventMethodName, params: params,
                    illustrativeIdentifier: params.correlationId, environment: environment, deadline: deadline,
                    now: now(), sessionTokenCacheDirectory: sessionTokenCacheDirectory)
                return try JSONDecoder().decode(IPCNativeSessionEventResult.self, from: data)
            },
            ask: { params, environment, deadline in
                let data = try call(
                    method: IPCNativeRequestMethodDescriptors.requestAskMethodName, params: params,
                    illustrativeIdentifier: params.correlationId, environment: environment, deadline: deadline,
                    now: now(), sessionTokenCacheDirectory: sessionTokenCacheDirectory)
                return try JSONDecoder().decode(IPCPaneAskOutcome.self, from: data)
            })
    }

    // The parameter list mirrors the one compiled call: method, typed params,
    // copied environment, deadline and the global resolver's inputs.
    // swiftlint:disable:next function_parameter_count
    private static func call<Parameters: Encodable>(
        method: String, params: Parameters, illustrativeIdentifier: UUID, environment: [String: String],
        deadline: CallDeadline, now: Date, sessionTokenCacheDirectory: URL?
    ) throws -> Data {
        let global = try AgentStudioIPCClientArguments.parseGlobal(
            [method], environment: environment, now: now, sessionTokenCacheDirectory: sessionTokenCacheDirectory,
            standardInputProvider: { Data() })
        let descriptors = try IPCCompiledInvocationResolver().resolve(
            arguments: [method], authenticationMethod: global.configuration.authenticationMethod,
            inputs: .init(examples: .init(illustrativeIdentifier: illustrativeIdentifier)))
        guard let descriptor = descriptors.first(where: { $0.metadata.name == method }) else {
            throw ProviderHookFailure.methodUnavailable
        }
        let invocation = try IPCDescriptorInvocation(
            descriptor: descriptor, normalizedParameters: descriptor.normalizeParameters(JSONEncoder().encode(params)),
            presentation: .tooling)
        let client = AgentStudioIPCClient(
            configuration: global.configuration, descriptors: descriptors, deadline: deadline)
        switch try client.call(invocation) {
        case .success(let response): return response.normalizedResult.data
        case .remoteFailure(let failure): throw failure
        }
    }
}

/// Native reporting for one marked hook invocation, beside and independent of
/// the pane status path. Every outcome is silent apart from the private
/// diagnostic label; only a verified Claude PermissionRequest answer reaches
/// standard output.
package struct ProviderHookNativeRequests {
    package struct Props {
        package let environment: [String: String]
        package let transport: ProviderNativeRequestTransport
        package let identifierGenerator: () -> UUID
        package let diagnosticSink: (String) -> Void
        package let standardOutputSink: (String) -> Void
        /// The hook's original short deadline, shared with pane delivery.
        package let reportDeadline: CallDeadline
        package let wallNow: () -> Date
        /// Starts the separate human-answer deadline.
        package let askDeadline: (Duration) -> CallDeadline

        package init(
            environment: [String: String], transport: ProviderNativeRequestTransport,
            identifierGenerator: @escaping () -> UUID, diagnosticSink: @escaping (String) -> Void,
            standardOutputSink: @escaping (String) -> Void = { _ in }, reportDeadline: CallDeadline,
            wallNow: @escaping () -> Date = { Date() },
            askDeadline: @escaping (Duration) -> CallDeadline = { CallDeadline(limit: $0) }
        ) {
            self.environment = environment
            self.transport = transport
            self.identifierGenerator = identifierGenerator
            self.diagnosticSink = diagnosticSink
            self.standardOutputSink = standardOutputSink
            self.reportDeadline = reportDeadline
            self.wallNow = wallNow
            self.askDeadline = askDeadline
        }
    }

    let props: Props

    package init(props: Props) { self.props = props }

    static let claudeToolEvents: Set<ClaudeCodeHookEvent> = [
        .preToolUse, .permissionRequest, .postToolUse, .postToolUseFailure,
    ]
    static let codexToolEvents: Set<CodexHookEventName> = [.preToolUse, .permissionRequest, .postToolUse]

    /// Reports one fact within the original deadline. `nil` means nothing was
    /// acknowledged; it never implies a decision.
    @discardableResult
    func report(
        provider: IPCSessionProviderIdentity, event: IPCSessionEventIdentity, toolSignature: String?
    ) -> IPCNativeSessionEventDisposition? {
        guard props.reportDeadline.remainingBudget > .zero else {
            props.diagnosticSink(IPCAgentConnectionRefusalReason.deadlineExceeded.rawValue)
            return nil
        }
        guard
            let environment = ProviderNativeHookEnvironment.derive(
                environment: props.environment, provider: provider.identifier, sessionId: event.conversationId)
        else { return nil }
        let correlationId = props.identifierGenerator()
        let codexSocketPath =
            provider.identifier == IPCNativeSessionProvider.codex
            ? ProviderNativeHookEnvironment.codexSocketCandidate(
                environment: props.environment, homeDirectory: NSHomeDirectory())
            : nil
        let params = IPCNativeSessionEventParams(
            provider: provider, event: event, toolSignature: toolSignature, codexSocketPath: codexSocketPath,
            correlationId: correlationId)
        do {
            let result = try props.transport.report(params, environment, props.reportDeadline)
            guard result.correlationId == correlationId else {
                props.diagnosticSink(IPCAgentConnectionRefusalReason.undecodablePayload.rawValue)
                return nil
            }
            return result.disposition
        } catch {
            props.diagnosticSink(
                ProviderHookStatusReporting.reason(for: error, deadline: props.reportDeadline).rawValue)
            return nil
        }
    }

    // MARK: Claude Code

    /// Reports the native fact, then for a foreground PermissionRequest asks
    /// the app and prints only a verified decision.
    func runClaude(announcedEvent: String, input: Data, providerVersion: String) {
        guard let payload = try? JSONDecoder().decode(ClaudeCodeHookPayload.self, from: input),
            !payload.sessionId.isEmpty, payload.agentId?.isEmpty != false,
            let raw = ProviderHookRawPayload(data: input),
            case .projected(let projected) = ClaudeCodeHookProjection.project(
                payload: payload, providerVersion: providerVersion, correlationIdentifier: props.identifierGenerator(),
                freshOccurrenceIdentifier: props.identifierGenerator)
        else { return }
        let hookEvent = ClaudeCodeHookEvent(rawValue: payload.hookEventName)
        let signature = hookEvent.map(Self.claudeToolEvents.contains) == true ? raw.toolSignature : nil
        let disposition = report(provider: projected.provider, event: projected.event, toolSignature: signature)
        guard hookEvent == .permissionRequest, announcedEvent == payload.hookEventName, disposition == .accepted
        else { return }
        askClaudePermission(
            payload: payload, raw: raw, provider: projected.provider, toolSignature: signature)
    }

    private func askClaudePermission(
        payload: ClaudeCodeHookPayload, raw: ProviderHookRawPayload, provider: IPCSessionProviderIdentity,
        toolSignature: String?
    ) {
        guard let toolName = payload.toolName ?? raw.string("tool_name"), let toolInput = raw.toolInput,
            let plan = ClaudeNativePermissionPlan.make(toolName: toolName, toolInput: toolInput),
            let environment = ProviderNativeHookEnvironment.derive(
                environment: props.environment, provider: provider.identifier, sessionId: payload.sessionId)
        else { return }
        // `prompt_id` is Claude Code's own per-turn identity; an absent or empty
        // one stays absent rather than being inferred.
        let turnId = payload.promptId.flatMap { $0.isEmpty ? nil : $0 }
        let params = IPCNativeRequestAskParams(
            requestId: props.identifierGenerator(), provider: provider, conversationId: payload.sessionId,
            turnId: turnId, toolId: payload.toolUseId, toolSignature: toolSignature, toolName: toolName,
            body: plan.body,
            reason: plan.reason, form: plan.form,
            deadline: props.wallNow().addingTimeInterval(ProviderNativeHookPolicy.humanAnswerWait / .seconds(1)),
            correlationId: props.identifierGenerator())
        let deadline = props.askDeadline(
            ProviderNativeHookPolicy.humanAnswerWait + ProviderNativeHookPolicy.askTransportMargin)
        let outcome: IPCPaneAskOutcome
        do {
            outcome = try props.transport.ask(params, environment, deadline)
        } catch {
            props.diagnosticSink(ProviderHookStatusReporting.reason(for: error, deadline: deadline).rawValue)
            return
        }
        guard let output = plan.decisionOutput(for: outcome) else { return }
        props.standardOutputSink(output)
    }

    // MARK: Codex

    /// Codex replies through its native API, owned by the app, so its hooks
    /// only report and never print a decision.
    func runCodex(eventName: CodexHookEventName, input: Data) {
        guard let payload = try? JSONDecoder().decode(CodexHookPayload.self, from: input),
            !payload.sessionId.isEmpty, payload.agentId?.isEmpty != false,
            let projected = CodexHookProjection.project(
                eventName: eventName, payload: payload, freshOccurrenceIdentifier: props.identifierGenerator)
        else { return }
        let signature =
            Self.codexToolEvents.contains(eventName) ? ProviderHookRawPayload(data: input)?.toolSignature : nil
        report(provider: projected.provider, event: projected.event, toolSignature: signature)
    }

    // MARK: Agy

    /// Agy's reverse channel is not established: report only, never wait.
    func runAgy(eventName: AgyHookEventName, input: Data) {
        guard let payload = try? JSONDecoder().decode(AgyHookPayload.self, from: input),
            !payload.conversationId.isEmpty,
            let projected = AgyHookProjection.project(
                eventName: eventName, payload: payload, occurrenceId: props.identifierGenerator())
        else { return }
        report(provider: projected.provider, event: projected.event, toolSignature: nil)
    }
}

/// The hook document as JSON objects, read from the same bounded bytes the
/// typed decode used. The raw tool input stays on this stack for the reply.
struct ProviderHookRawPayload {
    let fields: [String: Any]

    init?(data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        fields = object
    }

    func string(_ key: String) -> String? { fields[key] as? String }

    var toolInput: Any? {
        guard let value = fields["tool_input"], !(value is NSNull) else { return nil }
        return value
    }

    var toolSignature: String? {
        toolInput.flatMap { try? IPCNativeToolSignature.signature(jsonObject: $0) }
    }
}
