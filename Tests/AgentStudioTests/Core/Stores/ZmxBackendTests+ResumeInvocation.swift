import AgentStudioTestSupport
import Foundation
import Testing

@testable import AgentStudioCore
@testable import AgentStudioInfrastructure

extension ZmxBackendTests {
    @Test("the fixed resume is run by an interactive login shell before shell handoff")
    func resumeClauseUsesInteractiveLoginShell() throws {
        let invocation = ResumeInvocation(
            provider: .codex, sessionId: try ProviderSessionId(rawValue: UUIDv7.generate().uuidString))
        let plan = TerminalColdRestorePlan(
            zmxExecutable: URL(fileURLWithPath: "/unused/zmx"), zmxDirectory: URL(fileURLWithPath: "/unused/zmx-root"),
            sessionID: .generateUUIDv7(), loginShell: URL(fileURLWithPath: "/bin/zsh"),
            folderCandidates: [URL(fileURLWithPath: "/tmp/resume-proof")],
            notice: .init(linesByCandidateIndex: ["Restored after restart"]), replayFile: nil,
            resume: invocation, attemptID: .generate())
        let script = ZmxBackend.coldRestoreScript(for: plan)
        #expect(script.contains("exec '/bin/zsh' -i -l -c "))
        #expect(!script.contains("then :; else :; fi"))
        #expect(script.contains("--no-daemon"))
    }

    enum OutcomeScenario: Sendable, CaseIterable {
        case replayAndResume, missingReplayAndFailedResume, emptyReplayAndNoResume
    }

    @Test(
        "the real cold restore script publishes settled replay and resume outcomes", arguments: OutcomeScenario.allCases
    )
    func recordsActualRecoveryOutcome(_ scenario: OutcomeScenario) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "restore-outcome's-\(UUIDv7.generate())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let replay = root.appending(path: "saved.vt")
        let markerFile = root.appending(path: "outcome")
        let replayText = "saved-nonce\n"
        let invocation: ResumeInvocation?
        switch scenario {
        case .replayAndResume:
            try Data(replayText.utf8).write(to: replay)
            // The child itself detects premature publication. It earns the
            // label only if the marker is absent while it is still running.
            invocation = .detectedCommand(
                tool: .agy,
                argv: ["/bin/sh", "-c", "test ! -e \"$1\" && printf 'resume-ran\\n'", "fixture", markerFile.path],
                cwd: root.path)
        case .missingReplayAndFailedResume:
            invocation = .detectedCommand(tool: .agy, argv: ["/bin/sh", "-c", "exit 9"], cwd: root.path)
        case .emptyReplayAndNoResume:
            try Data().write(to: replay)
            invocation = nil
        }
        let plan = TerminalColdRestorePlan(
            zmxExecutable: root.appending(path: "unused"), zmxDirectory: root,
            sessionID: .generateUUIDv7(), loginShell: URL(fileURLWithPath: "/bin/sh"), folderCandidates: [root],
            notice: .init(linesByCandidateIndex: ["Restored after restart"]), replayFile: replay,
            resume: invocation, attemptID: .generate()
        ).recordingOutcome(at: markerFile)
        let shellInput = Pipe()
        defer { try? shellInput.fileHandleForReading.close() }
        try shellInput.fileHandleForWriting.write(contentsOf: Data("exit 0\n".utf8))
        try shellInput.fileHandleForWriting.close()
        let result = try await runProcessToExit(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", ZmxBackend.coldRestoreScript(for: plan), plan.attemptID.startupToken],
            environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TERM": "dumb"],
            standardInput: shellInput.fileHandleForReading)
        let stderr = String(bytes: result.standardError.prefix(2048), encoding: .utf8) ?? "non-UTF-8 stderr"
        try #require(result.terminationStatus == 0, Comment(rawValue: stderr))
        let marker = try String(contentsOf: markerFile, encoding: .utf8)
        #expect(!FileManager.default.fileExists(atPath: markerFile.path + ".tmp"))
        let attributes = try FileManager.default.attributesOfItem(atPath: markerFile.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        switch scenario {
        case .replayAndResume:
            #expect(marker == "replayed=1\nresumed=agy\n")
            let output = try #require(String(bytes: result.standardOutput, encoding: .utf8))
            let replayRange = try #require(output.range(of: replayText))
            let resumeRange = try #require(output.range(of: "resume-ran\n"))
            #expect(replayRange.upperBound < resumeRange.lowerBound)
        case .missingReplayAndFailedResume, .emptyReplayAndNoResume:
            #expect(marker == "replayed=0\nresumed=none\n")
        }
    }
}
