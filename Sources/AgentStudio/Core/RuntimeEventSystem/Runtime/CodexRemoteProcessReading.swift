import AgentStudioInfrastructure
import Darwin
import Foundation

package enum CodexIPCProcessOrigin: Sendable, Equatable {
    case ordinary
    case sharedAppServer
    case unavailable
}

package struct CodexRemoteClient: Sendable, Equatable {
    package let conversationId: String?
    package let cwd: String?

    package init(conversationId: String?, cwd: String?) {
        self.conversationId = conversationId
        self.cwd = cwd
    }

    package static func parse(arguments: [String], processDirectory: String?) -> Self? {
        let options = CodexProcessInvocation(arguments)
        guard let endpoint = options.remoteEndpoint, !endpoint.isEmpty else { return nil }
        let directory = options.directory.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? processDirectory
        return .init(conversationId: options.resumedConversation, cwd: directory)
    }

}

/// Recognizes command positions before prompt text or the explicit argument separator.
struct CodexProcessInvocation {
    private static let optionsWithValues: Set<String> = [
        "--remote", "--profile", "-p", "--config", "-c", "--cd", "-C", "--model", "-m",
        "--provider", "--local-provider", "--sandbox", "-s", "--ask-for-approval", "-a",
        "--add-dir", "--enable", "--disable", "--oss-provider", "--remote-auth-token-env",
    ]

    var remoteEndpoint: String?
    var directory: String?
    var isAppServer = false
    var resumedConversation: String?

    init(_ argv: [String]) {
        var arguments = argv.dropFirst()
        while let argument = arguments.popFirst(), argument != "--" {
            let optionParts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = optionParts.first.map(String.init) ?? ""
            if Self.optionsWithValues.contains(name) {
                let value = optionParts.count == 2 ? String(optionParts[1]) : arguments.popFirst()
                switch name {
                case "--remote": remoteEndpoint = value
                case "--cd", "-C": directory = value
                default: break
                }
                continue
            }
            if argument.hasPrefix("-") { continue }
            isAppServer = argument == "app-server"
            if argument == "resume" {
                resumedConversation = Self.resumeSession(arguments)
            }
            break
        }
    }

    private static func resumeSession(_ argv: ArraySlice<String>) -> String? {
        var arguments = argv
        while let argument = arguments.popFirst() {
            if argument == "--last" { return nil }
            if argument == "--" { return arguments.first.flatMap { UUID(uuidString: $0) == nil ? nil : $0 } }
            if argument.hasPrefix("-") {
                if Self.optionsWithValues.contains(argument) { _ = arguments.popFirst() }
                continue
            }
            return UUID(uuidString: argument) == nil ? nil : argument
        }
        return nil
    }
}

/// Reads only argv and foreground process-group facts. The kernel's trailing
/// environment is never parsed or passed to a caller.
struct DarwinCodexRemoteClientReader {
    let facts: any ProcessChainFactsReading
    private let arguments = ProcessArgumentsReader()
    private let executable = DarwinProcessChainExecutableReader()

    func arguments(of process: ProcessChainProcessFacts) -> [String]? {
        let pid = process.incarnation.pid
        guard let path = executable.executablePath(of: pid),
            let name = path.split(separator: "/").last,
            name == "codex" || (name.hasPrefix("codex-") && name.hasSuffix("-apple-darwin")),
            case .success(let buffer) = arguments.read(pid: pid, policy: .election),
            let argv = ProcessArgumentsBufferParser.argumentVector(in: buffer),
            facts.bsdInfo(of: pid) == process, executable.executablePath(of: pid) == path
        else { return nil }
        return argv
    }

    func clients(in leader: ZmxProcessIncarnation) -> [CodexRemoteClient] {
        guard let root = facts.bsdInfo(of: leader.pid), root.incarnation == leader else { return [] }
        var pending = [root]
        var clients: [CodexRemoteClient] = []
        var remaining = AppPolicies.Sessions.remoteProcessReadLimit
        while let process = pending.popLast() {
            guard remaining > 0, facts.bsdInfo(of: process.incarnation.pid) == process else { return [] }
            remaining -= 1
            if Self.isCodexName(process.executableName), Self.isForeground(process), let argv = arguments(of: process),
                let client = CodexRemoteClient.parse(
                    arguments: argv, processDirectory: Self.directory(of: process.incarnation.pid)),
                Self.isForeground(process)
            {
                clients.append(client)
            }
            guard let children = children(of: process, limit: remaining) else { return [] }
            pending.append(contentsOf: children)
        }
        return facts.bsdInfo(of: leader.pid)?.incarnation == leader ? clients : []
    }

    private func children(of process: ProcessChainProcessFacts, limit: Int) -> [ProcessChainProcessFacts]? {
        let pid = process.incarnation.pid
        var children = [Int32](repeating: 0, count: limit + 1)
        errno = 0
        let count = children.withUnsafeMutableBytes {
            proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
        }
        guard count >= 0, Int(count) <= limit, count > 0 || errno == 0 else { return nil }
        var result: [ProcessChainProcessFacts] = []
        for childId in children.prefix(Int(count)) {
            guard let child = facts.bsdInfo(of: childId), child.parentPID == pid else { return nil }
            result.append(child)
        }
        return facts.bsdInfo(of: pid) == process ? result : nil
    }

    static func isCodexName(_ name: String) -> Bool { name == "codex" || name.hasPrefix("codex-") }

    private static func isForeground(_ process: ProcessChainProcessFacts) -> Bool {
        let incarnation = process.incarnation
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(incarnation.pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
            info.pbi_start_tvsec == incarnation.startSeconds,
            info.pbi_start_tvusec == incarnation.startMicroseconds
        else { return false }
        return info.e_tpgid > 0 && info.pbi_pgid == info.e_tpgid
    }

    private static func directory(of pid: Int32) -> String? {
        var information = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &information, size) == size else { return nil }
        return withUnsafeBytes(of: information.pvi_cdir.vip_path) {
            guard let end = $0.firstIndex(of: 0), end > 0 else { return nil }
            return String(bytes: $0[..<end], encoding: .utf8)
        }
    }
}
