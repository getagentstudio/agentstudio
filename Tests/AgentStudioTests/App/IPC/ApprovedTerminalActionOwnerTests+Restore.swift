import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation
import Testing

@testable import AgentStudio
@testable import AgentStudioCore
@testable import AgentStudioTerminal

extension ApprovedTerminalActionOwnerTests {
    @Test("Approved pane restore reports a tool that remains in the foreground")
    func approvedRestoreReturnsWhileToolIsHeld() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "approved-resume-\(UUIDv7.generate())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let tool = try HeldRestoreTool(root: root)
        let resolve: ColdResumePlanResolution = { _, plan, _ in tool.applying(to: plan) }

        try await withFixture(resolveColdResume: resolve) { fixture in
            let scrollback = await fixture.installRecoveryRuntime()
            let pane = fixture.store.paneAtom.createPane(launchDirectory: root, zmxSessionID: .generateUUIDv7())
            let tab = Tab(paneId: pane.id)
            fixture.store.appendTab(tab)
            fixture.store.setActiveTab(tab.id)
            try #require(await fixture.store.flushAsync() == .persisted)
            let paneIdentity = PaneId(existingUUID: pane.id)
            _ = try await scrollback.store(paneId: paneIdentity, capture: Data("saved restore nonce\n".utf8))
            let request = IPCPaneRestoreParams(
                workspaceId: fixture.workspaceId, paneIds: [pane.id], allowLiveDaemonStop: false,
                correlationId: UUIDv7.generate())
            let action = await fixture.actionControl.preparePaneRestore(request)
            try #require(action.targets.count == 1)
            let receipt = try await fixture.approve(
                targets: action.targets, correlationId: request.correlationId, beforeApproval: { _ in },
                execute: action.execute)

            let result = try fixture.decode(receipt, as: [IPCActionEntryOutcome].self)
            try #require(result == [.restored(paneId: pane.id, scrollbackReplayed: true, resumedTool: "agy")])
            let client = try #require(await fixture.renderer.attachClient(for: pane.id))
            let output = try await client.expectProviderInvocation()
            let child = try await tool.processIncarnation(in: output)
            fixture.zmx.retainJobControlChild(child)
            #expect(output.contains("saved restore nonce"))

            try await client.sendStartupProbe()
        }
    }
}

private struct HeldRestoreTool: Sendable {
    let root: URL
    let loginShell: URL
    private let pidPrefix = "held-resume-pid="

    init(root: URL) throws {
        self.root = root
        loginShell = root.appending(path: "login-shell")
        let shell = """
            #!/bin/sh
            if [ "$3" = -c ]; then exec /bin/sh -c "$4"; fi
            printf '%s\\n' '\(ResumeZmxProcessDriver.shellMarker)'
            exec /bin/sh -i
            """
        try Data(shell.utf8).write(to: loginShell)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: loginShell.path)
    }

    func applying(to plan: TerminalColdRestorePlan) -> TerminalColdRestorePlan {
        // The stdout fact carries the tool PID before the known provider
        // marker, so observing the marker always carries a complete identity.
        let command = """
            printf '\(pidPrefix)%s %s\\n' "$$" '\(ResumeZmxProcessDriver.providerMarker)'
            IFS= read -r release
            """
        return TerminalColdRestorePlan(
            zmxExecutable: plan.zmxExecutable, zmxDirectory: plan.zmxDirectory, sessionID: plan.sessionID,
            loginShell: loginShell, folderCandidates: plan.folderCandidates, notice: plan.notice,
            replayFile: plan.replayFile,
            resume: .detectedCommand(
                tool: .agy, argv: ["/bin/sh", "-c", command],
                cwd: root.path), attemptID: plan.attemptID)
    }

    @concurrent nonisolated func processIncarnation(in output: String) async throws -> ZmxProcessIncarnation {
        let provider = try #require(output.range(of: ResumeZmxProcessDriver.providerMarker))
        let witness = output[..<provider.lowerBound]
        // Terminal control bytes can immediately precede this record. Match
        // its literal delimiters independently of the terminal's framing.
        let prefix = try #require(
            witness.range(of: pidPrefix, options: .backwards),
            "Missing the resumed tool PID record in \(String(reflecting: output))")
        let operand = witness[prefix.upperBound...]
        let digits = operand.dropLast().utf8
        try #require(operand.last == " " && !digits.isEmpty && digits.allSatisfy { (48...57).contains($0) })
        let pid = try #require(Int32(operand.dropLast()))
        try #require(pid > 1)
        return try #require(ZmxSessionControl.currentIncarnation(forPID: pid), "The resumed tool exited before release")
    }
}
