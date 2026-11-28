import AgentStudioPrimitives
import Foundation

/// Shared root for all app-owned on-disk state.
///
/// Default behavior:
/// - release builds use `~/.agentstudio`
/// - debug builds use `~/.agentstudio-db`
/// - `AGENTSTUDIO_DATA_DIR` overrides both when set
package enum AppDataPaths {
    package static let dataDirectoryEnvironmentKey = AgentStudioDataPathPolicy.dataDirectoryEnvironmentKey
    package static let traceProofTokenEnvironmentKey = "AGENTSTUDIO_TRACE_PROOF_TOKEN"

    package typealias ReleaseChannel = AgentStudioDataPathPolicy.ReleaseChannel

    package static var isDebugBuild: Bool { AgentStudioDataPathPolicy.isDebugBuild }

    package static func allowsDebugHarnessEnvironmentOverrides(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isDebugBuild: Bool = Self.isDebugBuild
    ) -> Bool {
        guard isDebugBuild else { return false }
        return
            !(environment[traceProofTokenEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty ?? true)
    }

    package static func rootDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        releaseChannel: ReleaseChannel = .current,
        isDebugBuild: Bool = Self.isDebugBuild,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        AgentStudioDataPathPolicy.rootDirectory(
            environment: environment, releaseChannel: releaseChannel, isDebugBuild: isDebugBuild,
            homeDirectory: homeDirectory)
    }

    package static func globalPreferencesURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        releaseChannel: ReleaseChannel = .current,
        isDebugBuild: Bool = Self.isDebugBuild,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        rootDirectory(
            environment: environment, releaseChannel: releaseChannel, isDebugBuild: isDebugBuild,
            homeDirectory: homeDirectory
        )
        .appending(path: "preferences.global.json", directoryHint: .notDirectory)
        .standardized
    }

    package static func coreSQLiteURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isDebugBuild: Bool = Self.isDebugBuild,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        rootDirectory(environment: environment, isDebugBuild: isDebugBuild, homeDirectory: homeDirectory)
            .appending(path: "core.sqlite", directoryHint: .notDirectory)
            .standardized
    }

    package static func localSQLiteURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isDebugBuild: Bool = Self.isDebugBuild,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        rootDirectory(environment: environment, isDebugBuild: isDebugBuild, homeDirectory: homeDirectory)
            .appending(path: "local.sqlite", directoryHint: .notDirectory)
            .standardized
    }

    package static func zmxDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        releaseChannel: ReleaseChannel = .current,
        isDebugBuild: Bool = Self.isDebugBuild,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        rootDirectory(
            environment: environment, releaseChannel: releaseChannel, isDebugBuild: isDebugBuild,
            homeDirectory: homeDirectory
        )
        .appending(path: "z", directoryHint: .isDirectory)
        .standardized
    }

    package static func surfaceCheckpointURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        releaseChannel: ReleaseChannel = .current,
        isDebugBuild: Bool = Self.isDebugBuild,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        rootDirectory(
            environment: environment, releaseChannel: releaseChannel, isDebugBuild: isDebugBuild,
            homeDirectory: homeDirectory
        )
        .appending(path: "surface-checkpoint.json", directoryHint: .notDirectory)
        .standardized
    }

    package static func displayPath(
        for url: URL, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let homePath = homeDirectory.path
        let standardizedPath = url.standardized.path
        guard standardizedPath.hasPrefix(homePath) else {
            return standardizedPath
        }

        let suffix = standardizedPath.dropFirst(homePath.count)
        if suffix.isEmpty {
            return "~"
        }
        return "~\(suffix)"
    }

    package static func scrollbackDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        releaseChannel: ReleaseChannel = .current,
        isDebugBuild: Bool = Self.isDebugBuild,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        rootDirectory(
            environment: environment, releaseChannel: releaseChannel, isDebugBuild: isDebugBuild,
            homeDirectory: homeDirectory
        )
        .appending(path: "scrollback", directoryHint: .isDirectory)
        .standardized
    }

}

extension AgentStudioDataPathPolicy.ReleaseChannel {
    package static var current: Self {
        Self(
            infoValue: Bundle.main.object(forInfoDictionaryKey: AgentStudioDataPathPolicy.releaseChannelInfoKey)
                as? String)
    }
}
