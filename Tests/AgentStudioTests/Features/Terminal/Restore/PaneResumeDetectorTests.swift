import AgentStudioCore
import AgentStudioInfrastructure
import Foundation
import Synchronization
import Testing

@testable import AgentStudioTerminal

@Suite("Bounded terminal resume detection")
struct PaneResumeDetectorTests {
    struct Launch: Sendable {
        let path: String
        let argv: [String]
        let tool: DetectedResumeTool
        let expected: [String]
    }

    @Test(
        "Only allowlisted argv replays through the known login shell",
        arguments: [
            Launch(path: "/bin/claude", argv: ["claude"], tool: .claude, expected: ["claude"]),
            Launch(path: "/bin/codex", argv: ["codex"], tool: .codex, expected: ["codex", "--no-daemon"]),
            Launch(path: "/bin/agy", argv: ["agy"], tool: .agy, expected: ["agy"]),
            Launch(
                path: "/bin/agy", argv: ["agy", "--resume", "agy.Run_01-2"], tool: .agy,
                expected: ["agy", "--resume", "agy.Run_01-2"]),
            Launch(path: "/bin/cursor", argv: ["cursor"], tool: .cursor, expected: ["cursor"]),
            Launch(
                path: "/bin/cursor-agent", argv: ["cursor-agent", "--resume", "Cursor_03.4-5"], tool: .cursor,
                expected: ["cursor-agent", "--resume", "Cursor_03.4-5"]),
            Launch(
                path: "/local/cursor-agent/versions/2026.10.22/node",
                argv: ["node", "/local/cursor-agent/versions/2026.10.22/index.js"],
                tool: .cursor, expected: ["cursor-agent"]),
            Launch(
                path: "/bin/ssh", argv: ["ssh", "user@host.example"], tool: .ssh,
                expected: ["ssh", "user@host.example"]),
        ])
    func trustedInvocations(_ launch: Launch) async {
        let processes = ResumeProcessFixture(toolPath: launch.path, argv: launch.argv)
        let result = await PaneResumeDetector(processes: processes).detect(wrapperPID: 10)
        #expect(result == .command(.detectedCommand(tool: launch.tool, argv: launch.expected, cwd: "/fixture")))
        #expect(processes.childReads == [10, 20])
        #expect(processes.argumentReads == [30])
    }

    @Test("The PTY leader can exec the login shell and own the tool directly")
    func directShellRoot() async {
        let processes = ResumeProcessFixture(toolPath: "/local/claude/versions/2.1.310", argv: ["claude"], direct: true)
        let result = await PaneResumeDetector(processes: processes).detect(wrapperPID: 10)
        #expect(result == .command(.detectedCommand(tool: .claude, argv: ["claude"], cwd: "/fixture")))
        #expect(processes.childReads == [10])
        #expect(processes.argumentReads == [30])
    }

    @Test("An explicit Codex resume uses the same provider session ID")
    func explicitCodexResume() async {
        let sessionId = UUIDv7.generate().uuidString
        let processes = ResumeProcessFixture(toolPath: "/bin/codex", argv: ["codex", "resume", sessionId])
        let result = await PaneResumeDetector(processes: processes).detect(wrapperPID: 10)
        #expect(
            result
                == .command(
                    .detectedCommand(
                        tool: .codex, argv: ["codex", "resume", "--no-daemon", sessionId], cwd: "/fixture")))
    }

    @Test(
        "Agy and Cursor resume enforce the argv shape and session ID boundary",
        arguments: ["/bin/agy", "/bin/cursor-agent"])
    func toolResumeRejectsUnsafeArguments(path: String) throws {
        let launcher = URL(fileURLWithPath: path).lastPathComponent
        let rule = try #require(PaneResumeCommandRule(executablePath: path))
        let maximumLengthID = String(repeating: "a", count: 128)
        #expect(
            rule.relaunchArguments([launcher, "--resume", maximumLengthID])
                == [launcher, "--resume", maximumLengthID])
        for arguments in [
            ["--other", "session1"], ["--resume"], ["--resume", ""], ["--resume", "--dangerous"],
            ["--resume", "contains space"], ["--resume", "a;command"], ["--resume", "a$(command)"],
            ["--resume", "a/parent"], ["--resume", "aé"], ["--resume", maximumLengthID + "a"],
            ["--resume", "session1", "--other"],
        ] {
            #expect(rule.relaunchArguments([launcher] + arguments) == nil, "unexpectedly accepted \(arguments)")
        }
    }

    @Test("Unsupported executables do not cause argument reads", arguments: ["/bin/nvim", "/bin/rm", "/usr/bin/node"])
    func unsupportedExecutables(path: String) async {
        let processes = ResumeProcessFixture(toolPath: path, argv: [path])
        #expect(await PaneResumeDetector(processes: processes).detect(wrapperPID: 10) == .noCandidate)
        #expect(processes.argumentReads.isEmpty)
    }

    @Test(
        "SSH command and option payloads never replay",
        arguments: [
            ["ssh", "-oProxyCommand=fixture", "host"], ["ssh", "host", "command"], ["ssh", "-host"],
        ])
    func unsafeSSHArguments(argv: [String]) async {
        let processes = ResumeProcessFixture(toolPath: "/bin/ssh", argv: argv)
        #expect(await PaneResumeDetector(processes: processes).detect(wrapperPID: 10) == .noCandidate)
    }

    @Test(
        "Only a verified shell with zero children establishes clean idle",
        arguments: [
            PaneResumeChild.noChildren, .ambiguous,
        ])
    func noCurrentForegroundChild(child: PaneResumeChild) async {
        let processes = ResumeProcessFixture(toolPath: "/bin/codex", argv: ["codex"], shellChild: child)
        #expect(
            await PaneResumeDetector(processes: processes).detect(wrapperPID: 10)
                == (child == .noChildren ? .shellIdle : .noCandidate))
        #expect(processes.argumentReads.isEmpty)
    }

    @Test("A foreground nested login shell does not prove the resumed command exited")
    func nestedLoginShellDoesNotClearCandidate() async {
        let processes = ResumeProcessFixture(toolPath: "/bin/zsh", argv: ["zsh"], direct: true)
        #expect(await PaneResumeDetector(processes: processes).detect(wrapperPID: 10) == .unavailable)
        #expect(processes.childReads == [10])
        #expect(processes.argumentReads.isEmpty)
    }
}

final class ResumeProcessFixture: PaneResumeProcessReading {
    private let toolPath: String
    private let argv: [String]
    private let direct: Bool
    private let shellChild: PaneResumeChild
    private let recordedChildren = Mutex<[Int32]>([])
    private let recordedArguments = Mutex<[Int32]>([])

    init(toolPath: String, argv: [String], direct: Bool = false, shellChild: PaneResumeChild = .one(30)) {
        self.toolPath = toolPath
        self.argv = argv
        self.direct = direct
        self.shellChild = shellChild
    }

    var childReads: [Int32] { recordedChildren.withLock { $0 } }
    var argumentReads: [Int32] { recordedArguments.withLock { $0 } }

    func directChild(of pid: Int32) -> PaneResumeChild {
        recordedChildren.withLock { $0.append(pid) }
        if pid == 10, !direct { return .one(20) }
        return shellChild
    }

    func processFacts(of pid: Int32) -> ProcessChainProcessFacts? {
        .init(
            incarnation: .init(pid: pid, startSeconds: 1, startMicroseconds: 0),
            parentPID: pid == 30 && !direct ? 20 : 10, executableName: "fixture")
    }

    func executablePath(of pid: Int32) -> String? {
        if pid == 30 { return toolPath }
        return pid == 10 && !direct ? "/bin/pty-wrapper" : "/bin/zsh"
    }

    func arguments(of pid: Int32) -> [String]? {
        recordedArguments.withLock { $0.append(pid) }
        return argv
    }

    func workingDirectory(of pid: Int32) -> String? { "/fixture" }
}
