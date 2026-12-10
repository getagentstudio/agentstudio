import Foundation

package enum AgentPackageProvider: String, CaseIterable, Sendable {
    case claude, codex, cursor, agy
}

package struct ProviderIntegrationLayout: Equatable, Sendable {
    package let provider: AgentPackageProvider
    package let home: URL
    package var directoryURL: URL { home.appending(path: "agentstudio") }
    package var scriptURL: URL { directoryURL.appending(path: "agentstudio-\(provider.rawValue)-hook.sh") }
    package var versionURL: URL { directoryURL.appending(path: "integration-version") }
    package var hookFileURL: URL { home.appending(path: provider == .claude ? "settings.json" : "hooks.json") }
}

package enum ProviderIntegrationVersion {
    package static func current(for provider: AgentPackageProvider) -> Int {
        switch provider {
        case .cursor: 3
        case .agy: 2
        case .codex: 2
        case .claude: 1
        }
    }
}

package enum ProviderHookScript {
    package static func body(provider: AgentPackageProvider, version: Int) -> String {
        if provider == .claude || provider == .codex || (provider == .cursor && version < 3) {
            return """
                #!/bin/sh
                # Agent Studio hook for \(provider.rawValue), integration version \(version). Installed by `agentstudio package install`.
                exec >/dev/null 2>&1
                [ -x "${AGENTSTUDIO_CLI:-}" ] || exit 0
                "$AGENTSTUDIO_CLI" hook \(provider.rawValue) "$1"
                exit 0

                """
        }
        let response: String
        switch provider {
        case .agy:
            response = #"""
                case "${1:-}" in
                    Stop) printf '{"decision":""}\n' ;;
                    PreToolUse) printf '{"decision":"allow"}\n' ;;
                    *) printf '{}\n' ;;
                esac
                """#
        case .cursor:
            response = #"printf '{}\n'"#
        case .claude, .codex:
            response = "exec >/dev/null 2>&1"
        }
        return """
            #!/bin/sh
            # Agent Studio hook for \(provider.rawValue), integration version \(version). Installed by `agentstudio package install`.
            \(response)
            [ -x "${AGENTSTUDIO_CLI:-}" ] || exit 0
            { "$AGENTSTUDIO_CLI" hook \(provider.rawValue) "${1:-}" >/dev/null 2>&1; } 2>/dev/null
            exit 0

            """
    }
}

extension ProviderIntegrationLayout {
    package static func resolve(target: AgentPackageTarget, environment: [String: String]) throws -> Self {
        let home: URL
        switch target.provider {
        case .claude:
            guard
                let resolved = ClaudeCodePackageCommand.resolvedConfigurationDirectory(
                    options: .init(configurationDirectoryPath: target.homePath), environment: environment)
            else { throw AgentPackageInstallationError.providerHomeUnavailable("Claude configuration directory") }
            home = resolved
        case .codex: home = CodexPackageInstaller.codexHome(explicitPath: target.homePath, environment: environment)
        case .cursor: home = CursorPackageInstaller.cursorHome(explicitPath: target.homePath)
        case .agy:
            let requested = target.homePath ?? environment["GEMINI_CONFIG_DIR"]
            home =
                requested.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".gemini/config")
        }
        return .init(provider: target.provider, home: home)
    }
}
