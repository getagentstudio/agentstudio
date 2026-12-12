import AgentStudioInfrastructure
import Foundation

/// Accept-time peer identity translated by App, without an IPC dependency in Core.
package struct ProcessChainPeer: Equatable, Sendable {
    package let pid: Int32
    package let pidVersion: UInt32

    package init(pid: Int32, pidVersion: UInt32) {
        self.pid = pid
        self.pidVersion = pidVersion
    }
}

package enum ChainUnknownReason: Error, Equatable, Sendable {
    case peerUnbound
    case processUnavailable
    case incarnationChanged
    case startOrder
    case readLimit
    case unrecognizedChain
    case unsupportedProvider
}

package enum ProcessChainObservation: Equatable, Sendable {
    package enum MultiplexerServer: Equatable, Sendable { case tmux, herdr }
    package enum ShellParent: Equatable, Sendable {
        case multiplexerServer(MultiplexerServer)
        case other
    }

    case agentShell(shell: ZmxProcessIncarnation, shellParent: ShellParent)
    case unknown(ChainUnknownReason)

    package func isMainEligible(terminalLeader: ZmxProcessIncarnation?) -> Bool {
        switch self {
        case .agentShell(_, .multiplexerServer): true
        case .agentShell(let shell, .other): shell == terminalLeader
        case .unknown: false
        }
    }
}

package protocol ProcessChainReading: Sendable {
    func nativeProviderOrigin(peer: ProcessChainPeer?, provider: String) -> NativeProviderProcessOrigin?
    func observe(peer: ProcessChainPeer?, provider: String) -> ProcessChainObservation
    func codexOrigin(peer: ProcessChainPeer?, terminalLeader: ZmxProcessIncarnation?) -> CodexIPCProcessOrigin
    func codexRemoteClients(in leader: ZmxProcessIncarnation) -> [CodexRemoteClient]
    func codexRemoteClientsObservation(in leader: ZmxProcessIncarnation) -> CodexRemoteClientsObservation
}

extension ProcessChainReading {
    package func nativeProviderOrigin(peer _: ProcessChainPeer?, provider _: String) -> NativeProviderProcessOrigin? {
        nil
    }
    package func codexOrigin(peer _: ProcessChainPeer?, terminalLeader _: ZmxProcessIncarnation?)
        -> CodexIPCProcessOrigin
    { .ordinary }
    package func codexRemoteClients(in _: ZmxProcessIncarnation) -> [CodexRemoteClient] { [] }
    package func codexRemoteClientsObservation(in leader: ZmxProcessIncarnation) -> CodexRemoteClientsObservation {
        .clients(codexRemoteClients(in: leader))
    }
}

package struct ProcessChainProcessFacts: Equatable, Sendable {
    package let incarnation: ZmxProcessIncarnation
    package let parentPID: Int32
    /// BSD name for wrapper and multiplexer checks; provider identity is read separately.
    package let executableName: String

    package init(incarnation: ZmxProcessIncarnation, parentPID: Int32, executableName: String) {
        self.incarnation = incarnation
        self.parentPID = parentPID
        self.executableName = executableName
    }
}

package protocol ProcessChainFactsReading: Sendable {
    func pidVersion(of pid: Int32) -> UInt32?
    func bsdInfo(of pid: Int32) -> ProcessChainProcessFacts?
    func executableName(of process: ProcessChainProcessFacts) -> String?
}

extension ProcessChainFactsReading {
    package func executableName(of process: ProcessChainProcessFacts) -> String? { process.executableName }
}

/// Synchronous admission observation; every walk owns its entire read budget.
package struct DarwinProcessChainReader: ProcessChainReading {
    private let facts: any ProcessChainFactsReading
    private let readLimit: Int
    private let codexArguments: @Sendable (ProcessChainProcessFacts) -> [String]?

    package init() {
        let systemFacts = DarwinProcessChainFactsReader()
        facts = systemFacts
        readLimit = AppPolicies.Sessions.mainEligibilityReadLimit
        codexArguments = { DarwinCodexRemoteClientReader(facts: systemFacts).arguments(of: $0) }
    }

    package init(
        facts: any ProcessChainFactsReading, readLimit: Int,
        codexArguments: (@Sendable (ProcessChainProcessFacts) -> [String]?)? = nil
    ) {
        self.facts = facts
        self.readLimit = readLimit
        self.codexArguments = codexArguments ?? { DarwinCodexRemoteClientReader(facts: facts).arguments(of: $0) }
    }

    package func observe(peer: ProcessChainPeer?, provider: String) -> ProcessChainObservation {
        guard let peer else { return .unknown(.peerUnbound) }
        var walk = ProcessChainWalk(facts: facts, remainingReads: readLimit)
        do {
            return try walk.observe(peer: peer, provider: provider)
        } catch {
            return .unknown(error)
        }
    }

    package func nativeProviderOrigin(peer: ProcessChainPeer?, provider: String) -> NativeProviderProcessOrigin? {
        guard let peer else { return nil }
        var walk = ProcessChainWalk(facts: facts, remainingReads: readLimit)
        return try? walk.nativeProviderOrigin(peer: peer, provider: provider, arguments: codexArguments)
    }

    package func codexOrigin(peer: ProcessChainPeer?, terminalLeader: ZmxProcessIncarnation?) -> CodexIPCProcessOrigin {
        guard let peer else { return .unavailable }
        var walk = ProcessChainWalk(facts: facts, remainingReads: AppPolicies.Sessions.remoteProcessReadLimit)
        return (try? walk.codexOrigin(peer: peer, terminalLeader: terminalLeader, arguments: codexArguments))
            ?? .unavailable
    }

    package func codexRemoteClients(in leader: ZmxProcessIncarnation) -> [CodexRemoteClient] {
        DarwinCodexRemoteClientReader(facts: facts).clients(in: leader)
    }

    package func codexRemoteClientsObservation(in leader: ZmxProcessIncarnation) -> CodexRemoteClientsObservation {
        DarwinCodexRemoteClientReader(facts: facts).observeClients(in: leader)
    }
}

/// CLI → optional hook-script shell → Cursor's zsh if applicable → first provider → shell → shell parent.
/// The skipped hook shell uses the same hop continuity checks and read budget as every other edge.
private struct ProcessChainWalk {
    /// macOS /bin/sh re-execs its selected shell, so a hook's BSD name may be sh, bash or dash.
    private static let hookScriptShellExecutableNames: Set<String> = ["sh", "bash", "dash"]

    let facts: any ProcessChainFactsReading
    var remainingReads: Int

    mutating func nativeProviderOrigin(
        peer: ProcessChainPeer, provider: String, arguments: (ProcessChainProcessFacts) -> [String]?
    ) throws(ChainUnknownReason) -> NativeProviderProcessOrigin {
        let names: Set<String>
        switch provider {
        case "claude-code": names = ["claude"]
        case "codex": names = ["codex"]
        case "agy": names = ["agy", "antigravity"]
        default: throw .unsupportedProvider
        }
        try requirePeerVersion(peer)
        var native = try parent(of: peer.pid, expected: nil)
        if Self.hookScriptShellExecutableNames.contains(native.executableName) {
            native = try parent(of: native.incarnation.pid, expected: native)
        }
        guard let name = facts.executableName(of: native), names.contains(name) else { throw .unrecognizedChain }
        let endpoint: String?
        if provider == "codex", let argv = arguments(native) {
            let invocation = CodexProcessInvocation(argv)
            endpoint =
                invocation.isAppServer
                ? invocation.listenEndpoint.flatMap {
                    CodexRemoteClient.normalizeEndpoint(
                        $0, processDirectory: DarwinCodexRemoteClientReader.directory(of: native.incarnation.pid))
                } : nil
        } else {
            endpoint = nil
        }
        guard try readProcess(native.incarnation.pid) == native else { throw .incarnationChanged }
        try requirePeerVersion(peer)
        return .init(process: native.incarnation, endpoint: endpoint)
    }

    mutating func observe(peer: ProcessChainPeer, provider: String) throws(ChainUnknownReason)
        -> ProcessChainObservation
    {
        let providerNames: Set<String>
        switch provider {
        case "claude-code": providerNames = ["claude"]
        case "codex": providerNames = ["codex"]
        case "cursor": providerNames = ["agent", "cursor-agent"]
        case "agy": providerNames = ["agy", "antigravity"]
        default: throw .unsupportedProvider
        }
        try requirePeerVersion(peer)
        var agent = try parent(of: peer.pid, expected: nil)
        if Self.hookScriptShellExecutableNames.contains(agent.executableName) {
            agent = try parent(of: agent.incarnation.pid, expected: agent)
        }
        if provider == "cursor" {
            guard agent.executableName == "zsh" else { throw .unrecognizedChain }
            agent = try parent(of: agent.incarnation.pid, expected: agent)
        }
        guard let providerName = facts.executableName(of: agent), providerNames.contains(providerName) else {
            throw .unrecognizedChain
        }
        // Stop at the first provider. Walking beyond it could turn a nested agent into the main.
        let shell = try parent(of: agent.incarnation.pid, expected: agent)
        let shellParent = try parent(of: shell.incarnation.pid, expected: shell)
        let parentKind: ProcessChainObservation.ShellParent
        switch shellParent.executableName {
        case "tmux": parentKind = .multiplexerServer(.tmux)
        case "herdr": parentKind = .multiplexerServer(.herdr)
        default: parentKind = .other
        }
        try requirePeerVersion(peer)
        return .agentShell(shell: shell.incarnation, shellParent: parentKind)
    }

    mutating func codexOrigin(
        peer: ProcessChainPeer, terminalLeader: ZmxProcessIncarnation?,
        arguments: (ProcessChainProcessFacts) -> [String]?
    ) throws(ChainUnknownReason) -> CodexIPCProcessOrigin {
        try requirePeerVersion(peer)
        var ancestor = try readProcess(peer.pid)
        while true {
            if let terminalLeader, ancestor.incarnation == terminalLeader {
                // The owning terminal is a positive boundary; unreadable ancestors above it are irrelevant.
                guard try readProcess(ancestor.incarnation.pid) == ancestor else { throw .incarnationChanged }
                try requirePeerVersion(peer)
                return .ordinary
            }
            guard ancestor.parentPID > 1 else {
                try requirePeerVersion(peer)
                return terminalLeader == nil ? .ordinary : .unavailable
            }
            ancestor = try parent(of: ancestor.incarnation.pid, expected: ancestor)
            guard DarwinCodexRemoteClientReader.isCodexName(ancestor.executableName) else { continue }
            guard let argv = arguments(ancestor) else { return .unavailable }
            let invocation = CodexProcessInvocation(argv)
            if invocation.isAppServer {
                try requirePeerVersion(peer)
                let endpoint = invocation.listenEndpoint.flatMap {
                    CodexRemoteClient.normalizeEndpoint($0)
                        ?? CodexRemoteClient.normalizeEndpoint(
                            $0, processDirectory: DarwinCodexRemoteClientReader.directory(of: ancestor.incarnation.pid))
                }
                return .sharedAppServer(endpoint: endpoint)
            }
            // A TUI belongs to its own pane even if an outer agent launched it.
            try requirePeerVersion(peer)
            return .ordinary
        }
    }

    mutating func parent(of pid: Int32, expected: ProcessChainProcessFacts?) throws(ChainUnknownReason)
        -> ProcessChainProcessFacts
    {
        let child = try readProcess(pid)
        if let expected, !sameChild(child, expected) { throw .incarnationChanged }
        let parent = try readProcess(child.parentPID)
        let rereadChild = try readProcess(pid)
        guard sameChild(child, rereadChild) else { throw .incarnationChanged }
        let childStart = child.incarnation
        let parentStart = parent.incarnation
        guard
            parentStart.startSeconds < childStart.startSeconds
                || (parentStart.startSeconds == childStart.startSeconds
                    && parentStart.startMicroseconds <= childStart.startMicroseconds)
        else { throw .startOrder }
        return parent
    }

    private func sameChild(_ first: ProcessChainProcessFacts, _ second: ProcessChainProcessFacts) -> Bool {
        first.incarnation == second.incarnation && first.parentPID == second.parentPID
    }

    private mutating func readProcess(_ pid: Int32) throws(ChainUnknownReason) -> ProcessChainProcessFacts {
        try consumeRead()
        guard let process = facts.bsdInfo(of: pid) else { throw .processUnavailable }
        guard process.incarnation.pid == pid else { throw .incarnationChanged }
        return process
    }

    private mutating func requirePeerVersion(_ peer: ProcessChainPeer) throws(ChainUnknownReason) {
        try consumeRead()
        guard facts.pidVersion(of: peer.pid) == peer.pidVersion else { throw .peerUnbound }
    }

    private mutating func consumeRead() throws(ChainUnknownReason) {
        guard remainingReads > 0 else { throw .readLimit }
        remainingReads -= 1
    }
}
