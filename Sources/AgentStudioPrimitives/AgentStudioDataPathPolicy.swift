import Foundation

/// The app and bundled CLI select the same data root and IPC metadata location.
package enum AgentStudioDataPathPolicy {
    package static let dataDirectoryEnvironmentKey = "AGENTSTUDIO_DATA_DIR"
    package static let releaseChannelInfoKey = "AgentStudioReleaseChannel"

    package enum ReleaseChannel: String {
        case stable
        case beta

        package init(infoValue: String?) {
            self = infoValue.flatMap(Self.init(rawValue:)) ?? .stable
        }
    }

    package static var isDebugBuild: Bool {
        #if DEBUG
            true
        #else
            false
        #endif
    }

    package static func rootDirectory(
        environment: [String: String], releaseChannel: ReleaseChannel, isDebugBuild: Bool, homeDirectory: URL
    ) -> URL {
        if let override = environment[dataDirectoryEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty
        {
            return expandPath(override, homeDirectory: homeDirectory).standardized
        }
        let baseName = isDebugBuild ? ".agentstudio-db" : releaseDirectoryName(releaseChannel)
        // Directory hints keep this normalization lexical even if the root is absent.
        return homeDirectory.appending(path: baseName, directoryHint: .isDirectory).standardized
    }

    package static func ipcDirectory(rootDirectory: URL) -> URL {
        rootDirectory.appending(path: "ipc", directoryHint: .isDirectory)
    }

    package static func ipcRuntimeMetadataURL(ipcDirectory: URL) -> URL {
        ipcDirectory.appending(path: "runtime.json", directoryHint: .notDirectory)
    }

    private static func releaseDirectoryName(_ releaseChannel: ReleaseChannel) -> String {
        switch releaseChannel {
        case .stable: ".agentstudio"
        case .beta: ".agent-studio-b"
        }
    }

    private static func expandPath(_ rawPath: String, homeDirectory: URL) -> URL {
        if rawPath == "~" { return homeDirectory }
        if rawPath.hasPrefix("~/") {
            return homeDirectory.appending(path: String(rawPath.dropFirst(2)), directoryHint: .isDirectory)
        }
        return URL(filePath: rawPath, directoryHint: .isDirectory)
    }
}
