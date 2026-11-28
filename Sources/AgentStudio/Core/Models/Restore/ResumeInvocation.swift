import Foundation

package enum ResumeProvider: Equatable, Sendable {
    case claudeCode, codex

    package init?(providerIdentifier: String) {
        switch providerIdentifier {
        case "claude-code": self = .claudeCode
        case "codex": self = .codex
        default: return nil
        }
    }

    package var displayName: String { self == .claudeCode ? "Claude Code" : "Codex" }
}

package struct ProviderSessionId: Equatable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) throws {
        guard UUID(uuidString: rawValue) != nil else { throw ProviderSessionIdError.invalidUUID }
        self.rawValue = rawValue
    }
}

package enum ProviderSessionIdError: Error { case invalidUUID }

package enum DetectedResumeTool: String, Codable, Sendable {
    case claude, codex, agy, cursor, ssh
}

/// The invocation that runs before the fresh login shell's interactive handoff.
package enum ResumeInvocation: Equatable, Sendable {
    case providerSession(provider: ResumeProvider, sessionId: ProviderSessionId, argv: [String])
    case detectedCommand(tool: DetectedResumeTool, argv: [String], cwd: String)
    case cliLaunch(label: String, argv: [String], cwd: String)

    package init(provider: ResumeProvider, sessionId: ProviderSessionId) {
        // Codex 0.163 defaults to a shared app-server daemon (daemon_auto_start on) running
        // the agent outside the pane, so --no-daemon keeps a bound session's resume pane-local.
        let argv =
            provider == .claudeCode
            ? ["claude", "--resume", sessionId.rawValue] : ["codex", "resume", "--no-daemon", sessionId.rawValue]
        self = .providerSession(provider: provider, sessionId: sessionId, argv: argv)
    }

    package var argv: [String] {
        switch self {
        case .providerSession(_, _, let argv), .detectedCommand(_, let argv, _), .cliLaunch(_, let argv, _): argv
        }
    }

    package var label: String {
        switch self {
        case .providerSession(let provider, _, _): provider.displayName
        case .detectedCommand(let tool, _, _): tool.rawValue
        case .cliLaunch(let label, _, _): label
        }
    }
}
