import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestSupport
import Foundation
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
        let clock = TestPushClock()
        let displaysDate = Date(timeIntervalSince1970: 1_700_000_000)
        let ledger = IPCTimedGrantLedger(clock: clock, wallNow: { displaysDate })
        let workspaceId = UUIDv7.generate()
        do {
            clock.advance(by: .seconds(47))
            let issued = try await ledger.mintTimedGrant(
                claim: nil, originPaneId: nil, requesterLabel: "Local CLI", scope: .workspace(workspaceId))
            #expect(issued.grant.grantedAt == displaysDate)
            #expect(issued.grant.expiresAt == displaysDate.addingTimeInterval(300))
            clock.advance(by: .seconds(299))
            #expect(await ledger.authenticate(token: issued.token, claim: nil)?.grant == issued.grant)
            clock.advance(by: .seconds(1))
            #expect(await ledger.authenticate(token: issued.token, claim: nil) == nil)
            #expect(!(await ledger.hasActiveGrant(for: issued.grant.sessionKey, workspaceIds: [workspaceId])))
            #expect(await ledger.activeGrants().isEmpty)
        } catch {
            await ledger.shutdown()
            throw error
        }
        await ledger.shutdown()
        #expect(clock.pendingSleepCount == 0)
    }
}
