import AgentStudioCore
import AgentStudioSessions
import Foundation
import Testing

@testable import AgentStudio
@testable import AgentStudioRepoExplorer

@MainActor
@Suite("Pane status reconciliation", .serialized)
struct PaneStatusReconciliationProjectorTests {
    @Test("CLI status publishes before hooks, then yields to verified identity")
    func verifiedHookSupersedesLaunch() async throws {
        let fixture = Fixture()
        let provider = try BridgeAgentProviderName("claude")

        fixture.projector.submitLaunch("Launch label", for: fixture.pane)
        await fixture.projector.publishPendingTerminalStatus()
        #expect(fixture.display?.runtimeStatus?.title == "Launch label")
        #expect(fixture.display?.runtimeStatus?.line?.text == "Starting")
        #expect(fixture.sidebarStatusText(nil) == "Starting")

        await fixture.projector.receiveSessionStatus([
            fixture.pane: .set(.init(status: .working(.active), evidence: .unverified))
        ])
        await fixture.projector.publishPendingTerminalStatus()
        #expect(fixture.display?.runtimeStatus?.title == "Launch label")
        #expect(fixture.display?.runtimeStatus?.line?.text == "Starting")

        let verified = PaneAgentStatusPresentation(status: .idle(.ready), evidence: .verifiedLive, provider: provider)
        await fixture.projector.receiveSessionStatus([fixture.pane: .set(verified)])
        fixture.projector.submitLaunchOutcome(.handedOff, for: fixture.pane)
        await fixture.projector.publishPendingTerminalStatus()
        #expect(fixture.display?.runtimeStatus?.title == "claude")
        #expect(fixture.display?.runtimeStatus?.line == nil)
        #expect(fixture.cardStatusText(verified) == "Idle · ready")
        #expect(fixture.sidebarStatusText(verified) == "Idle · ready")
        await fixture.projector.shutdown()
    }

    @Test("Recovery warnings take precedence on the card and preserve context through healthy handoff")
    func recoveryLifecyclePreservesContext() async {
        let fixture = Fixture()
        let existing = fixture.contextDisplay(title: "Agent title", unreadCount: 3)
        let updated = fixture.contextDisplay(title: "New agent title", unreadCount: 2)
        let verified = PaneAgentStatusPresentation(status: .working(.active), evidence: .verifiedLive)
        let stages: [(PaneRestorePresentationPhase, String)] = [
            (.incompatibleDaemon, "Incompatible daemon"), (.restoring, "Restoring"), (.restoreFailed, "Restore failed"),
        ]

        fixture.mailbox.offer(existing, for: fixture.pane)
        for (phase, label) in stages {
            fixture.projector.submitRestorePhase(phase, for: fixture.pane)
            await fixture.projector.publishPendingTerminalStatus()
            #expect(fixture.display?.runtimeStatus?.line?.text == label)
            #expect(fixture.cardStatusText(verified) == label)
            #expect(fixture.sidebarStatusText(verified) == label)
        }

        fixture.mailbox.offer(updated, for: fixture.pane)
        await fixture.projector.publishPendingTerminalStatus()
        #expect(fixture.display?.agentTitle == "New agent title")
        #expect(fixture.display?.runtimeStatus?.line?.text == "Restore failed")

        fixture.projector.submitRestorePhase(.restoring, for: fixture.pane)
        await fixture.projector.publishPendingTerminalStatus()
        fixture.projector.submitRestorePhase(ColdStartOutcome.handedOff.restorePresentationPhase, for: fixture.pane)
        await fixture.projector.publishPendingTerminalStatus()
        #expect(fixture.display == updated)
        #expect(fixture.cardStatusText(verified) == "Working")
        #expect(fixture.sidebarStatusText(verified) == "Working")

        fixture.projector.retire(fixture.pane)
        await fixture.projector.publishPendingTerminalStatus()
        #expect(fixture.display == nil)
        await fixture.projector.shutdown()
    }

    @MainActor
    private struct Fixture {
        let pane = PaneId.generateUUIDv7()
        let atom: PaneContextPresentationAtom
        let mailbox: PaneContextPublicationMailbox
        let projector: PaneStatusReconciliationProjector

        init() {
            let atom = PaneContextPresentationAtom()
            let mailbox = PaneContextPublicationMailbox(isPresent: { _ in true })
            let lane = PaneContextPublicationLane(mailbox: mailbox, sink: { atom.apply($0) })
            self.atom = atom
            self.mailbox = mailbox
            projector = PaneStatusReconciliationProjector(publicationLane: lane, isPresent: { _ in true })
        }

        var display: PaneContextDisplay? { atom.value(for: pane) }

        func contextDisplay(title: String, unreadCount: Int) -> PaneContextDisplay {
            let counts = PaneMessageCounts(
                kinds: .init(failure: 0, needsYou: 0, done: 0, info: unreadCount), newestOpenBlockingAskId: nil)
            return .init(
                revision: .init(1), agentTitle: title, agentLine: nil, own: counts, includingDrawers: counts,
                pullRequests: .notApplicable)
        }

        func cardStatusText(_ verified: PaneAgentStatusPresentation) -> String? {
            let input = PaneManagementIdentityCapture.LineInput(
                paneId: pane.uuid, terminalTitle: "Terminal", cwd: nil, shellExecutablePath: nil,
                agentTitle: display?.agentTitle, note: nil, isDrawer: false, agentLine: nil,
                sessionPresentation: verified, contextDisplay: display)
            let model = CardProjection.shape(input, now: .distantPast, information: .init(lines: []))
            return model.statusChip?.text
        }

        func sidebarStatusText(_ verified: PaneAgentStatusPresentation?) -> String? {
            let variants = RepoExplorerPaneRowVariants.make(
                title: display?.presentationTitle ?? "Terminal", sessionPresentation: verified,
                runtimeStatus: display?.runtimeStatus?.line, now: .distantPast)
            return variants.compact.statusLine?.text
        }
    }
}
