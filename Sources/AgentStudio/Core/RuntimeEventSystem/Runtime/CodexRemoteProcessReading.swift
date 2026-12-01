import AgentStudioInfrastructure
import Darwin
import Foundation

package enum CodexIPCProcessOrigin: Sendable, Equatable {
    case ordinary
    case sharedAppServer(endpoint: String?)
    case unavailable
}

package enum CodexRemoteClientsObservation: Sendable, Equatable {
    case clients([CodexRemoteClient])
    case incomplete
}

package struct CodexRemoteClient: Sendable, Equatable {
    package let conversationId: String?
    package let cwd: String?
    package let remoteEndpoint: String?

    package init(
        conversationId: String?, cwd: String?, remoteEndpoint: String? = nil, processDirectory: String? = nil
    ) {
        self.conversationId = conversationId
        self.cwd = cwd
        self.remoteEndpoint = remoteEndpoint.flatMap {
            Self.normalizeEndpoint($0, processDirectory: processDirectory ?? cwd)
        }
    }

    package static func parse(arguments: [String], processDirectory: String?) -> Self? {
        let options = CodexProcessInvocation(arguments)
        guard
            let endpoint = options.remoteEndpoint.flatMap({
                Self.normalizeEndpoint($0, processDirectory: processDirectory)
            })
        else { return nil }
        let directory = options.directory.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? processDirectory
        return .init(
            conversationId: options.resumedConversation, cwd: directory, remoteEndpoint: endpoint,
            processDirectory: processDirectory)
    }

    package static func normalizeEndpoint(_ raw: String, processDirectory: String? = nil) -> String? {
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("unix://") {
            let path = String(raw.dropFirst("unix://".count))
            guard !path.isEmpty, !path.hasPrefix("~") else { return nil }
            let combined: String
            if path.hasPrefix("/") {
                combined = path
            } else {
                guard let processDirectory, processDirectory.hasPrefix("/") else { return nil }
                combined = processDirectory.hasSuffix("/") ? processDirectory + path : processDirectory + "/" + path
            }
            return "unix://\(lexicalNormalizeAbsolutePath(combined))"
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func lexicalNormalizeAbsolutePath(_ path: String) -> String {
        var components: [Substring] = []
        for segment in path.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." { continue }
            if segment == ".." {
                if !components.isEmpty { components.removeLast() }
            } else {
                components.append(segment)
            }
        }
        return "/" + components.joined(separator: "/")
    }
}

/// Recognizes command positions before prompt text or the explicit argument separator.
struct CodexProcessInvocation {
    private static let optionsWithValues: Set<String> = [
        "--remote", "--listen", "--profile", "-p", "--config", "-c", "--cd", "-C", "--model", "-m",
        "--provider", "--local-provider", "--sandbox", "-s", "--ask-for-approval", "-a",
        "--add-dir", "--enable", "--disable", "--oss-provider", "--remote-auth-token-env",
    ]

    var remoteEndpoint: String?
    var listenEndpoint: String?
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
                applyOption(name: name, value: value)
                continue
            }
            if argument.hasPrefix("-") { continue }
            if argument == "app-server" {
                isAppServer = true
                parseSubcommandOptions(arguments, captureResumeSession: false)
                break
            }
            if argument == "resume" {
                parseSubcommandOptions(arguments, captureResumeSession: true)
                break
            }
            break
        }
    }

    private mutating func applyOption(name: String, value: String?) {
        switch name {
        case "--remote": remoteEndpoint = value
        case "--listen": listenEndpoint = value
        case "--cd", "-C": directory = value
        default: break
        }
    }

    private mutating func parseSubcommandOptions(_ argv: ArraySlice<String>, captureResumeSession: Bool) {
        var arguments = argv
        var seenLastFlag = false
        while let argument = arguments.popFirst() {
            if argument == "--" {
                if captureResumeSession, !seenLastFlag, resumedConversation == nil,
                    let positional = arguments.first, UUID(uuidString: positional) != nil
                {
                    resumedConversation = positional
                }
                break
            }
            if argument == "--last" {
                seenLastFlag = true
                resumedConversation = nil
                continue
            }
            let optionParts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = optionParts.first.map(String.init) ?? ""
            if Self.optionsWithValues.contains(name) {
                let value = optionParts.count == 2 ? String(optionParts[1]) : arguments.popFirst()
                applyOption(name: name, value: value)
                continue
            }
            if argument.hasPrefix("-") { continue }
            if captureResumeSession, !seenLastFlag, resumedConversation == nil, UUID(uuidString: argument) != nil {
                resumedConversation = argument
                continue
            }
            break
        }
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

    func observeClients(in leader: ZmxProcessIncarnation) -> CodexRemoteClientsObservation {
        guard let root = facts.bsdInfo(of: leader.pid), root.incarnation == leader else { return .incomplete }
        var pending = [root]
        var clients: [CodexRemoteClient] = []
        var remaining = AppPolicies.Sessions.remoteProcessReadLimit
        while let process = pending.popLast() {
            guard remaining > 0, facts.bsdInfo(of: process.incarnation.pid) == process else { return .incomplete }
            remaining -= 1
            if Self.isCodexName(process.executableName) {
                guard let foregroundBefore = Self.isForeground(process) else { return .incomplete }
                if foregroundBefore {
                    guard let argv = arguments(of: process) else { return .incomplete }
                    let invocation = CodexProcessInvocation(argv)
                    if invocation.remoteEndpoint != nil {
                        guard
                            let client = CodexRemoteClient.parse(
                                arguments: argv, processDirectory: Self.directory(of: process.incarnation.pid))
                        else { return .incomplete }
                        guard let foregroundAfter = Self.isForeground(process) else { return .incomplete }
                        if foregroundAfter { clients.append(client) }
                    }
                }
            }
            guard let children = children(of: process, limit: remaining) else { return .incomplete }
            pending.append(contentsOf: children)
        }
        return facts.bsdInfo(of: leader.pid)?.incarnation == leader ? .clients(clients) : .incomplete
    }

    func clients(in leader: ZmxProcessIncarnation) -> [CodexRemoteClient] {
        switch observeClients(in: leader) {
        case .clients(let list): list
        case .incomplete: []
        }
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

    private static func isForeground(_ process: ProcessChainProcessFacts) -> Bool? {
        let incarnation = process.incarnation
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(incarnation.pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
            info.pbi_start_tvsec == incarnation.startSeconds,
            info.pbi_start_tvusec == incarnation.startMicroseconds
        else { return nil }
        return info.e_tpgid > 0 && info.pbi_pgid == info.e_tpgid
    }

    static func directory(of pid: Int32) -> String? {
        var information = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &information, size) == size else { return nil }
        return withUnsafeBytes(of: information.pvi_cdir.vip_path) {
            guard let end = $0.firstIndex(of: 0), end > 0 else { return nil }
            return String(bytes: $0[..<end], encoding: .utf8)
        }
    }
}
