import AgentStudioTestHarness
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
        case replayAndResume, missingReplayAndMissingExecutable, emptyReplayAndNoResume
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
            invocation = .detectedCommand(
                tool: .agy,
                argv: ["/bin/sh", "-c", "printf 'resume-ran\\n'"],
                cwd: root.path)
        case .missingReplayAndMissingExecutable:
            invocation = .detectedCommand(tool: .agy, argv: [root.appending(path: "missing-agy").path], cwd: root.path)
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
        case .missingReplayAndMissingExecutable, .emptyReplayAndNoResume:
            #expect(marker == "replayed=0\nresumed=none\n")
        }
    }

    @Test("The handoff publishes its outcome while the resumed command is held open")
    func recordsRecoveryBeforeResumedCommandExits() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "restore-held-\(UUIDv7.generate())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appending(path: "outcome")
        let loginShell = root.appending(path: "login-shell")
        try writeResumeFixture(
            """
            #!/bin/sh
            PATH="$RESUME_FIXTURE_BIN:$PATH"
            export PATH
            if [ "$3" = -c ]; then exec /bin/sh -c "$4"; fi
            exit 0
            """, to: loginShell)
        try writeResumeFixture(
            """
            #!/bin/sh
            printf 'resumed command ready\\n'
            IFS= read -r release
            [ "$release" = release ] || exit 1
            printf '%s\\n' "$release" > resume-release
            """, to: root.appending(path: "agy"))
        let plan = TerminalColdRestorePlan(
            zmxExecutable: root.appending(path: "unused"), zmxDirectory: root,
            sessionID: .generateUUIDv7(), loginShell: loginShell, folderCandidates: [root],
            notice: .init(linesByCandidateIndex: ["Restored after restart"]), replayFile: nil,
            resume: .detectedCommand(tool: .agy, argv: ["agy"], cwd: root.path), attemptID: .generate()
        ).recordingOutcome(at: marker)

        try await withHeldResumeProcess(plan, root: root) { process in
            #expect(process.isRunning)
            let witnessed = try String(contentsOf: marker, encoding: .utf8)
            #expect(witnessed == "replayed=0\nresumed=agy\n")
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "resume-release").path))
        }
        #expect(try String(contentsOf: root.appending(path: "resume-release"), encoding: .utf8) == "release\n")
    }

    private func writeResumeFixture(_ source: String, to file: URL) throws {
        try Data(source.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }

    private func withHeldResumeProcess(
        _ plan: TerminalColdRestorePlan, root: URL, check: (Process) throws -> Void
    ) async throws {
        let input = Pipe()
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", ZmxBackend.coldRestoreScript(for: plan), plan.attemptID.startupToken]
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": root.path, "RESUME_FIXTURE_BIN": root.path, "TERM": "dumb",
        ]
        process.standardInput = input
        process.standardOutput = output

        let (readiness, sink) = AsyncStream.makeStream(of: Data.self)
        let reader = output.fileHandleForReading
        reader.readabilityHandler = { handle in
            let bytes = handle.availableData
            if bytes.isEmpty { sink.finish() } else { sink.yield(bytes) }
        }
        defer {
            reader.readabilityHandler = nil
            sink.finish()
            try? reader.close()
            try? input.fileHandleForReading.close()
            try? output.fileHandleForWriting.close()
        }
        let completion = Task {
            defer { sink.finish() }
            return try await awaitProcessExit(process)
        }
        let marker = "resumed command ready\n"
        var observed = Data()
        var reachedHeldCommand = false
        do {
            for await bytes in readiness {
                observed.append(bytes)
                if String(bytes: observed, encoding: .utf8)?.contains(marker) == true {
                    reachedHeldCommand = true
                    break
                }
            }
            try #require(reachedHeldCommand, "The login shell exited before launching the held command")
            try check(process)
            try input.fileHandleForWriting.write(contentsOf: Data("release\n".utf8))
            try input.fileHandleForWriting.close()
            #expect(try await completion.value == 0)
        } catch {
            try? input.fileHandleForWriting.close()
            _ = try? await completion.value
            throw error
        }
    }
}
