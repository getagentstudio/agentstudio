import AgentStudioInfrastructure
import AgentStudioSessions
import AgentStudioTestSupport
import AppKit
import Foundation
import Testing

@testable import AgentStudio
@testable import AgentStudioCore

extension PaneContextUIRoundFramesTests {
    @Test(
        "Capture a terminal-owned prompt in the mounted native Messages popover",
        .enabled(if: ProcessInfo.processInfo.environment["AGENTSTUDIO_UI_ROUND_OUTPUT_DIR"] != nil))
    func renderProviderPromptFrame() async throws {
        installTestCoreAtomsIfNeeded()
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let fixture = try await CompositionFactoryFixture.make()
        var mounted: PaneContextPreparedNativeHost?
        do {
            let signal = SessionProviderSignal.elicitation(
                id: "layout-provider-prompt", summary: "Which credential should I use for the release build?")
            let result = try await fixture.composition.ingestion.submitHook(
                .init(
                    paneId: fixture.ownerId.uuid, providerIdentifier: "codex", providerVersion: "9.9.9",
                    sessionId: "layout-provider-prompt", eventName: signal.name, turnId: nil, signal: signal,
                    recordId: UUIDv7.generate(), admittedAt: fixture.now, chain: TestMainAgentChain.observation))
            guard case .committed = result else { throw ProviderPromptFrameFailure.notCommitted }
            await fixture.composition.presentationLane.publishPending()
            let bridge = PopoverOwnerFactBridge()
            let clock = TestPushClock(pendingSleepFactSink: bridge.observeClock)
            let time = PaneContextTestTime(clock: clock)
            let host = PaneContextPreparedNativeHost(
                fixture: fixture,
                entry: .messagesAction(PaneContextPopoverControlProjection.controls().messages, target: .top),
                clock: clock, wallNow: { time.now }, bridge: bridge)
            mounted = host
            host.native.window.appearance = NSAppearance(named: .darkAqua)
            try await host.open()
            try await host.bodyLayoutsPrepared()
            try await host.rendered()
            let panel = try #require(host.native.find("pane-context.popover-panel") as? NSView)
            try applyLocalView(panel)
            #expect(panel.bounds.width == AppStyles.Components.PaneContext.messagesPopoverIdealWidth)
            let scope = "\(fixture.ownerId.uuid).0"
            let guidance = try #require(
                host.native.find("pane-context.provider-prompt-guidance." + scope) as? any NSAccessibilityProtocol)
            let age = try #require(
                host.native.find("pane-context.provider-prompt-age." + scope) as? any NSAccessibilityProtocol)
            #expect(guidance.accessibilityLabel() == "Answer in the agent's terminal")
            #expect(guidance.accessibilityRole() == .staticText)
            #expect(guidance.accessibilityFrame().width > 0)
            #expect(abs(guidance.accessibilityFrame().midY - age.accessibilityFrame().midY) <= 3)
            #expect(!host.native.labels().contains("Submit"))
            try save(panel, name: "provider-prompt-480", opaqueBackground: .windowBackgroundColor)
            try await host.close()
            mounted = nil
            try await fixture.close()
        } catch {
            try? await mounted?.close()
            try? await fixture.close()
            throw error
        }
    }
}

private enum ProviderPromptFrameFailure: Error { case notCommitted }
