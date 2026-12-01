import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestSupport
import Foundation
import Testing

@testable import AgentStudio

@Suite("Explicit terminal launch admission")
struct ExplicitTerminalLaunchAdmissionTests {
    @Test("LaunchServices PATH finds preset and command executables in standard tool directories")
    func launchServicesPathFindsUserAndHomebrewTools() async throws {
        try await withToolRoot { root in
            let homeDirectory = root.appendingPathComponent("home", isDirectory: true)
            let systemRoot = root.appendingPathComponent("system", isDirectory: true)
            let presetTool = homeDirectory.appendingPathComponent(".local/bin/codex")
            let commandTool = systemRoot.appendingPathComponent("opt/homebrew/bin/agentstudio-test-command")
            try await withoutBlockingCooperativePool {
                for executable in [presetTool, commandTool] {
                    try FileManager.default.createDirectory(
                        at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try "#!/bin/sh\nexit 0\n".write(to: executable, atomically: false, encoding: .utf8)
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
                }
            }
            let environment = ExplicitTerminalLaunchAdmission.SearchEnvironment(
                inheritedPath: "/usr/bin:/bin:/usr/sbin:/sbin", homeDirectory: homeDirectory,
                systemRoot: systemRoot)
            let arguments = ["--flag", "literal value"]
            let launches: [(IPCPaneLaunchSpec, URL)] = [
                (.preset(agent: .codex, extraArgs: arguments), presetTool),
                (.command(executable: "agentstudio-test-command", args: arguments), commandTool),
            ]

            for (launch, executable) in launches {
                let request = IPCPaneStartParams(
                    placement: .newTab(workspaceId: UUIDv7.generate()), cwd: root.path,
                    launch: launch, correlationId: UUIDv7.generate())
                let admitted = try await ExplicitTerminalLaunchAdmission.resolve(
                    request, searchEnvironment: environment)
                #expect(admitted.argv == [executable.standardizedFileURL.path] + arguments)
            }
        }
    }

    @Test("Launch preserves an argument vector and rejects a missing working directory")
    func explicitTerminalLaunchUsesValidatedWorkingDirectoryAndExactArguments() async throws {
        let cwd = FileManager.default.temporaryDirectory
        let correlationId = UUIDv7.generate()
        let workspaceId = UUIDv7.generate()
        let launch = IPCPaneLaunchSpec.command(executable: "/bin/sh", args: ["-c", "printf '%s' '$working_directory'"])
        let request = IPCPaneStartParams(
            placement: .newTab(workspaceId: workspaceId), cwd: cwd.path,
            launch: launch, label: "Fixture", correlationId: correlationId)
        let admitted = try await ExplicitTerminalLaunchAdmission.resolve(request)
        #expect(admitted.cwd == cwd.standardizedFileURL)
        #expect(admitted.argv == ["/bin/sh", "-c", "printf '%s' '$working_directory'"])

        let missingDirectory = cwd.appendingPathComponent(UUIDv7.generate().uuidString).path
        let invalidRequest = IPCPaneStartParams(
            placement: .newTab(workspaceId: workspaceId), cwd: missingDirectory,
            launch: launch, correlationId: UUIDv7.generate())
        await #expect(throws: IPCActionFailureReason.invalidWorkingDirectory) {
            try await ExplicitTerminalLaunchAdmission.resolve(invalidRequest)
        }
    }

    private func withToolRoot(_ exercise: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("launch-path-\(UUIDv7.generate())")
        try await withoutBlockingCooperativePool {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        }
        do {
            try await exercise(root)
        } catch {
            try? await withoutBlockingCooperativePool { try FileManager.default.removeItem(at: root) }
            throw error
        }
        try await withoutBlockingCooperativePool { try FileManager.default.removeItem(at: root) }
    }
}
