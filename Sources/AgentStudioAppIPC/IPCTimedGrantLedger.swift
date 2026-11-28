import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import CryptoKit
import Foundation
import Security

/// Owns timed session grants across socket connections. Only the issuance return value holds the bearer.
package actor IPCTimedGrantLedger {
    package struct ActiveGrant: Equatable, Sendable {
        package let grant: IPCTimedSessionGrant
        package let originPaneId: UUID?
    }

    struct Issuance: Sendable {
        let grant: IPCTimedSessionGrant
        let token: String
    }

    enum IssuanceError: Error {
        case randomBytesUnavailable
        case unavailable
    }

    private struct Record {
        let activeGrant: ActiveGrant
        let claim: IPCSessionClaim?
        let verifierSHA256: Data
        let deadline: Duration
        let expiryTask: Task<Void, Never>
    }

    static let lifetimeSeconds = 300

    private let clock: IPCApprovalClock
    private let wallNow: @Sendable () -> Date
    private let randomBytes: @Sendable () throws -> Data
    private let activeGrantsDidChange: @Sendable ([IPCTimedSessionGrant]) -> Void
    private var recordsById: [UUID: Record] = [:]
    private var grantIdByVerifier: [Data: UUID] = [:]
    private var isShutdown = false

    package init(
        clock: (any Clock<Duration>)? = nil,
        wallNow: @escaping @Sendable () -> Date = { Date() },
        activeGrantsDidChange: @escaping @Sendable ([IPCTimedSessionGrant]) -> Void = { _ in }
    ) {
        self.init(
            clock: clock, wallNow: wallNow, randomBytes: Self.secureRandomBytes,
            activeGrantsDidChange: activeGrantsDidChange)
    }

    init(
        clock: (any Clock<Duration>)?, wallNow: @escaping @Sendable () -> Date,
        randomBytes: @escaping @Sendable () throws -> Data,
        activeGrantsDidChange: @escaping @Sendable ([IPCTimedSessionGrant]) -> Void = { _ in }
    ) {
        self.clock = IPCApprovalClock(clock)
        self.wallNow = wallNow
        self.randomBytes = randomBytes
        self.activeGrantsDidChange = activeGrantsDidChange
    }

    func mintTimedGrant(
        claim: IPCSessionClaim?, originPaneId: UUID?, requesterLabel: String, scope: IPCGrantScope
    ) throws -> Issuance {
        guard !isShutdown else { throw IssuanceError.unavailable }
        let entropy = try randomBytes()
        guard entropy.count == 32 else { throw IssuanceError.randomBytesUnavailable }
        let token = entropy.base64EncodedString()
        let verifier = Self.verifier(for: token)
        guard grantIdByVerifier[verifier] == nil else { throw IssuanceError.randomBytesUnavailable }

        let grantId = UUIDv7.generate()
        let grantedAt = wallNow()
        let grant = IPCTimedSessionGrant(
            grantId: grantId, requesterLabel: requesterLabel, scope: scope, grantedAt: grantedAt,
            expiresAt: grantedAt.addingTimeInterval(TimeInterval(Self.lifetimeSeconds)))
        let deadline = clock.now + .seconds(Self.lifetimeSeconds)
        let expiryTask = Task { [weak self, clock] in
            guard (try? await clock.sleep(until: deadline)) != nil, !Task.isCancelled else { return }
            await self?.expire(grantId: grantId)
        }
        recordsById[grantId] = Record(
            activeGrant: ActiveGrant(grant: grant, originPaneId: originPaneId),
            claim: claim, verifierSHA256: verifier, deadline: deadline, expiryTask: expiryTask)
        grantIdByVerifier[verifier] = grantId
        publishActiveGrants()
        return Issuance(grant: grant, token: token)
    }

    package func authenticate(token: String, claim: IPCSessionClaim?) -> ActiveGrant? {
        guard token.utf8.count == 44,
            let grantId = grantIdByVerifier[Self.verifier(for: token)],
            let record = currentRecord(grantId: grantId),
            IPCSessionClaim.identifiesSameSession(record.claim, claim)
        else { return nil }
        return record.activeGrant
    }

    package func hasActiveGrant(for sessionKey: IPCSessionKey, workspaceIds: Set<UUID>) -> Bool {
        let grantId =
            switch sessionKey {
            case .approvedSession(let grantId): grantId
            }
        guard let record = currentRecord(grantId: grantId) else { return false }
        switch record.activeGrant.grant.scope {
        case .app: return true
        case .workspace(let workspaceId): return workspaceIds == [workspaceId]
        }
    }

    package func revoke(grantId: UUID) {
        if removeRecord(grantId: grantId) { publishActiveGrants() }
    }

    package func revoke(originPaneId: UUID) {
        let matchingIds = recordsById.compactMap { grantId, record in
            record.activeGrant.originPaneId == originPaneId ? grantId : nil
        }
        for grantId in matchingIds { _ = removeRecord(grantId: grantId) }
        if !matchingIds.isEmpty { publishActiveGrants() }
    }

    package func activeGrants() -> [IPCTimedSessionGrant] {
        let now = clock.now
        return recordsById.values
            .filter { now < $0.deadline }
            .map(\.activeGrant.grant)
            .sorted { $0.grantId.uuidString < $1.grantId.uuidString }
    }

    package func shutdown() async {
        isShutdown = true
        let expiryTasks = recordsById.values.map(\.expiryTask)
        let hadGrants = !recordsById.isEmpty
        recordsById.removeAll()
        grantIdByVerifier.removeAll()
        for task in expiryTasks { task.cancel() }
        if hadGrants { publishActiveGrants() }
        for task in expiryTasks { await task.value }
    }

    private func currentRecord(grantId: UUID) -> Record? {
        guard let record = recordsById[grantId] else { return nil }
        guard clock.now < record.deadline else {
            expire(grantId: grantId)
            return nil
        }
        return record
    }

    private func expire(grantId: UUID) {
        if removeRecord(grantId: grantId) { publishActiveGrants() }
    }

    private func removeRecord(grantId: UUID) -> Bool {
        guard let record = recordsById.removeValue(forKey: grantId) else { return false }
        grantIdByVerifier.removeValue(forKey: record.verifierSHA256)
        record.expiryTask.cancel()
        return true
    }

    private func publishActiveGrants() {
        activeGrantsDidChange(activeGrants())
    }

    private static func verifier(for token: String) -> Data {
        Data(SHA256.hash(data: Data(token.utf8)))
    }

    private static func secureRandomBytes() throws -> Data {
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            guard let baseAddress = buffer.baseAddress else { return errSecAllocate }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, baseAddress)
        }
        guard status == errSecSuccess else { throw IssuanceError.randomBytesUnavailable }
        return bytes
    }
}
