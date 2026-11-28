import AgentStudioPrimitives
import AgentStudioProgrammaticControl
import Foundation
import Testing

@testable import AgentStudioIPCClientCore

@Suite("Default IPC runtime metadata")
struct IPCClientDefaultRuntimeMetadataTests {
    @Test("A pane-less CLI reads the app's default metadata after explicit sources and escrow")
    func endpointPrecedence() throws {
        let fixture = try RuntimeMetadataFixture()
        defer { fixture.cleanup() }
        try fixture.writeMetadata(socket: "/tmp/default.sock", to: fixture.defaultMetadataURL)
        let explicitMetadataURL = fixture.dataRoot.appending(path: "explicit.json")
        try fixture.writeMetadata(socket: "/tmp/metadata.sock", to: explicitMetadataURL)
        let escrowURL = fixture.dataRoot.appending(path: "debug-escrow.json")
        let escrow = IPCDebugCredentialEscrowDocument(
            runtimeId: UUIDv7.generate(), socketPath: "/tmp/escrow.sock", token: "fixture-token")
        try JSONEncoder().encode(escrow).write(to: escrowURL)

        var environment = ["AGENTSTUDIO_DATA_DIR": fixture.dataRoot.path]
        var endpoint = try parse(environment: environment)
        #expect(endpoint.configuration.socketPath == "/tmp/default.sock")
        #expect(endpoint.configuration.authToken == nil)
        #expect(!endpoint.endpointCameFromDebugEscrow)

        environment[IPCDebugCredentialEscrowDocument.environmentVariableName] = escrowURL.path
        endpoint = try parse(environment: environment)
        #expect(endpoint.configuration.socketPath == "/tmp/escrow.sock")
        #expect(endpoint.endpointCameFromDebugEscrow)

        let explicitMetadata = ["--metadata", explicitMetadataURL.path]
        endpoint = try parse(explicitMetadata, environment: environment)
        #expect(endpoint.configuration.socketPath == "/tmp/metadata.sock")
        #expect(!endpoint.endpointCameFromDebugEscrow)

        environment["AGENTSTUDIO_IPC_SOCKET"] = "/tmp/env.sock"
        #expect(try parse(explicitMetadata, environment: environment).configuration.socketPath == "/tmp/env.sock")
        let explicitSocket = ["--socket", "/tmp/explicit.sock"] + explicitMetadata
        #expect(try parse(explicitSocket, environment: environment).configuration.socketPath == "/tmp/explicit.sock")
    }

    @Test("Implicit discovery refuses a readable-by-others metadata file and symlink")
    func implicitMetadataMustBePrivatePublication() throws {
        let fixture = try RuntimeMetadataFixture()
        defer { fixture.cleanup() }
        let environment = ["AGENTSTUDIO_DATA_DIR": fixture.dataRoot.path]
        let missing = #expect(throws: AgentStudioIPCClientError.self) { try parse(environment: environment) }
        #expect(missing?.reason == .socketNotFound)

        let targetURL = fixture.dataRoot.appending(path: "metadata-target.json")
        try fixture.writeMetadata(socket: "/tmp/target.sock", to: targetURL)
        try fixture.writeMetadata(socket: "/tmp/public.sock", to: fixture.defaultMetadataURL, permissions: 0o644)
        let insecure = #expect(throws: AgentStudioIPCClientError.self) { try parse(environment: environment) }
        #expect(insecure?.reason == .socketNotFound)

        try FileManager.default.removeItem(at: fixture.defaultMetadataURL)
        try FileManager.default.createSymbolicLink(at: fixture.defaultMetadataURL, withDestinationURL: targetURL)
        let symlink = #expect(throws: AgentStudioIPCClientError.self) { try parse(environment: environment) }
        #expect(symlink?.reason == .socketNotFound)
        #expect(
            try parse(["--metadata", targetURL.path], environment: environment).configuration.socketPath
                == "/tmp/target.sock")
    }

    @Test("A beta helper launched through a symlink discovers the owning app's release channel")
    func helperChannelFollowsContainingApplication() throws {
        let fixture = try RuntimeMetadataFixture()
        defer { fixture.cleanup() }
        let contents = fixture.dataRoot.appending(path: "AgentStudio Beta.app/Contents", directoryHint: .isDirectory)
        let helpers = contents.appending(path: "Helpers", directoryHint: .isDirectory)
        let helper = helpers.appending(path: "agentstudio")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let properties = [
            "CFBundleIdentifier": "com.agentstudio.fixture.\(UUIDv7.generate().uuidString)",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "AgentStudio", "AgentStudioReleaseChannel": "beta",
        ]
        try PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        try Data().write(to: helper)
        let executableLink = fixture.dataRoot.appending(path: "agentstudio")
        try FileManager.default.createSymbolicLink(at: executableLink, withDestinationURL: helper)

        #expect(IPCClientDefaultRuntimeMetadata.releaseChannel(executableURL: executableLink) == .beta)
    }

    private func parse(_ options: [String] = [], environment: [String: String]) throws -> IPCClientGlobalArguments {
        try AgentStudioIPCClientArguments.parseGlobal(
            options + ["workspace.list"], environment: environment, standardInputProvider: { Data() })
    }
}

private struct RuntimeMetadataFixture {
    let dataRoot: URL
    let defaultMetadataURL: URL

    init() throws {
        dataRoot = FileManager.default.temporaryDirectory.appending(
            path: "ipc-default-metadata-\(UUIDv7.generate().uuidString)", directoryHint: .isDirectory)
        let ipcDirectory = dataRoot.appending(path: "ipc", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: ipcDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        defaultMetadataURL = ipcDirectory.appending(path: "runtime.json")
    }

    func writeMetadata(socket: String, to url: URL, permissions: Int = 0o600) throws {
        let value = ["socketPath": socket, "protocol": IPCProtocolCatalogCompatibility.current.wireProtocolIdentifier]
        try JSONEncoder().encode(value).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: dataRoot)
    }
}
