import AgentStudioIPCTransport
import AgentStudioPrimitives
import Darwin
import Foundation

/// Loads the canonical publication for this CLI's app channel. Explicitly
/// supplied metadata is handled separately by endpoint discovery.
enum IPCClientDefaultRuntimeMetadata {
    static func read(environment: [String: String]) throws -> Data {
        let dataRoot = AgentStudioDataPathPolicy.rootDirectory(
            environment: environment, releaseChannel: releaseChannel(executableURL: Bundle.main.executableURL),
            isDebugBuild: AgentStudioDataPathPolicy.isDebugBuild,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        let ipcDirectory = AgentStudioDataPathPolicy.ipcDirectory(rootDirectory: dataRoot)
        let metadataURL = AgentStudioDataPathPolicy.ipcRuntimeMetadataURL(ipcDirectory: ipcDirectory)
        return try readOwnedMetadata(
            dataRoot: dataRoot, directoryName: ipcDirectory.lastPathComponent,
            metadataName: metadataURL.lastPathComponent)
    }

    static func releaseChannel(executableURL: URL?) -> AgentStudioDataPathPolicy.ReleaseChannel {
        let bundle = applicationBundle(containingHelper: executableURL) ?? Bundle.main
        let channel = bundle.object(forInfoDictionaryKey: AgentStudioDataPathPolicy.releaseChannelInfoKey) as? String
        return .init(infoValue: channel)
    }

    private static func applicationBundle(containingHelper executableURL: URL?) -> Bundle? {
        guard let helperDirectory = executableURL?.resolvingSymlinksInPath().deletingLastPathComponent(),
            helperDirectory.lastPathComponent == "Helpers"
        else { return nil }
        let contentsDirectory = helperDirectory.deletingLastPathComponent()
        let application = contentsDirectory.deletingLastPathComponent()
        guard contentsDirectory.lastPathComponent == "Contents", application.pathExtension == "app" else { return nil }
        return Bundle(url: application)
    }

    private static func readOwnedMetadata(dataRoot: URL, directoryName: String, metadataName: String) throws -> Data {
        let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let rootDescriptor = open(dataRoot.path, directoryFlags)
        guard rootDescriptor >= 0 else { throw endpointUnavailable }
        defer { close(rootDescriptor) }
        guard isOwned(rootDescriptor, kind: S_IFDIR, disallowedPermissions: 0o022) else { throw endpointUnavailable }

        let directoryDescriptor = openat(rootDescriptor, directoryName, directoryFlags, 0)
        guard directoryDescriptor >= 0 else { throw endpointUnavailable }
        defer { close(directoryDescriptor) }
        guard isOwned(directoryDescriptor, kind: S_IFDIR, disallowedPermissions: 0o077) else {
            throw endpointUnavailable
        }

        let descriptor = openat(directoryDescriptor, metadataName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0)
        guard descriptor >= 0 else { throw endpointUnavailable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let limit = IPCFramePolicy.maximumRequestFrameBytes
        guard isOwned(descriptor, kind: S_IFREG, disallowedPermissions: 0o077),
            let bytes = try? file.read(upToCount: limit + 1), bytes.count <= limit
        else { throw endpointUnavailable }
        return bytes
    }

    private static func isOwned(_ descriptor: Int32, kind: mode_t, disallowedPermissions: mode_t) -> Bool {
        var status = stat()
        return fstat(descriptor, &status) == 0 && status.st_uid == getuid()
            && status.st_mode & S_IFMT == kind && status.st_mode & disallowedPermissions == 0
    }

    private static var endpointUnavailable: AgentStudioIPCClientError { .init(reason: .socketNotFound) }
}
