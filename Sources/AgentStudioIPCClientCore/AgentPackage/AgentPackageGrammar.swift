import Foundation

package struct ClaudeCodePackageOptions: Equatable, Sendable {
    package let configurationDirectoryPath: String?

    package init(configurationDirectoryPath: String? = nil) {
        self.configurationDirectoryPath = configurationDirectoryPath
    }
}

package enum AgentPackageInstallation: Equatable, Sendable {
    case claude(ClaudeCodePackageOptions)
    case codex(providerHomePath: String?)
    case cursor(providerHomePath: String?)
    case agy(providerHomePath: String?)
}

package enum AgentPackageInvocation: Equatable, Sendable {
    case help
    case usageError(String)
    case install(AgentPackageInstallation)
    case snippet(AgentPackageTarget)
    case status(AgentPackageStatusRequest)
    case uninstall(AgentPackageTarget)
}

/// Pure package syntax; provider reads and writes begin only after parsing.
package enum AgentPackageGrammar {
    package static let usage = """
        Usage: agentstudio package install claude [--config-dir PATH]
               agentstudio package install codex [--codex-home PATH | --provider-home PATH]
               agentstudio package install cursor [--provider-home PATH | --codex-home PATH]
               agentstudio package install agy [--provider-home PATH]
               agentstudio package snippet claude|codex|cursor|agy [OPTIONS]
               agentstudio package status [claude|codex|cursor|agy] [--json] [OPTIONS]
               agentstudio package uninstall claude|codex|cursor|agy [OPTIONS]
        Installs Agent Studio's hooks and skill for one provider. Without a path it uses the provider's default home.
        """

    package static let rootHelpLine =
        "  agentstudio package install|snippet|status|uninstall claude|codex|cursor|agy [OPTIONS]  (provider hooks and skill; see agentstudio package --help)"

    private static func status(_ arguments: [String]) -> AgentPackageInvocation {
        guard arguments.filter({ $0 == "--json" }).count <= 1 else { return .usageError("--json given more than once") }
        let rest = arguments.filter { $0 != "--json" }
        let json = arguments.contains("--json")
        if rest.isEmpty { return .status(.init(selection: .all, json: json)) }
        switch parse(["install"] + rest) {
        case .install(let installation): return .status(.init(selection: .provider(installation.target), json: json))
        case .usageError(let reason): return .usageError(reason)
        case .help: return .help
        case .snippet, .status, .uninstall: return .usageError("invalid status target")
        }
    }

    package static func parse(_ arguments: [String]) -> AgentPackageInvocation {
        if arguments.contains("--help") { return .help }
        guard let subcommand = arguments.first else { return .usageError("missing subcommand") }
        if subcommand == "status" { return status(Array(arguments.dropFirst())) }
        guard ["install", "snippet", "uninstall"].contains(subcommand) else {
            return .usageError("unknown subcommand \(subcommand)")
        }
        guard arguments.count > 1 else { return .usageError("missing provider") }
        let provider = arguments[1]
        let acceptedOptions: [String]
        switch provider {
        case "claude":
            acceptedOptions = ["--config-dir"]
        case "agy": acceptedOptions = ["--provider-home"]
        case "codex", "cursor": acceptedOptions = ["--codex-home", "--provider-home"]
        default: return .usageError("unknown provider \(provider)")
        }
        var values: [String: String] = [:]
        var index = 2
        while index < arguments.count {
            let option = arguments[index]
            guard option.hasPrefix("--") else { return .usageError("unexpected argument \(option)") }
            guard acceptedOptions.contains(option) else {
                return .usageError("unknown option \(option) for \(provider)")
            }
            guard index + 1 < arguments.count, !arguments[index + 1].isEmpty,
                !arguments[index + 1].hasPrefix("--")
            else { return .usageError("missing value for \(option)") }
            guard values[option] == nil else { return .usageError("\(option) given more than once") }
            if provider != "claude", !values.isEmpty {
                return .usageError("use one of --codex-home or --provider-home")
            }
            values[option] = arguments[index + 1]
            index += 2
        }
        let installation: AgentPackageInstallation
        switch provider {
        case "claude":
            installation = .claude(
                .init(configurationDirectoryPath: values["--config-dir"])
            )
        case "codex": installation = .codex(providerHomePath: values["--codex-home"] ?? values["--provider-home"])
        case "agy": installation = .agy(providerHomePath: values["--provider-home"])
        default: installation = .cursor(providerHomePath: values["--provider-home"] ?? values["--codex-home"])
        }
        switch subcommand {
        case "snippet": return .snippet(installation.target)
        case "uninstall": return .uninstall(installation.target)
        default: return .install(installation)
        }
    }
}

package struct AgentPackageTarget: Equatable, Sendable {
    package let provider: AgentPackageProvider
    package let homePath: String?

    package init(provider: AgentPackageProvider, homePath: String?) {
        self.provider = provider
        self.homePath = homePath
    }
}

extension AgentPackageInstallation {
    package var target: AgentPackageTarget {
        switch self {
        case .claude(let options): .init(provider: .claude, homePath: options.configurationDirectoryPath)
        case .codex(let path): .init(provider: .codex, homePath: path)
        case .cursor(let path): .init(provider: .cursor, homePath: path)
        case .agy(let path): .init(provider: .agy, homePath: path)
        }
    }
}
