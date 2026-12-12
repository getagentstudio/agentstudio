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
        case .agy: 3
        case .codex: 3
        case .claude: 2
        }
    }
}

package enum ProviderHookScript {
    /// Installed native-reporting wrappers mark their invocation and fall back
    /// to the installed app's helper so an app-server outside any pane still
    /// reports. A pane or debug fixture's `AGENTSTUDIO_CLI` and socket win.
    static let nativeVersion: [AgentPackageProvider: Int] = [.claude: 2, .codex: 3, .agy: 3]
    static let installedCLIFallback = "/Applications/AgentStudio.app/Contents/Helpers/agentstudio"

    package static func body(provider: AgentPackageProvider, version: Int) -> String {
        let header =
            "# Agent Studio hook for \(provider.rawValue), integration version \(version). "
            + "Installed by `agentstudio package install`."
        if let nativeVersion = nativeVersion[provider], version >= nativeVersion,
            let native = nativeBody(provider: provider, header: header)
        {
            return native
        }
        if provider == .claude || provider == .codex || (provider == .cursor && version < 3) {
            return """
                #!/bin/sh
                \(header)
                exec >/dev/null 2>&1
                [ -x "${AGENTSTUDIO_CLI:-}" ] || exit 0
                "$AGENTSTUDIO_CLI" hook \(provider.rawValue) "$1"
                exit 0

                """
        }
        let response: String
        switch provider {
        case .agy:
            response = agyResponse
        case .cursor:
            response = #"printf '{}\n'"#
        case .claude, .codex:
            response = "exec >/dev/null 2>&1"
        }
        return """
            #!/bin/sh
            \(header)
            \(response)
            [ -x "${AGENTSTUDIO_CLI:-}" ] || exit 0
            { "$AGENTSTUDIO_CLI" hook \(provider.rawValue) "${1:-}" >/dev/null 2>&1; } 2>/dev/null
            exit 0

            """
    }

    private static let agyResponse = #"""
        case "${1:-}" in
            Stop) printf '{"decision":""}\n' ;;
            PreToolUse) printf '{"decision":"allow"}\n' ;;
            *) printf '{}\n' ;;
        esac
        """#

    private static func nativeBody(provider: AgentPackageProvider, header: String) -> String? {
        let marker = """
            AGENTSTUDIO_NATIVE_HOOKS=1
            export AGENTSTUDIO_NATIVE_HOOKS
            cli="${AGENTSTUDIO_CLI:-\(installedCLIFallback)}"
            """
        switch provider {
        case .claude:
            // Only PermissionRequest may reach Claude's stdout, and only with
            // the CLI's verified decision; a failed helper's partial output must not become a decision.
            return """
                #!/bin/sh
                \(header)
                exec 2>/dev/null
                \(marker)
                [ -x "$cli" ] || exit 0
                case "${1:-}" in
                    PermissionRequest)
                        if permission_reply=$("$cli" hook claude "$1"); then
                            [ -z "$permission_reply" ] || printf '%s\\n' "$permission_reply"
                        fi
                        ;;
                    *) "$cli" hook claude "${1:-}" >/dev/null ;;
                esac
                exit 0

                """
        case .codex:
            return """
                #!/bin/sh
                \(header)
                exec >/dev/null 2>&1
                \(marker)
                [ -x "$cli" ] || exit 0
                "$cli" hook codex "${1:-}"
                exit 0

                """
        case .agy:
            // Agy's response bytes are written first and unchanged; the CLI
            // only reports and its output never reaches Agy.
            return """
                #!/bin/sh
                \(header)
                \(agyResponse)
                \(marker)
                [ -x "$cli" ] || exit 0
                { "$cli" hook agy "${1:-}" >/dev/null 2>&1; } 2>/dev/null
                exit 0

                """
        case .cursor:
            // Cursor is not a native request provider.
            return nil
        }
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
