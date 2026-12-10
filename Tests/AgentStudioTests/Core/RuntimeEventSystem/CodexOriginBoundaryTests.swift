import AgentStudioInfrastructure
import Testing

@testable import AgentStudioCore

@Suite("Codex caller origin at the owning terminal boundary")
struct CodexOriginBoundaryTests {
    @Test("an exact terminal shell proves ordinary origin without reading the denied login above it")
    func stopsAtVerifiedShell() {
        // Arrange: a real hook shape, with no readable fact for login PID 20.
        let facts = ScriptedChainFacts(table: ordinaryChain)
        let reader = DarwinProcessChainReader(facts: facts, readLimit: 64)

        let result = reader.codexOrigin(peer: peer, terminalLeader: chainIncarnation(30))

        #expect(result == .ordinary)
        #expect(facts.reads(of: 20) == 0)
        #expect(facts.totalReads <= AppPolicies.Sessions.remoteProcessReadLimit)
    }

    @Test("a Codex host is classified before the terminal boundary", arguments: CodexAncestor.allCases)
    func codexBeforeBoundary(kind: CodexAncestor) {
        var table = ordinaryChain
        table[40] = chainFact(40, parent: 30, name: "codex")
        let facts = ScriptedChainFacts(table: table)
        let reader = DarwinProcessChainReader(
            facts: facts, readLimit: 64,
            codexArguments: { _ in kind.arguments })

        let result = reader.codexOrigin(peer: peer, terminalLeader: chainIncarnation(30))

        #expect(result == kind.expected)
        #expect(facts.reads(of: 20) == 0)
    }

    @Test(
        "missing, wrong, and reused terminal identities do not accept a denied ancestor", arguments: Boundary.allCases)
    func unavailableBoundaryDoesNotGrant(boundary: Boundary) {
        let reader = DarwinProcessChainReader(facts: ScriptedChainFacts(table: ordinaryChain), readLimit: 64)

        let result = reader.codexOrigin(peer: peer, terminalLeader: boundary.identity)

        #expect(result == .unavailable)
    }

    @Test("without a terminal boundary, a completely observed ordinary chain keeps its existing meaning")
    func completeLegacyObservation() {
        var table = ordinaryChain
        table[20] = chainFact(20, parent: 1, name: "zmx")
        let reader = DarwinProcessChainReader(facts: ScriptedChainFacts(table: table), readLimit: 64)

        #expect(reader.codexOrigin(peer: peer, terminalLeader: nil) == .ordinary)
    }

    @Test("a denied read or changed identity before acceptance fails closed", arguments: Discontinuity.allCases)
    func rejectsDiscontinuity(failure: Discontinuity) {
        let overrides: [ChainReadKey: ChainReadResult]
        let versions: [UInt32?]
        switch failure {
        case .deniedProvider:
            overrides = [.init(pid: 40, ordinal: 1): .unavailable]
            versions = [17, 17]
        case .boundaryExec:
            overrides = [.init(pid: 30, ordinal: 2): .available(chainFact(30, parent: 20, name: "codex"))]
            versions = [17, 17]
        case .peerReplaced:
            overrides = [:]
            versions = [17, 18]
        }
        let facts = ScriptedChainFacts(table: ordinaryChain, versions: versions, overrides: overrides)
        let reader = DarwinProcessChainReader(facts: facts, readLimit: 64)

        #expect(reader.codexOrigin(peer: peer, terminalLeader: chainIncarnation(30)) == .unavailable)
    }

    @Test("an unreachable boundary cannot exceed the existing remote-origin read limit")
    func readBudgetStaysHard() {
        let table = Dictionary(
            uniqueKeysWithValues: (Int32(25)...Int32(100)).map { pid in
                (pid, chainFact(pid, parent: pid == 25 ? 1 : pid - 1, name: "worker"))
            })
        let facts = ScriptedChainFacts(table: table)
        let reader = DarwinProcessChainReader(facts: facts, readLimit: 64)

        let result = reader.codexOrigin(peer: .init(pid: 100, pidVersion: 17), terminalLeader: chainIncarnation(25))

        #expect(result == .unavailable)
        #expect(facts.totalReads <= AppPolicies.Sessions.remoteProcessReadLimit)
    }

    private var peer: ProcessChainPeer { .init(pid: 50, pidVersion: 17) }

    private var ordinaryChain: [Int32: ProcessChainProcessFacts] {
        [
            50: chainFact(50, parent: 45, name: "agentstudio-cli"),
            45: chainFact(45, parent: 40, name: "sh"),
            40: chainFact(40, parent: 30, name: "claude"),
            30: chainFact(30, parent: 20, name: "zsh"),
        ]
    }

    enum CodexAncestor: CaseIterable, Sendable {
        case server, interactive, unreadable

        var arguments: [String]? {
            switch self {
            case .server: ["codex", "app-server", "--listen", "unix:///tmp/owned-hook-server.sock"]
            case .interactive: ["codex", "--no-alt-screen"]
            case .unreadable: nil
            }
        }

        var expected: CodexIPCProcessOrigin {
            switch self {
            case .server: .sharedAppServer(endpoint: "unix:///tmp/owned-hook-server.sock")
            case .interactive: .ordinary
            case .unreadable: .unavailable
            }
        }
    }

    enum Boundary: CaseIterable, Sendable {
        case absent, wrongPID, reusedPID

        var identity: ZmxProcessIncarnation? {
            switch self {
            case .absent: nil
            case .wrongPID: chainIncarnation(31)
            case .reusedPID: chainIncarnation(30, started: 31)
            }
        }
    }

    enum Discontinuity: CaseIterable, Sendable {
        case deniedProvider, boundaryExec, peerReplaced
    }
}
