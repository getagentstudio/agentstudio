import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation
import Testing

@testable import AgentStudio
@testable import AgentStudioAppIPC
@testable import AgentStudioCore
@testable import AgentStudioTestSupport

@MainActor
@Suite("Approved terminal action owner", .serialized)
struct ApprovedTerminalActionOwnerTests {
    init() { installTestCoreAtomsIfNeeded() }

    @Test("an approved start runs the requested command in the chosen directory and returns its durable pane")
    func approvedStartLaunchesRealCommandAndNamesDurablePane() async throws {
        try await withFixture { fixture in
            let launch = try fixture.launchRequest(label: "Approved command")
            let prepared = await fixture.actionControl.preparePaneStart(launch.parameters)
            let receipt = try await fixture.approve(
                targets: prepared.targets, correlationId: launch.parameters.correlationId,
                beforeApproval: { prompt in
                    #expect(prompt.actions.count == 1)
                    let action = prompt.actions.first
                    let workspaceSuffix = fixture.workspaceId.uuidString.suffix(8)
                    #expect(action?.destination == "New tab in Workspace Default Workspace · \(workspaceSuffix)")
                    #expect(action?.summary.contains("\"/bin/sh\" \"-c\"") == true)
                    #expect(action?.summary.contains("\"\(launch.argumentWitness)\"") == true)
                    #expect(action?.summary.contains("Working directory · \"\(launch.parameters.cwd)\"") == true)
                    #expect(fixture.store.paneAtom.graphAtom.paneIDs.isEmpty)
                    #expect(fixture.renderer.launchedPaneIDs.isEmpty)
                }, execute: prepared.execute)

            let result = try fixture.decode(receipt, as: IPCPaneStartResult.self)
            let expectedWorkspace = fixture.workspaceId
            guard case .started(let paneId, let tabId, let workspaceId, let label) = result else {
                Issue.record("Approved terminal did not start: \(result)")
                return
            }
            #expect(workspaceId == expectedWorkspace)
            #expect(label == "Approved command")
            #expect(fixture.renderer.launchedPaneIDs == [paneId])
            #expect(fixture.store.tabLayoutAtom.tab(tabId)?.allPaneIds == [paneId])

            let persisted = try #require(fixture.persistedPanes().first { $0.id == paneId })
            #expect(persisted.metadata.launchDirectory?.path == launch.parameters.cwd)
            let live = try #require(fixture.store.paneAtom.pane(paneId)?.terminalState?.zmxSessionID)
            let shell = try await waitForApprovedTerminalCommandToReturn(sessionId: live, zmx: fixture.zmx)
            #expect(shell.leader.pid > 1)
            #expect(Array(shell.arguments.dropFirst()) == ["-i", "-l"])
            let written = try String(contentsOf: launch.proofFile, encoding: .utf8)
            let receiptLines = written.split(separator: "\n", omittingEmptySubsequences: false)
            try #require(receiptLines.count == 3)
            let observedDirectory = URL(fileURLWithPath: String(receiptLines[0]), isDirectory: true)
            #expect(
                observedDirectory.resolvingSymlinksInPath() == launch.workingDirectory.resolvingSymlinksInPath())
            #expect(receiptLines[1] == launch.argumentWitness)
            #expect(receiptLines[2].isEmpty)
        }
    }

    @Test("a reviewed anchor still exists but changing its arrangement skips that start and its dependent")
    func approvedBatchRechecksLivePlacementAndOnlyCommitsIndependentStarts() async throws {
        try await withFixture { fixture in
            let anchor = fixture.store.createPane(title: "Reviewed terminal")
            let tab = Tab(paneId: anchor.id, name: "Reviewed tab")
            fixture.store.appendTab(tab)
            fixture.store.setActiveTab(tab.id)
            let replacement = try #require(fixture.store.createArrangement(name: "Replacement", inTab: tab.id))
            fixture.store.tabLayoutAtom.switchArrangement(to: tab.activeArrangementId, inTab: tab.id)
            let first = try fixture.launchRequest(label: "First")
            let stale = try fixture.launchRequest(
                label: "Stale", placement: .split(targetPaneId: anchor.id, direction: .right))
            let dependent = try fixture.launchRequest(label: "Dependent")
            let last = try fixture.launchRequest(label: "Last")
            let launches = [first, stale, dependent, last]
            var steps: [IPCPreparedActionBatch.Step] = []
            for (offset, launch) in launches.enumerated() {
                let prepared = await fixture.actionControl.preparePaneStart(launch.parameters)
                try #require(prepared.targets.count == 1)
                steps.append(
                    .init(
                        stepIndex: offset + 1, dependsOnStep: offset == 2 ? 2 : nil, action: prepared.batchAction))
            }
            let batch = IPCPreparedActionBatch(steps: steps)

            let receipt = try await fixture.approve(
                targets: batch.targets, correlationId: UUIDv7.generate(),
                beforeApproval: { prompt in
                    let destination = prompt.actions[1].destination
                    #expect(destination.contains("Split right in Workspace Default Workspace"))
                    #expect(destination.contains("Tab Reviewed tab · \(tab.id.uuidString.suffix(8))"))
                    #expect(destination.contains("Pane Reviewed terminal · \(anchor.id.uuidString.suffix(8))"))
                    #expect(fixture.store.paneAtom.graphAtom.paneIDs == [anchor.id])
                    #expect(fixture.renderer.launchedPaneIDs.isEmpty)
                    fixture.store.tabLayoutAtom.switchArrangement(to: replacement, inTab: tab.id)
                    #expect(fixture.store.tabLayoutAtom.tab(tab.id)?.activeArrangementId == replacement)
                    #expect(fixture.store.paneAtom.pane(anchor.id) != nil)
                },
                execute: { await IPCActionBatchExecutor.execute(batch) })

            let entries = try fixture.decode(receipt, as: [IPCActionEntryOutcome].self)
            try #require(entries.count == 4)
            let firstId = try appliedPane(entries[0], label: "First")
            #expect(entries[1] == .skippedStale(targetId: anchor.id.uuidString, reason: .targetStale))
            #expect(entries[2] == .dependencySkipped(dependsOnStep: 2))
            let lastId = try appliedPane(entries[3], label: "Last")
            #expect(fixture.renderer.launchedPaneIDs == [firstId, lastId])
            #expect(fixture.store.paneAtom.graphAtom.paneIDs == [anchor.id, firstId, lastId])
            #expect(Set(try fixture.persistedPanes().map(\.id)) == [anchor.id, firstId, lastId])
            #expect(fixture.store.tabLayoutAtom.tab(tab.id)?.allPaneIds == [anchor.id])
            #expect(fixture.notices.results == [receipt.result])
            let notice = AgentStudioIPCApprovalProjection.notice(.receipt(receipt))
            #expect(notice.correlationId == receipt.correlationId)
            #expect(notice.title == "4 action results")
            #expect(
                notice.entries == [
                    "Step 1 · Applied · Started First",
                    "Step 2 · Skipped stale · Target changed · …\(anchor.id.uuidString.suffix(8))",
                    "Step 3 · Dependency skipped · Depends on step 2",
                    "Step 4 · Applied · Started Last",
                ])
        }
    }

    private func appliedPane(_ entry: IPCActionEntryOutcome, label: String) throws -> UUID {
        if case .applied(let summary, let paneId) = entry {
            #expect(summary == "Started \(label)")
            return try #require(paneId)
        }
        Issue.record("Expected \(label) to start, got \(entry)")
        throw ApprovedTerminalTestFailure.unexpectedReceipt
    }

    func withFixture(
        resolveColdResume: ColdResumePlanResolution? = nil,
        _ operation: (ApprovedTerminalOwnerFixture) async throws -> Void
    ) async throws {
        let zmx = try await ResumeEvidenceZmxEnvironment.make()
        var fixture: ApprovedTerminalOwnerFixture?
        var bodyError: (any Error)?
        do {
            let owner = try ApprovedTerminalOwnerFixture(zmx: zmx, resolveColdResume: resolveColdResume)
            fixture = owner
            try await operation(owner)
        } catch {
            bodyError = error
        }
        await fixture?.finish()
        do {
            try await zmx.close()
        } catch {
            if bodyError == nil { throw error }
            Issue.record("Owned terminal cleanup also failed: \(error)")
        }
        if let bodyError { throw bodyError }
    }
}

enum ApprovedTerminalTestFailure: Error {
    case unexpectedReceipt
    case commandProcessRetired
    case commandStateUnavailable
}
