import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestHarness
import AgentStudioTestSupport
import Foundation
import Synchronization
import Testing

@testable import AgentStudioAppIPC

@Suite("IPC timed session grants")
struct IPCTimedGrantLedgerTests {
    @Test(arguments: [false, true])
    func onlyTheMintedSessionCanUseItsGrant(hasOriginPane: Bool) async throws {
        let clock = TestPushClock()
        let ledger = IPCTimedGrantLedger(clock: clock)
        let originPaneId = hasOriginPane ? UUIDv7.generate() : nil
        let workspaceId = UUIDv7.generate()
        let foreignWorkspaceId = UUIDv7.generate()
        let sessionA = IPCSessionClaim(provider: "codex", sessionId: "thread-a", displayLabel: "First session")
        let renamedA = IPCSessionClaim(provider: "codex", sessionId: "thread-a", displayLabel: "Renamed")
        let sessionB = IPCSessionClaim(provider: "codex", sessionId: "thread-b", displayLabel: "Second session")
        do {
            let issuedA = try await ledger.mintTimedGrant(
                claim: sessionA, originPaneId: originPaneId, requesterLabel: "A", scope: .workspace(workspaceId))
            let issuedB = try await ledger.mintTimedGrant(
                claim: sessionB, originPaneId: originPaneId, requesterLabel: "B", scope: .app)

            #expect(issuedA.grant.sessionKey != issuedB.grant.sessionKey)
            #expect(await ledger.authenticate(token: issuedA.token, claim: renamedA)?.originPaneId == originPaneId)
            #expect(await ledger.authenticate(token: issuedA.token, claim: renamedA)?.grant == issuedA.grant)
            #expect(await ledger.authenticate(token: issuedA.token, claim: sessionB) == nil)
            #expect(await ledger.authenticate(token: issuedA.token, claim: nil) == nil)
            #expect(await ledger.authenticate(token: issuedB.token, claim: sessionB)?.grant == issuedB.grant)
            #expect(await ledger.hasActiveGrant(for: issuedA.grant.sessionKey, workspaceIds: [workspaceId]))
            #expect(!(await ledger.hasActiveGrant(for: issuedA.grant.sessionKey, workspaceIds: [foreignWorkspaceId])))
            #expect(!(await ledger.hasActiveGrant(for: issuedA.grant.sessionKey, workspaceIds: [])))
            #expect(
                !(await ledger.hasActiveGrant(
                    for: issuedA.grant.sessionKey, workspaceIds: [workspaceId, foreignWorkspaceId])))
            #expect(
                await ledger.hasActiveGrant(
                    for: issuedB.grant.sessionKey, workspaceIds: [workspaceId, foreignWorkspaceId]))

            if let originPaneId {
                await ledger.revoke(originPaneId: originPaneId)
                #expect(await ledger.authenticate(token: issuedA.token, claim: sessionA) == nil)
                #expect(await ledger.authenticate(token: issuedB.token, claim: sessionB) == nil)
            } else {
                await ledger.revoke(grantId: issuedA.grant.grantId)
                #expect(await ledger.authenticate(token: issuedA.token, claim: sessionA) == nil)
                #expect(await ledger.authenticate(token: issuedB.token, claim: sessionB)?.grant == issuedB.grant)
            }
        } catch {
            await ledger.shutdown()
            throw error
        }
        await ledger.shutdown()
        #expect(clock.pendingSleepCount == 0)
    }

    @Test
    func eligibilityExpiresAtTheMonotonicFiveMinuteBoundary() async throws {
        let displaysDate = Date(timeIntervalSince1970: 1_700_000_000)
        let fixture = TimedGrantWakeFixture(wallNow: { displaysDate })
        fixture.clock.advance(by: .seconds(47))
        try await fixture.withScheduledGrant { wake in
            let issued = wake.issuance
            #expect(issued.grant.grantedAt == displaysDate)
            #expect(issued.grant.expiresAt == displaysDate.addingTimeInterval(300))
            fixture.clock.advance(by: .seconds(299))
            #expect(await fixture.ledger.authenticate(token: issued.token, claim: nil)?.grant == issued.grant)
            #expect(fixture.publications().map(\.grants) == [[issued.grant]])

            fixture.clock.advance(by: .seconds(1))
            await wake.completion()

            // Only the scheduled wake has run since the deadline. A lookup could expire the grant itself.
            try #require(fixture.publications().map(\.grants) == [[issued.grant], []])
            #expect(await fixture.ledger.authenticate(token: issued.token, claim: nil) == nil)
            #expect(
                !(await fixture.ledger.hasActiveGrant(for: issued.grant.sessionKey, workspaceIds: [fixture.workspaceId]))
            )
            #expect(await fixture.ledger.activeGrants().isEmpty)
        }
    }

    @Test("A delayed mint preserves the approval time and expires five minutes after approval")
    func delayedMintPreservesApprovalTime() async throws {
        let approvalDate = Date(timeIntervalSince1970: 1_700_000_000)
        let wallTime = Mutex(approvalDate)
        let fixture = TimedGrantWakeFixture(wallNow: { wallTime.withLock { $0 } })
        fixture.clock.advance(by: .seconds(47))
        let deadline = fixture.clock.now.advanced(by: .seconds(300))
        let approvedAt = fixture.ledger.captureApprovalTime()

        fixture.clock.advance(by: .seconds(23))
        wallTime.withLock { $0 = approvalDate.addingTimeInterval(23) }

        try await fixture.withScheduledGrant(approvedAt: approvedAt, expectedDeadline: deadline) { wake in
            let issued = wake.issuance
            #expect(issued.grant.grantedAt == approvalDate)
            #expect(issued.grant.expiresAt == approvalDate.addingTimeInterval(300))

            fixture.clock.advance(to: deadline.advanced(by: .seconds(-1)))
            #expect(await fixture.ledger.authenticate(token: issued.token, claim: nil)?.grant == issued.grant)
            fixture.clock.advance(to: deadline)
            await wake.completion()

            #expect(fixture.publications().map(\.grants) == [[issued.grant], []])
        }
    }

    enum Removal: CaseIterable {
        case revoke
        case shutdown
    }

    @Test("Revocation and shutdown cancel the pending clock sleep", arguments: Removal.allCases)
    func removalCancelsExpiryWake(removal: Removal) async throws {
        let fixture = TimedGrantWakeFixture(wallNow: { Date(timeIntervalSince1970: 1_700_000_000) })
        try await fixture.withScheduledGrant { wake in
            let issued = wake.issuance
            let beforeRemoval = fixture.clock.now
            #expect(fixture.clock.pendingSleepCount == 1)

            switch removal {
            case .revoke:
                await fixture.ledger.revoke(grantId: issued.grant.grantId)
                // Also close a leaked wake when revocation omitted the publication altogether.
                #expect(fixture.clock.pendingSleepCount == 0)
                _ = fixture.clock.advanceToNextPendingSleep()
            case .shutdown: await fixture.ledger.shutdown()
            }
            await wake.completion()

            let observed = fixture.publications()
            #expect(observed.map(\.grants) == [[issued.grant], []])
            #expect(observed.last?.pendingSleepCount == 0)
            #expect(fixture.clock.now == beforeRemoval)
            #expect(await fixture.ledger.authenticate(token: issued.token, claim: nil) == nil)
        }
    }
}

private struct TimedGrantWakeFixture {
    struct Publication: Sendable {
        let grants: [IPCTimedSessionGrant]
        let pendingSleepCount: Int
    }

    private enum WakeScope: Hashable, Sendable { case expiry }

    private enum WakeFact: Equatable, Sendable {
        case registered(TestPushClock.Instant)
        case completed
    }

    struct ScheduledGrant {
        let issuance: IPCTimedGrantLedger.Issuance
        let completion: @Sendable () async -> Void
    }

    let clock: TestPushClock
    let ledger: IPCTimedGrantLedger
    let workspaceId = UUIDv7.generate()
    let publications: @Sendable () -> [Publication]
    private let wakeFacts: LocalFactSource<WakeScope, WakeFact>

    init(wallNow: @escaping @Sendable () -> Date) {
        let wakeFacts = LocalFactSource<WakeScope, WakeFact>(
            vocabulary: .init(
                describeScope: { _ in "timed grant expiry wake" },
                describeFact: { String(describing: $0) },
                isClosing: { _, fact in fact == .completed }))
        let clock = TestPushClock(pendingSleepFactSink: { fact in
            if case .registrationSettled(let deadline, _) = fact {
                wakeFacts.sink(.expiry, .registered(deadline))
            }
        })
        let observed = Mutex<[Publication]>([])
        self.wakeFacts = wakeFacts
        self.clock = clock
        publications = { observed.withLock { $0 } }
        ledger = IPCTimedGrantLedger(
            clock: clock, wallNow: wallNow,
            activeGrantsDidChange: { grants in
                let pendingSleepCount = clock.pendingSleepCount
                observed.withLock { $0.append(Publication(grants: grants, pendingSleepCount: pendingSleepCount)) }
                // Preserve the failure before draining a leaked sleep that would otherwise block shutdown's join.
                if grants.isEmpty, pendingSleepCount > 0 { _ = clock.advanceToNextPendingSleep() }
            })
    }

    func withScheduledGrant(
        approvedAt: IPCTimedGrantLedger.ApprovalTime? = nil, expectedDeadline: TestPushClock.Instant? = nil,
        body: (ScheduledGrant) async throws -> Void
    ) async throws {
        let recorder = try wakeFacts.attach()
        defer { wakeFacts.end() }
        let deadline = expectedDeadline ?? clock.now.advanced(by: .seconds(300))
        let issued = try await ledger.mintTimedGrant(
            claim: nil, originPaneId: nil, requesterLabel: "Local CLI", scope: .workspace(workspaceId),
            approvedAt: approvedAt)
        guard let join = await ledger.expiryWakeCompletion(grantId: issued.grant.grantId) else {
            await ledger.shutdown()
            Issue.record("Minting a timed grant must schedule an expiry wake")
            return
        }
        let completion = Task {
            await join()
            wakeFacts.sink(.expiry, .completed)
        }
        do {
            try await recorder.expectNext(in: .expiry, .registered(deadline))
            try await body(ScheduledGrant(issuance: issued, completion: { await completion.value }))
        } catch {
            await ledger.shutdown()
            await completion.value
            throw error
        }
        await ledger.shutdown()
        await completion.value
        #expect(clock.pendingSleepCount == 0)
    }
}
