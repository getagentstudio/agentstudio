import AgentStudioProgrammaticControl
import Foundation
import Testing

@Suite("Agent help eligibility preservation")
struct IPCAgentHelpEligibilityTests {
    @Test("every entry factory preserves the complete current eligibility table including legacy nil values")
    func entryFactoriesPreserveCurrentEligibility() throws {
        let index = IPCBuiltInMethodIndex()
        let inputs = IPCBuiltInMethodCatalogTestFixture.makeInputs()
        #expect(Set(index.entries.map(\.name)) == Set(Self.expected.keys))
        for entry in index.entries {
            let baseline = try #require(Self.expected[entry.name])
            let descriptor = try entry.makeRepresentation(inputs: inputs).erasedDescriptor
            #expect(entry.agentEligibility == baseline.declaredValue, "entry: \(entry.name)")
            #expect(descriptor.metadata.agentEligibility == baseline.declaredValue, "method: \(entry.name)")
        }
    }

    /// Literal source-grounded oracle, never generated from the value under test.
    private static let expected: [String: ExistingEligibility] = [
        "actions.run": .anyTarget,
        "actions.status": .anyTarget,
        "auth.claimLocalSession": .legacy,
        "auth.login": .legacy,
        "auth.status": .legacy,
        "bridge.diff.collapseFile": .notYetAllowed,
        "bridge.diff.expandFile": .notYetAllowed,
        "bridge.diff.getPackage": .notYetAllowed,
        "bridge.diff.load": .notYetAllowed,
        "bridge.diff.refresh": .notYetAllowed,
        "bridge.diff.renderState": .notYetAllowed,
        "bridge.diff.scrollToFile": .notYetAllowed,
        "bridge.diff.selectFile": .notYetAllowed,
        "bridge.fileTree.revealPath": .notYetAllowed,
        "bridge.fileTree.search": .notYetAllowed,
        "bridge.fileTree.setFilter": .notYetAllowed,
        "bridge.fileView.getContent": .notYetAllowed,
        "bridge.fileView.open": .notYetAllowed,
        "bridge.fileView.showMarkdownPreview": .notYetAllowed,
        "bridge.telemetry.flush": .notYetAllowed,
        "bridge.telemetry.snapshot": .notYetAllowed,
        "drawer.addPane": .ownPane,
        "drawer.browse": .anyTarget,
        "drawer.toggle": .notYetAllowed,
        "events.subscribe": .legacy,
        "events.unsubscribe": .legacy,
        "native.request.ask": .providerSession,
        "native.session.event": .providerSession,
        "pane.close": .ownPane,
        "pane.context.get": .ownPane,
        "pane.current": .anyTarget,
        "pane.focus": .notYetAllowed,
        "pane.line.set": .ownPane,
        "pane.list": .anyTarget,
        "pane.message.ask": .ownPane,
        "pane.message.changes": .ownPane,
        "pane.message.send": .ownPane,
        "pane.message.withdraw": .ownPane,
        "pane.restore": .anyTarget,
        "pane.snapshot": .ownPane,
        "pane.split": .notYetAllowed,
        "pane.start": .anyTarget,
        "pane.title.set": .ownPane,
        "pane.writer.claimEpoch": .ownPane,
        "session.event": .legacy,
        "session.query": .legacy,
        "session.refusal": .legacy,
        "session.status": .legacy,
        "sidebar.grouping.get": .notYetAllowed,
        "sidebar.surface.get": .notYetAllowed,
        "system.identify": .anyTarget,
        "system.ping": .anyTarget,
        "system.version": .anyTarget,
        "tab.list": .anyTarget,
        "terminal.send": .ownPane,
        "terminal.snapshot": .ownPane,
        "terminal.status": .ownPane,
        "terminal.wait": .ownPane,
        "ui.arrangements.open": .notYetAllowed,
        "ui.commandBar.open": .notYetAllowed,
        "window.current": .anyTarget,
        "window.list": .anyTarget,
        "window.render": .notYetAllowed,
        "window.resize": .notYetAllowed,
        "workspace.current": .anyTarget,
        "workspace.list": .anyTarget,
    ]
}

private enum ExistingEligibility {
    case legacy
    case ownPane
    case anyTarget
    case notYetAllowed
    case providerSession

    var declaredValue: IPCAgentEligibility? {
        switch self {
        case .legacy: nil
        case .ownPane: .ownPane
        case .anyTarget: .anyTarget
        case .notYetAllowed: .notYetAllowed
        case .providerSession: .providerSession
        }
    }
}
