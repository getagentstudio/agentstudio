import AgentStudioIPCTransport
import Foundation

/// The two provider-package subcommands of the bundled CLI.
///
/// They are parsed apart from the descriptor surface because neither is an IPC
/// method: `hook` is the provider's entry point into the projection, and
/// `package` edits files on disk. Both are keyed by provider so a new provider
/// is one more case, not a second command shape.
package enum AgentPackageSubcommand: Equatable, Sendable {
    case hook(provider: String, eventName: String)
    case install(provider: String, providerHomePath: String?)

    package static func parse(_ arguments: [String]) -> Self? {
        switch arguments.first {
        case "hook":
            guard arguments.count == 3 else { return nil }
            return .hook(provider: arguments[1], eventName: arguments[2])
        case "package":
            guard case .install(let installation) = AgentPackageGrammar.parse(Array(arguments.dropFirst())) else {
                return nil
            }
            switch installation {
            case .claude: return nil
            case .codex(let path): return .install(provider: "codex", providerHomePath: path)
            case .cursor(let path): return .install(provider: "cursor", providerHomePath: path)
            case .agy(let path): return .install(provider: "agy", providerHomePath: path)
            }
        default:
            return nil
        }
    }
}

/// Runs a parsed provider-package subcommand.
package struct AgentPackageCommandRunner: Sendable {
    package struct Props: Sendable {
        package let environment: [String: String]
        package let executableURL: URL?
        package let standardInput: @Sendable () throws -> Data
        package let correlationIdProvider: @Sendable () -> UUID
        package let exampleIdentifierProvider: @Sendable () -> UUID
        package let standardOutputSink: @Sendable (String) -> Void
        package let standardErrorSink: @Sendable (String) -> Void
        package let deadline: CallDeadline?

        package init(
            environment: [String: String],
            executableURL: URL?,
            standardInput: @escaping @Sendable () throws -> Data,
            correlationIdProvider: @escaping @Sendable () -> UUID,
            exampleIdentifierProvider: @escaping @Sendable () -> UUID,
            standardOutputSink: @escaping @Sendable (String) -> Void,
            standardErrorSink: @escaping @Sendable (String) -> Void,
            deadline: CallDeadline? = nil
        ) {
            self.environment = environment
            self.executableURL = executableURL
            self.standardInput = standardInput
            self.correlationIdProvider = correlationIdProvider
            self.exampleIdentifierProvider = exampleIdentifierProvider
            self.standardOutputSink = standardOutputSink
            self.standardErrorSink = standardErrorSink
            self.deadline = deadline
        }
    }

    package static func run(_ subcommand: AgentPackageSubcommand, props: Props) -> Int32 {
        switch subcommand {
        case .hook(let provider, let eventName):
            return runHook(provider: provider, eventName: eventName, props: props)
        case .install(let provider, let providerHomePath):
            return runInstaller(provider: provider, providerHomePath: providerHomePath, props: props)
        }
    }

    /// A hook never fails the provider: an unknown provider is one line on
    /// standard error and a zero exit, exactly like an unreadable payload.
    private static func runHook(provider: String, eventName: String, props: Props) -> Int32 {
        switch provider {
        case AgyHookProjection.providerIdentifier:
            return ProviderHookInvocation.runAgyHook(
                .init(
                    eventName: eventName, environment: props.environment, standardInput: props.standardInput,
                    correlationIdProvider: props.correlationIdProvider,
                    delivery: .liveIPC(exampleIdentifierProvider: props.exampleIdentifierProvider),
                    standardErrorSink: props.standardErrorSink, deadline: props.deadline))
        case CursorPackageInstaller.providerIdentifier:
            return ProviderHookInvocation.runCursorHook(
                .init(
                    eventName: eventName, environment: props.environment, standardInput: props.standardInput,
                    correlationIdProvider: props.correlationIdProvider,
                    delivery: .liveIPC(exampleIdentifierProvider: props.exampleIdentifierProvider),
                    standardErrorSink: props.standardErrorSink, deadline: props.deadline))
        case CodexPackageInstaller.providerIdentifier:
            return ProviderHookInvocation.runCodexHook(
                ProviderHookInvocation.Props(
                    eventName: eventName,
                    environment: props.environment,
                    standardInput: props.standardInput,
                    correlationIdProvider: props.correlationIdProvider,
                    delivery: .liveIPC(
                        exampleIdentifierProvider: props.exampleIdentifierProvider),
                    standardErrorSink: props.standardErrorSink,
                    deadline: props.deadline
                )
            )
        default:
            props.standardErrorSink("agentstudio hook: unknown provider \(provider)")
            return 0
        }
    }

    private static func runInstaller(
        provider: String,
        providerHomePath: String?,
        props: Props
    ) -> Int32 {
        guard let packageProvider = AgentPackageProvider(rawValue: provider), packageProvider != .claude
        else {
            props.standardErrorSink("agentstudio package: unknown provider \(provider)")
            return 1
        }
        do {
            let locator = try AgentPackageResourceLocator.resolve(
                executableURL: props.executableURL, environment: props.environment)
            if packageProvider == .agy {
                let layout = try ProviderIntegrationLayout.resolve(
                    target: .init(provider: .agy, homePath: providerHomePath), environment: props.environment)
                try ProviderIntegrationInstaller.install(.init(layout: layout, locator: locator))
                    .forEach(props.standardOutputSink)
                return 0
            }
            if packageProvider == .cursor {
                let installerProps = CursorPackageInstaller.Props(
                    cursorHome: CursorPackageInstaller.cursorHome(explicitPath: providerHomePath), locator: locator)
                let lines = try CursorPackageInstaller.install(installerProps)
                lines.forEach(props.standardOutputSink)
                return 0
            }
            guard
                let location = CLIOrderingStoreLocation.resolve(
                    environment: props.environment, socketPath: props.environment["AGENTSTUDIO_IPC_SOCKET"])
            else {
                props.standardErrorSink("run this from an Agent Studio pane")
                return 1
            }
            let installerProps = CodexPackageInstaller.Props(
                codexHome: CodexPackageInstaller.codexHome(
                    explicitPath: providerHomePath, environment: props.environment),
                locator: locator,
                ipcDirectory: location.url.deletingLastPathComponent()
            )
            let lines = try CodexPackageInstaller.install(installerProps)
            lines.forEach(props.standardOutputSink)
            return 0
        } catch {
            props.standardErrorSink("agentstudio package \(provider): \(error)")
            return 1
        }
    }
}
