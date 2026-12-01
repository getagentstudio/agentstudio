import AgentStudioCore
import Darwin
import Foundation

enum PaneResumeDetection: Equatable, Sendable {
    case command(ResumeInvocation)
    case shellIdle
    case noCandidate
    case unavailable
}

enum PaneResumeChild: Equatable, Sendable {
    case noChildren
    case one(Int32)
    case ambiguous, unavailable
}

protocol PaneResumeProcessReading: Sendable {
    func directChild(of pid: Int32) -> PaneResumeChild
    func processFacts(of pid: Int32) -> ProcessChainProcessFacts?
    func executablePath(of pid: Int32) -> String?
    func arguments(of pid: Int32) -> [String]?
    func workingDirectory(of pid: Int32) -> String?
}

struct PaneResumeDetector: Sendable {
    private static let shellNames: Set<Substring> = [
        "bash", "csh", "dash", "elvish", "fish", "ksh", "nu", "sh", "tcsh", "zsh",
    ]
    let processes: any PaneResumeProcessReading

    @concurrent nonisolated func detect(wrapperPID: Int32, inspectCommand: Bool = true) async -> PaneResumeDetection {
        guard wrapperPID > 1, !Task.isCancelled,
            let leader = processes.processFacts(of: wrapperPID),
            let leaderPath = processes.executablePath(of: wrapperPID)
        else { return .unavailable }
        // The live PTY leader can already be the login shell after exec.
        // A wrapper layout admits one more hop only through a known shell.
        let shell: ProcessChainProcessFacts
        if Self.isShell(leaderPath) {
            shell = leader
        } else {
            guard case .one(let shellPID) = processes.directChild(of: wrapperPID),
                let wrappedShell = processes.processFacts(of: shellPID), wrappedShell.parentPID == wrapperPID,
                let shellPath = processes.executablePath(of: shellPID), Self.isShell(shellPath)
            else { return .unavailable }
            shell = wrappedShell
        }
        switch processes.directChild(of: shell.incarnation.pid) {
        case .noChildren:
            return processes.processFacts(of: shell.incarnation.pid) == shell ? .shellIdle : .unavailable
        case .ambiguous:
            return processes.processFacts(of: shell.incarnation.pid) == shell ? .noCandidate : .unavailable
        case .unavailable: return .unavailable
        case .one(let toolPID): return inspectCommand ? inspect(toolPID: toolPID, in: shell) : .unavailable
        }
    }

    private static func isShell(_ executablePath: String) -> Bool {
        guard let basename = executablePath.split(separator: "/").last else { return false }
        return shellNames.contains(basename)
    }

    private func inspect(toolPID: Int32, in shell: ProcessChainProcessFacts) -> PaneResumeDetection {
        guard let tool = processes.processFacts(of: toolPID), tool.parentPID == shell.incarnation.pid,
            let path = processes.executablePath(of: toolPID)
        else { return .unavailable }
        // A marked restore can run the tool inside a foreground login shell.
        // A nested shell alone is insufficient evidence that the tool exited.
        if Self.isShell(path) { return .unavailable }
        guard let rule = PaneResumeCommandRule(executablePath: path) else { return .noCandidate }
        guard let observedArguments = processes.arguments(of: toolPID) else { return .unavailable }
        guard let argv = rule.relaunchArguments(observedArguments) else { return .noCandidate }
        guard let cwd = processes.workingDirectory(of: toolPID),
            processes.processFacts(of: shell.incarnation.pid) == shell,
            processes.processFacts(of: toolPID) == tool, processes.executablePath(of: toolPID) == path
        else { return .unavailable }
        return .command(.detectedCommand(tool: rule.tool, argv: argv, cwd: cwd))
    }
}

struct DarwinPaneResumeProcessReader: PaneResumeProcessReading {
    private let facts = DarwinProcessChainFactsReader()
    private let executable = DarwinProcessChainExecutableReader()
    private let argumentsReader = ProcessArgumentsReader()

    func directChild(of pid: Int32) -> PaneResumeChild {
        // Two slots suffice to distinguish exactly one child from ambiguity.
        var childPIDs: (Int32, Int32) = (0, 0)
        errno = 0
        let count = withUnsafeMutableBytes(of: &childPIDs) { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        if count == 0 { return errno == 0 ? .noChildren : .unavailable }
        if count >= 2 { return .ambiguous }
        guard count == 1, childPIDs.0 > 1 else { return .unavailable }
        return .one(childPIDs.0)
    }

    func processFacts(of pid: Int32) -> ProcessChainProcessFacts? { facts.bsdInfo(of: pid) }
    func executablePath(of pid: Int32) -> String? { executable.executablePath(of: pid) }

    func arguments(of pid: Int32) -> [String]? {
        guard case .success(let buffer) = argumentsReader.read(pid: pid, policy: .election) else { return nil }
        return ProcessArgumentsBufferParser.argumentVector(in: buffer)
    }

    func workingDirectory(of pid: Int32) -> String? {
        var information = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &information, size) == size else { return nil }
        return withUnsafeBytes(of: information.pvi_cdir.vip_path) { bytes in
            guard let end = bytes.firstIndex(of: 0), end > 0 else { return nil }
            return String(bytes: bytes[..<end], encoding: .utf8)
        }
    }
}
