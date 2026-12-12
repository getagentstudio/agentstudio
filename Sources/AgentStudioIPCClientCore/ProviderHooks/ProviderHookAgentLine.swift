import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

/// Factual hook messages use the same ordered Agent Line as the friendly CLI.
package enum ProviderHookAgentLine {
    package struct Props: Sendable {
        let params: IPCSessionEventParams
        let environment: [String: String]
        let configuration: AgentStudioIPCClientConfiguration
        let deadline: CallDeadline
        let reportedAt: Date
    }

    static func prepare(_ props: Props, identifiers: @escaping @Sendable () -> UUID) throws -> PreparedPaneCLIWrite? {
        guard props.deadline.remainingBudget > .zero, props.configuration.authToken != nil,
            ProviderHookStatusReporting.paneClaim(environment: props.environment) != nil,
            !PaneSessionReportingPolicy.isBackgroundSession(environment: props.environment),
            ["claude-code", "codex", "agy"].contains(props.params.provider.identifier),
            let update = update(for: props.params.event)
        else { return nil }
        let line: IPCPaneAgentLineInput?
        switch update {
        case .set(let message): line = .init(summary: message, refs: [])
        case .clear: line = nil
        }
        let cli = AgentStudioIPCClientCommandLineRunner.Props(
            arguments: ["line"], environment: props.environment,
            executablePath: props.environment["AGENTSTUDIO_CLI"] ?? "", bundleExecutableURL: nil,
            standardInput: { Data() }, identifierGenerator: identifiers,
            standardOutputSink: { _ in }, standardErrorSink: { _ in }, now: { props.reportedAt })
        let runner = PaneCLICommandRunner(
            props: cli,
            global: .init(configuration: props.configuration, methodArguments: ["line"], consumesTokenInput: false),
            deadline: props.deadline, totalDeadline: props.deadline)
        return try runner.prepareSessionLine(
            line,
            writer: .init(provider: props.params.provider.identifier, conversationId: props.params.event.conversationId)
        )
    }

    enum Update: Sendable, Equatable {
        case set(String)
        case clear
    }

    static func update(for event: IPCSessionEventIdentity) -> Update? {
        switch event.name {
        case .turnStart: .set("Working on your request")
        case .toolActivity: .set(toolMessage(event.toolName))
        case .permission:
            .set(
                event.toolName == "AskUserQuestion"
                    ? "Waiting for your answer in the terminal" : "Waiting for approval in the terminal")
        case .question, .elicitation: .set("Waiting for your answer in the terminal")
        case .toolCompleted, .toolFailed, .elicitationResult: .set("Working")
        case .turnDone, .turnAbort, .turnFailed: .clear
        case .sessionStart, .sessionEnd, .subagentActivity: nil
        }
    }

    private static func toolMessage(_ name: String?) -> String {
        switch name {
        case "Read", "read_file", "view_file": "Reading files"
        case "Edit", "Write", "MultiEdit", "NotebookEdit", "apply_patch", "edit_file", "write_file": "Editing files"
        case "Grep", "Glob", "grep_search", "find_by_name", "list_dir", "codebase_search": "Searching files"
        case "Bash", "shell", "shell_command", "exec_command", "write_stdin", "run_command", "command_status":
            "Running a command"
        case "WebSearch", "WebFetch", "search_web", "read_url_content": "Researching"
        case "Agent", "Task": "Delegating work"
        default: "Using a tool"
        }
    }
}
