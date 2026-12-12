import AgentStudioCLIStore
import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

/// The whole descriptor CLI except the process entry point.
///
/// `main.swift` is a shell that binds this to the real process: real argv, the
/// real environment, real stdio and `exit`. Keeping dispatch here is what lets a
/// test drive the exact path the shipped binary runs without spawning it. That
/// matters beyond convenience: a test that waits on a CLI subprocess blocks a
/// cooperative thread, and the in-process IPC server needs that same pool to
/// answer the request, so on a small machine the two starve each other.
package struct AgentStudioIPCClientCommandLineRunner: Sendable {
    package struct Props: Sendable {
        package let arguments: [String]
        package let environment: [String: String]
        package let executablePath: String
        package let bundleExecutableURL: URL?
        package let standardInput: @Sendable () -> Data
        package let identifierGenerator: @Sendable () -> UUID
        package let standardOutputSink: @Sendable (String) -> Void
        package let standardErrorSink: @Sendable (String) -> Void
        package let now: @Sendable () -> Date
        package let standardInputFileDescriptor: Int32
        package let deadlineTiming: (any CallDeadlineTiming)?
        package let sessionTokenCacheDirectory: URL?
        package let uninstallPackage: (@Sendable (AgentPackageTarget) -> Int32)?
        package let packageStatus: (@Sendable (AgentPackageStatusRequest) -> Int32)?
        package let packageSnippet: (@Sendable (AgentPackageTarget) throws -> String)?
        package let installPackage: (@Sendable (AgentPackageInstallation) -> Int32)?

        package init(
            arguments: [String],
            environment: [String: String],
            executablePath: String,
            bundleExecutableURL: URL?,
            standardInput: @escaping @Sendable () -> Data,
            identifierGenerator: @escaping @Sendable () -> UUID,
            standardOutputSink: @escaping @Sendable (String) -> Void,
            standardErrorSink: @escaping @Sendable (String) -> Void,
            now: @escaping @Sendable () -> Date = { Date() },
            standardInputFileDescriptor: Int32 = FileHandle.standardInput.fileDescriptor,
            deadlineTiming: (any CallDeadlineTiming)? = nil,
            sessionTokenCacheDirectory: URL? = nil,
            installPackage: (@Sendable (AgentPackageInstallation) -> Int32)? = nil,
            packageSnippet: (@Sendable (AgentPackageTarget) throws -> String)? = nil,
            packageStatus: (@Sendable (AgentPackageStatusRequest) -> Int32)? = nil,
            uninstallPackage: (@Sendable (AgentPackageTarget) -> Int32)? = nil
        ) {
            self.arguments = arguments
            self.environment = environment
            self.executablePath = executablePath
            self.bundleExecutableURL = bundleExecutableURL
            self.standardInput = standardInput
            self.identifierGenerator = identifierGenerator
            self.standardOutputSink = standardOutputSink
            self.standardErrorSink = standardErrorSink
            self.now = now
            self.standardInputFileDescriptor = standardInputFileDescriptor
            self.deadlineTiming = deadlineTiming
            self.sessionTokenCacheDirectory = sessionTokenCacheDirectory
            self.uninstallPackage = uninstallPackage
            self.packageStatus = packageStatus
            self.packageSnippet = packageSnippet
            self.installPackage = installPackage
        }
    }

    /// - Returns: the exit code the process should end with.
    package static func run(props: Props) -> Int32 {
        let hookDeadline: CallDeadline?
        if props.arguments.first == "hook" {
            let ingressLimit: Duration
            if case .hook(let provider, let eventName)? = AgentPackageSubcommand.parse(props.arguments),
                provider == CodexHookProjection.providerIdentifier,
                let codexEvent = CodexHookEventName(rawValue: eventName)
            {
                ingressLimit = ProviderHookDelivery.codexCallLimit(for: codexEvent)
            } else if props.arguments.dropFirst().first == AgyHookProjection.providerIdentifier {
                ingressLimit = CLIPolicy.asyncLifecycleHookLimit
            } else {
                ingressLimit = CLIPolicy.hookCallLimit
            }
            if let timing = props.deadlineTiming {
                hookDeadline = CallDeadline(limit: ingressLimit, timing: timing)
            } else {
                hookDeadline = CallDeadline(limit: ingressLimit)
            }
        } else {
            hookDeadline = nil
        }
        return Self(props: props, hookDeadline: hookDeadline).dispatchCommandLine()
    }

    private let props: Props
    private let hookDeadline: CallDeadline?

    private func makeDeadline(limit: Duration, startedAt: ContinuousClock.Instant) -> CallDeadline {
        if let timing = props.deadlineTiming { return CallDeadline(limit: limit, startedAt: startedAt, timing: timing) }
        return CallDeadline(limit: limit, startedAt: startedAt)
    }

    private func dispatchCommandLine() -> Int32 {
        let startedAt = props.deadlineTiming?.now() ?? ContinuousClock.now
        let wallStartedAt = props.now()
        var endpointCameFromDebugEscrow = false
        do {
            let readInput = props.standardInput
            if let code = providerCommandExit(readInput: readInput) {
                return code
            }
            let resolver = IPCCompiledInvocationResolver()
            if let help = try resolver.localHelp(arguments: props.arguments) {
                props.standardOutputSink(help)
                return 0
            }
            let global = try AgentStudioIPCClientArguments.parseGlobal(
                props.arguments, environment: props.environment, now: wallStartedAt,
                sessionTokenCacheDirectory: props.sessionTokenCacheDirectory,
                standardInputProvider: readInput
            )
            endpointCameFromDebugEscrow = global.endpointCameFromDebugEscrow
            let paneCall = try global.methodArguments.first.flatMap { name -> (intent: PaneCLIIntent, paneId: UUID?)? in
                guard PaneCLIVerb(rawValue: name) != nil else { return nil }
                return try PaneCLIIntent.parseTargeted(global.methodArguments, now: wallStartedAt)
            }
            let limit = paneCall?.intent.callLimit ?? CLIPolicy.ordinaryCallLimit
            let deadline = makeDeadline(limit: limit, startedAt: startedAt)
            if DrawerBrowseCLI.isInvocation(global.methodArguments) {
                return try DrawerBrowseCLIRunner(props: props, global: global, deadline: deadline).run()
            }
            if let (intent, paneId) = paneCall {
                let networkDeadline: CallDeadline
                if case .notify = intent {
                    networkDeadline = makeDeadline(limit: limit - CLIPolicy.noticeQueueReserve, startedAt: startedAt)
                } else {
                    networkDeadline = deadline
                }
                try PaneCLICommandRunner(
                    props: props, global: global, deadline: networkDeadline, totalDeadline: deadline,
                    explicitPaneId: paneId
                ).run(intent)
                return 0
            }
            let examples = IPCBuiltInMethodExampleContext(illustrativeIdentifier: props.identifierGenerator())
            let inputs = IPCBuiltInMethodCatalogInputs(examples: examples)
            if try writeExplicitDiscovery(
                global: global, resolver: resolver, inputs: inputs, readInput: readInput, deadline: deadline)
            {
                return 0
            }
            let invocation: IPCDescriptorInvocation
            let descriptors = try resolver.resolve(
                arguments: global.methodArguments, authenticationMethod: global.configuration.authenticationMethod,
                inputs: inputs)
            if global.methodArguments.first == "command.execute" {
                guard let descriptor = descriptors.first(where: { $0.metadata.name == "command.execute" }) else {
                    throw IPCMethodDescriptorRepresentationLookupError.missingMethod("command.execute")
                }
                invocation = try IPCCommandCLIInvocationParser.parse(
                    global: global, descriptor: descriptor, readInput: readInput,
                    correlationIDGenerator: props.identifierGenerator)
            } else {
                invocation = try AgentStudioIPCClientArguments.parseMethod(
                    global, descriptors: descriptors, correlationIDGenerator: props.identifierGenerator,
                    standardInputProvider: readInput
                ).descriptorInvocation
            }
            let methodDeadline = makeDeadline(
                limit: try CLIPolicy.descriptorCallLimit(invocation), startedAt: startedAt)
            let offlineHandler = PaneNotificationOfflineHandler(
                environment: props.environment, now: props.now,
                migrationLockWaitBudget: { methodDeadline.remainingBudget })
            try deliver(
                invocation: invocation,
                client: makeClient(
                    configuration: global.configuration, descriptors: descriptors, deadline: methodDeadline),
                offlineHandler: offlineHandler
            )
            return 0
        } catch {
            return exitCode(forFailure: error, endpointCameFromDebugEscrow: endpointCameFromDebugEscrow)
        }
    }

    private func writeExplicitDiscovery(
        global: IPCClientGlobalArguments, resolver: IPCCompiledInvocationResolver,
        inputs: IPCBuiltInMethodCatalogInputs, readInput: () -> Data, deadline: CallDeadline
    ) throws -> Bool {
        guard
            global.methodArguments.first == "system.capabilities"
                || global.methodArguments == ["help", "--live"]
                || global.methodArguments.first == "command.list"
        else { return false }
        let authentication =
            try global.configuration.authenticationMethod.map {
                try resolver.resolve(arguments: [$0], authenticationMethod: nil, inputs: inputs)
            } ?? []
        let discoveryClient = makeClient(
            configuration: global.configuration, descriptors: authentication, deadline: deadline)
        if global.methodArguments.first == "system.capabilities" {
            try validateCapabilitiesParameters(global: global, readInput: readInput)
            try write(discoveryClient.discoverCatalogBytes())
        } else if global.methodArguments == ["help", "--live"] {
            try writeLiveHelp(discoveryClient: discoveryClient)
        } else {
            let schema = try IPCEmptyParams.ipcSchema()
            let arguments = Array(global.methodArguments.dropFirst())
            _ = try schema.normalize(
                IPCDescriptorInvocationParser.toolingParameterData(
                    arguments: arguments, schema: schema,
                    standardInput: arguments.first == "--stdin" ? readInput() : nil))
            try write(discoveryClient.discoverCommandBytes())
        }
        return true
    }

    private func validateCapabilitiesParameters(
        global: IPCClientGlobalArguments, readInput: () -> Data
    ) throws {
        let arguments = Array(global.methodArguments.dropFirst())
        let input = arguments.first == "--stdin" ? readInput() : nil
        let schema = try IPCEmptyParams.ipcSchema()
        _ = try schema.normalize(
            IPCDescriptorInvocationParser.toolingParameterData(
                arguments: arguments, schema: schema, standardInput: input))
    }

    private func writeLiveHelp(discoveryClient: AgentStudioIPCClient) throws {
        let resultBytes = try discoveryClient.discoverCommandBytes()
        let metadata = try JSONDecoder().decode(IPCLiveCommandHelp.self, from: resultBytes)
        props.standardOutputSink(IPCDescriptorCLIHelp.liveCommands(metadata.commands))
    }

    /// Sends one parsed invocation and writes whatever the app answers. A
    /// subscription streams; anything else is one call whose unreachable case is
    /// the offline queue.
    private func deliver(
        invocation: IPCDescriptorInvocation,
        client: AgentStudioIPCClient,
        offlineHandler: PaneNotificationOfflineHandler
    ) throws {
        guard invocation.descriptor.metadata.responseDelivery != .subscription else {
            try client.stream(invocation) { frame in
                switch frame {
                case .initialResponse(let response): try write(response.normalizedResult.data)
                case .notification(let notification): props.standardOutputSink(notification)
                case .remoteFailure(let failure):
                    throw CLIExit.structured(CLIErrorPresentation(remoteFailure: failure))
                }
            }
            return
        }
        let result: IPCDescriptorClientCallResult
        do {
            result = try client.call(invocation)
        } catch let unreachable as IPCDescriptorClientFailure where unreachable.permitsOfflineQueue {
            try queueWhileOffline(
                invocation: invocation, handler: offlineHandler,
                requestLine: { try client.requestFrame(invocation) }, unreachable: unreachable
            )
            return
        }
        switch result {
        case .success(let response):
            var mintedUncachedGrant = false
            if let verb = IPCControlCLIVerb(rawValue: invocation.descriptor.metadata.name) {
                mintedUncachedGrant = try verb.cacheGrant(
                    from: response.normalizedResult.data, for: invocation, in: client.configuration.sessionTokenCache,
                    now: props.now())
            }
            if invocation.descriptor.metadata.name == "command.execute" {
                let request = try JSONDecoder().decode(
                    IPCRawCommandExecutionRequest.self, from: invocation.normalizedParameters.data)
                let result = try JSONDecoder().decode(
                    IPCCommandExecutionResult.self, from: response.normalizedResult.data)
                guard result.commandId == request.commandId, result.correlationId == request.correlationId else {
                    throw CLIExit.rejected
                }
            }
            if let handoff = response.grantHandoff {
                if let cache = client.configuration.sessionTokenCache {
                    cache.store(handoff.token, expiresAt: handoff.expiresAt, now: props.now())
                } else {
                    mintedUncachedGrant = true
                }
            }
            if mintedUncachedGrant {
                props.standardErrorSink(
                    "Timed grant minted but not cached (no caller session ID). Set AGENTSTUDIO_AGENT_SESSION_ID, pass --session-id, or pipe grantedSessionToken via --token-stdin."
                )
            }
            if case .model(let presentation) = invocation.presentation, !presentation.showsDetail {
                props.standardOutputSink(presentation.successReply)
            } else {
                try write(response.cliResult())
            }
        case .remoteFailure(let failure):
            throw modelFailureExit(failure, invocation: invocation)
        }
    }

    /// A refused model call answers in the same one-line register it asked in.
    /// Tooling callers and `--detail` keep the structured envelope.
    private func modelFailureExit(
        _ failure: IPCDescriptorRemoteFailure,
        invocation: IPCDescriptorInvocation
    ) -> CLIExit {
        guard case .model(let presentation) = invocation.presentation,
            !presentation.showsDetail,
            let reply = IPCModelInvocationFailureReply.line(forDocumentedReason: failure.documentedReason)
        else {
            return .structured(CLIErrorPresentation(remoteFailure: failure))
        }
        return .modelReply(reply)
    }

    private func queueWhileOffline(
        invocation: IPCDescriptorInvocation,
        handler: PaneNotificationOfflineHandler,
        requestLine: () throws -> String,
        unreachable: IPCDescriptorClientFailure
    ) throws {
        switch try handler.handleUnreachableApp(invocation: invocation, requestLine: requestLine) {
        case .queued(let reply):
            props.standardOutputSink(reply)
        case .notQueued:
            throw unreachable
        }
    }

    private func makeClient(
        configuration: AgentStudioIPCClientConfiguration, descriptors: [IPCAnyMethodDescriptor], deadline: CallDeadline
    )
        -> AgentStudioIPCClient
    {
        let cleanup = CLIStoreCleanupHandler(
            environment: props.environment, now: props.now, migrationLockWaitBudget: { deadline.remainingBudget })
        return AgentStudioIPCClient(
            configuration: configuration, descriptors: descriptors, deadline: deadline,
            onApprovalPending: { pending in
                let workspace = pending.workspaceId?.uuidString ?? "all workspaces"
                props.standardErrorSink(
                    "Awaiting approval \(pending.requestId.uuidString) for \(workspace) (\(pending.timeoutSeconds)s, correlation \(pending.correlationId.uuidString))."
                )
            },
            onCallCompletion: { cleanup.handle(readThrough: $0) })
    }

    /// Package grammar returns before provider entry; hooks retain their routing.
    private func providerCommandExit(
        readInput: @escaping @Sendable () -> Data
    ) -> Int32? {
        if props.arguments.first == "package" {
            switch AgentPackageGrammar.parse(Array(props.arguments.dropFirst())) {
            case .help:
                props.standardOutputSink(AgentPackageGrammar.usage)
                return 0
            case .usageError(let reason):
                props.standardErrorSink("agentstudio package: \(reason)\n\(AgentPackageGrammar.usage)")
                return 64
            case .uninstall(let target):
                if let uninstallPackage = props.uninstallPackage { return uninstallPackage(target) }
                do {
                    let lines = try ProviderIntegrationUninstaller.uninstall(
                        layout: .resolve(target: target, environment: props.environment))
                    for line in lines { props.standardOutputSink(line) }
                    return 0
                } catch {
                    props.standardErrorSink("agentstudio package uninstall: \(error)")
                    return 1
                }
            case .status(let request):
                if let packageStatus = props.packageStatus { return packageStatus(request) }
                return AgentPackageStatusCommand.run(
                    request: request, environment: props.environment,
                    output: props.standardOutputSink, error: props.standardErrorSink)
            case .snippet(let target):
                do {
                    let snippet: String
                    if let packageSnippet = props.packageSnippet {
                        snippet = try packageSnippet(target)
                    } else {
                        snippet = try ProviderExpectedEntries.snippet(
                            layout: .resolve(target: target, environment: props.environment))
                    }
                    props.standardOutputSink(snippet.hasSuffix("\n") ? String(snippet.dropLast()) : snippet)
                    return 0
                } catch {
                    props.standardErrorSink("agentstudio package snippet: \(error)")
                    return 1
                }
            case .install(let installation):
                let installPackage = props.installPackage ?? { performPackageInstallation($0, readInput: readInput) }
                return installPackage(installation)
            }
        }
        let isHook: Bool = props.arguments.first == "hook"
        let readHookInput: @Sendable () throws -> Data = {
            if let hookDeadline {
                return try hookDeadline.readInputToEnd(
                    fileDescriptor: props.standardInputFileDescriptor,
                    maximumBytes: IPCFramePolicy.maximumRequestFrameBytes)
            }
            return readInput()
        }
        let providerDiagnostics: @Sendable (String) -> Void
        if isHook {
            providerDiagnostics = { [environment = props.environment] label in
                CLIDiagnostics.recordHook(label, environment: environment)
            }
        } else {
            providerDiagnostics = props.standardErrorSink
        }
        // Only a verified native PermissionRequest decision reaches stdout; the
        // human-answer deadline is separate from the short hook deadline.
        let deadlineTiming = props.deadlineTiming
        if let code = ClaudeCodeProviderRouter.exitCode(
            arguments: props.arguments, environment: props.environment,
            standardInput: readHookInput,
            identifierGenerator: props.identifierGenerator,
            diagnosticSink: providerDiagnostics,
            deadline: hookDeadline,
            standardOutputSink: props.standardOutputSink,
            nativeTransport: .live(sessionTokenCacheDirectory: props.sessionTokenCacheDirectory, now: props.now),
            askDeadline: { limit in
                deadlineTiming.map { CallDeadline(limit: limit, timing: $0) } ?? CallDeadline(limit: limit)
            }
        ) {
            return code
        }
        guard let subcommand = AgentPackageSubcommand.parse(props.arguments) else { return nil }
        return AgentPackageCommandRunner.run(
            subcommand, props: agentPackageProps(readInput: readInput))
    }

    private func performPackageInstallation(
        _ installation: AgentPackageInstallation, readInput: @escaping @Sendable () -> Data
    ) -> Int32 {
        switch installation {
        case .claude(let options):
            return ClaudeCodePackageCommand.handle(
                .init(
                    options: options, environment: props.environment,
                    executableURL: URL(fileURLWithPath: props.executablePath).resolvingSymlinksInPath(),
                    noticeSink: props.standardOutputSink, errorSink: props.standardErrorSink))
        case .codex(let path):
            return AgentPackageCommandRunner.run(
                .install(provider: "codex", providerHomePath: path), props: agentPackageProps(readInput: readInput))
        case .cursor(let path):
            return AgentPackageCommandRunner.run(
                .install(provider: "cursor", providerHomePath: path), props: agentPackageProps(readInput: readInput))
        case .agy(let path):
            return AgentPackageCommandRunner.run(
                .install(provider: "agy", providerHomePath: path), props: agentPackageProps(readInput: readInput))
        }
    }

    private func agentPackageProps(
        readInput: @escaping @Sendable () -> Data
    ) -> AgentPackageCommandRunner.Props {
        let isHook: Bool = props.arguments.first == "hook"
        let packageDiagnostics: @Sendable (String) -> Void
        if isHook {
            packageDiagnostics = { [environment = props.environment] label in
                CLIDiagnostics.recordHook(label, environment: environment)
            }
        } else {
            packageDiagnostics = props.standardErrorSink
        }
        let packageInput: @Sendable () throws -> Data = {
            if let hookDeadline {
                return try hookDeadline.readInputToEnd(
                    fileDescriptor: props.standardInputFileDescriptor,
                    maximumBytes: IPCFramePolicy.maximumRequestFrameBytes)
            }
            return readInput()
        }
        let packageProps = AgentPackageCommandRunner.Props(
            environment: props.environment,
            executableURL: props.bundleExecutableURL,
            standardInput: packageInput,
            correlationIdProvider: props.identifierGenerator,
            exampleIdentifierProvider: props.identifierGenerator,
            standardOutputSink: props.standardOutputSink,
            standardErrorSink: packageDiagnostics,
            deadline: hookDeadline
        )
        return packageProps
    }

    private func exitCode(forFailure error: Error, endpointCameFromDebugEscrow: Bool) -> Int32 {
        switch error {
        case let failure as CLIStoreFailure:
            props.standardErrorSink(
                "Agent Studio could not durably queue this notification: \(String(describing: failure))")
        case let failure as IPCDescriptorInvocationError:
            writeStructuredError(CLIErrorPresentation(invocationFailure: failure))
        case let correction as IPCSchemaValidationError:
            writeStructuredError(CLIErrorPresentation(schemaCorrection: correction))
        case let failure as IPCDescriptorRemoteFailure:
            writeStructuredError(CLIErrorPresentation(remoteFailure: failure))
        case let failure as AgentStudioIPCClientError where failure.reason == .invalidArguments:
            writeStructuredError(.localInvalidArguments)
        case let failure as AgentStudioIPCClientError where failure.reason == .debugAppNotRunning:
            props.standardErrorSink("Debug app not running; start it with the debug launcher.")
        case let failure as IPCDescriptorClientFailure
        where endpointCameFromDebugEscrow && failure.disposition == .endpointUnavailableBeforeSubmission:
            // The escrow named this socket; nothing answering there means the
            // debug app that wrote the file is gone.
            props.standardErrorSink("Debug app not running; start it with the debug launcher.")
        case let failure as PaneCLICommandFailure:
            props.standardErrorSink(failure.description)
        case let failure as IPCDescriptorClientFailure where failure.disposition == .deliveryUncertain:
            props.standardErrorSink("outcomeUnknown")
        case let failure as IPCDescriptorClientFailure where failure.disposition == .notSubmitted:
            props.standardErrorSink("notSent(\(String(describing: failure.reason)))")
        case is IPCDescriptorClientFailure:
            writeUnavailableError()
        case let error as CLIExit:
            switch error {
            case .structured(let presentation): writeStructuredError(presentation)
            case .modelReply(let reply): props.standardErrorSink(reply)
            case .message(let message): props.standardErrorSink(message)
            case .rejected: writeUnavailableError()
            }
        default:
            writeUnavailableError()
        }
        return 1
    }

    private func writeUnavailableError() {
        props.standardErrorSink("Agent Studio request rejected or unavailable.")
    }

    private func write(_ data: Data) throws {
        guard let output = String(data: data, encoding: .utf8) else { throw CLIExit.rejected }
        props.standardOutputSink(output)
    }

    private func writeStructuredError(_ error: CLIErrorPresentation) {
        guard let encoded = try? JSONEncoder().encode(error),
            let output = String(data: encoded, encoding: .utf8)
        else {
            props.standardErrorSink("Agent Studio request rejected or unavailable.")
            return
        }
        props.standardErrorSink(output)
    }
}

private enum CLIExit: Error {
    case rejected
    case message(String)
    case structured(CLIErrorPresentation)
    case modelReply(String)
}

private struct CLIErrorPresentation: Codable {
    let reason: String
    let fieldPath: String?
    let expected: String?
    let catalogMethod: String?
    let requiredScope: IPCPermissionScope?
    /// The method or command a pane agent was refused, for the agent outcomes.
    var refusedName: String?
    var commandId: String?
    var closestMatches: [String]?

    init(remoteFailure: IPCDescriptorRemoteFailure) {
        if let correction = remoteFailure.commandCorrection {
            catalogMethod = nil
            requiredScope = nil
            switch correction {
            case .invalidArguments(let path, let expectation):
                reason = "invalidArguments"
                fieldPath = path
                expected = expectation
            case .unknownCommand(let identifier, let matches):
                reason = "unknownCommand"
                fieldPath = nil
                expected = nil
                commandId = identifier
                closestMatches = matches
            }
            return
        }
        refusedName = remoteFailure.agentRefusal?.name
        if let agentRefusal = remoteFailure.agentRefusal {
            reason = agentRefusal.reason.rawValue
            fieldPath = nil
            expected = nil
            catalogMethod = nil
            requiredScope = nil
            return
        }
        if let requiredScope = remoteFailure.requiredScope {
            reason = "missingGrant"
            fieldPath = "$.authorization"
            expected = nil
            catalogMethod = nil
            self.requiredScope = requiredScope
            return
        }
        if let correction = remoteFailure.correction {
            reason = "invalidParams"
            fieldPath = correction.fieldPath
            expected = correction.expected
            catalogMethod = nil
            requiredScope = nil
            return
        }
        if remoteFailure.documentedReason == nil, remoteFailure.code == Self.methodNotFoundCode {
            // The running app predates this CLI: say so, not a bare rejection.
            reason = "unknownMethod"
            fieldPath = "$.method"
            expected = "a method the running Agent Studio supports; the app is older than this command"
            catalogMethod = "system.capabilities"
            requiredScope = nil
            return
        }
        reason = remoteFailure.documentedReason ?? "requestRejected"
        fieldPath = Self.knownFieldPath(for: reason)
        expected = nil
        catalogMethod = nil
        requiredScope = nil
    }

    /// JSON-RPC "method not found": the server has no such method.
    private static let methodNotFoundCode = -32_601

    init(invocationFailure: IPCDescriptorInvocationError) {
        if invocationFailure.reason == .unknownMethod {
            reason = "unknownMethod"
            fieldPath = "$.method"
            expected = invocationFailure.expected
            catalogMethod = nil
        } else {
            reason = "invalidParams"
            fieldPath = invocationFailure.fieldPath
            expected = invocationFailure.expected
            catalogMethod = nil
        }
        requiredScope = nil
    }

    init(schemaCorrection: IPCSchemaValidationError) {
        reason = "invalidParams"
        fieldPath = schemaCorrection.fieldPath
        expected = schemaCorrection.expected
        catalogMethod = nil
        requiredScope = nil
    }

    static let localInvalidArguments = Self(
        reason: "invalidParams", fieldPath: "$", expected: "valid CLI arguments",
        catalogMethod: nil, requiredScope: nil
    )

    private init(
        reason: String, fieldPath: String?, expected: String?, catalogMethod: String?,
        requiredScope: IPCPermissionScope?
    ) {
        self.reason = reason
        self.fieldPath = fieldPath
        self.expected = expected
        self.catalogMethod = catalogMethod
        self.requiredScope = requiredScope
    }

    private static func knownFieldPath(for reason: String) -> String? {
        switch reason {
        case "stateUnavailable", "unknownCommand", "unsupportedCommand": "$.commandId"
        case "missingGrant": "$.authorization"
        default: nil
        }
    }

    private static func safeFieldPath(_ fieldPath: String?) -> String? {
        guard let fieldPath,
            ["$.arguments.kind", "$.authorization", "$.commandId", "$.compatibility"].contains(fieldPath)
        else {
            return nil
        }
        return fieldPath
    }
}
