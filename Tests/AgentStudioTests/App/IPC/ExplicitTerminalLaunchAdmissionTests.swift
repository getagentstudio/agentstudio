import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation
import Testing

@testable import AgentStudio

@Suite("Explicit terminal launch admission")
struct ExplicitTerminalLaunchAdmissionTests {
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
}
