import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioSharedComponents
import AgentStudioTestSupport
import AppKit
import Observation
import SwiftUI
import Testing

@testable import AgentStudio

extension AgentApprovalToolbarTests {
    @MainActor @Observable
    fileprivate final class SplitMenuInputs {
        var choices: [PaneContextSplitCommitChoice<Int>] = [
            .init(id: 300, label: "5 min", isSelected: true),
            .init(id: 900, label: "15 min", isSelected: false),
        ]
        var callbackGeneration = 0
        var isEnabled = true
        var selections: [String] = []
    }

    private struct SplitMenuContent: View {
        let inputs: SplitMenuInputs
        let loader: OcticonLoader
        let review: AskFormModel.TimedApprovalReview

        var body: some View {
            let generation = inputs.callbackGeneration
            PaneContextSplitCommitButton(
                review.allowForWindow, menuControl: review.durationMenu, scope: review.scope,
                octiconLoader: loader, choices: inputs.choices, onPrimary: {},
                onSelectChoice: { inputs.selections.append("\(generation):\($0)") }
            )
            .disabled(!inputs.isEnabled)
        }
    }

    @Test("Native split menu reuses its image and snapshots each opening's choices and action")
    func splitMenuUpdatesKeepOpenedActions() async throws {
        let review = AgentApprovalControl.review(scope: UUIDv7.generate().uuidString, selectedWindow: .fiveMinutes)
        let inputs = SplitMenuInputs()
        let native = PaneContextNativePopoverWindow(
            preparedRoot: AnyView(SplitMenuContent(inputs: inputs, loader: makeTestOcticonLoader(), review: review)),
            viewportWidth: 400, viewportHeight: 100)
        do {
            native.layout()
            let menu = try #require(
                native.find(review.allowForWindow.identifier(in: review.scope) + ".menu")
                    as? PaneContextSplitMenuButtonView<Int>)
            let originalImage = try #require(menu.image)
            let openedBeforeUpdate = menu.makeChoiceMenu()
            #expect(openedBeforeUpdate.items.map(\.state) == [.on, .off])

            inputs.callbackGeneration = 1
            native.layout()
            #expect(menu.image === originalImage)
            inputs.choices = [
                .init(id: 300, label: "5 min", isSelected: false),
                .init(id: 900, label: "15 min", isSelected: true),
            ]
            native.layout()
            let selectedMenu = menu.makeChoiceMenu()
            #expect(selectedMenu.items.map(\.state) == [.off, .on])
            #expect(menu.image === originalImage)
            openedBeforeUpdate.performActionForItem(at: 1)
            selectedMenu.performActionForItem(at: 1)
            #expect(inputs.selections == ["0:900", "1:900"])
            inputs.isEnabled = false
            native.layout()
            #expect(!menu.isEnabled)
            #expect(menu.makeChoiceMenu().items.allSatisfy { !$0.isEnabled })
            #expect(!menu.accessibilityPerformPress())
        } catch {
            try? await native.close()
            throw error
        }
        try await native.close()
    }

    @Test(
        "Timed approval actions retain their full native bounds and independent hit targets",
        arguments: IPCActionTimedGrantPolicy.WindowOption.allCases, [false, true]
    )
    func approvalReviewFitsIntrinsicWidth(
        window: IPCActionTimedGrantPolicy.WindowOption, roomy: Bool
    ) async throws {
        let scope = UUIDv7.generate().uuidString
        let loader = makeTestOcticonLoader()
        let review = AgentApprovalControl.review(scope: scope, selectedWindow: window)
        var submitted: [AskFormModel.TimedApprovalSelection] = []
        var callerVisits = 0
        let form = AskAnswerForm.approvalReview(
            review, denialReason: .constant(""), octiconLoader: loader,
            onDecision: { submitted.append($0) }, grantScope: { EmptyView() },
            leadingAction: {
                PaneContextActionButton(
                    AgentApprovalControl.toCallerPane.presentation, role: .utility(loader), scope: scope
                ) { callerVisits += 1 }
            })
        let native = PaneContextNativePopoverWindow(
            preparedRoot: AnyView(form), viewportWidth: roomy ? 496 : 376, viewportHeight: 144)
        do {
            native.layout()
            let content = try #require(native.window.contentView)
            let viewport = native.window.convertToScreen(content.convert(content.bounds, to: nil))
            let caller = try controlFrame(.toCallerPane, scope: scope, native: native)
            let deny = try controlFrame(.deny, scope: scope, native: native)
            let once = try controlFrame(.approveOnce, scope: scope, native: native)
            let primary = try controlFrame(.allowForWindow, scope: scope, native: native)
            let menuButton = try #require(
                native.find(review.allowForWindow.identifier(in: scope) + ".menu")
                    as? PaneContextSplitMenuButtonView<Int>)
            let menu = menuButton.accessibilityFrame()
            #expect(!menuButton.isHiddenOrHasHiddenAncestor)
            #expect(
                menuButton.bounds.width >= AppStyles.General.Button.compact,
                "Native Menu region is only \(menuButton.bounds.width) pt wide")
            #expect(menuButton.bounds.height >= AppStyles.General.Button.compact)
            #expect(menuButton.accessibilityRole() == .menuButton)
            #expect(menuButton.accessibilityLabel() == review.durationMenu.accessibilityLabel)
            let choicesMenu = menuButton.makeChoiceMenu()
            #expect(choicesMenu.items.map(\.title) == review.windowChoices.map(\.label))
            #expect(choicesMenu.items.map(\.state) == review.windowChoices.map { $0.isSelected ? .on : .off })
            let alternative = try #require(review.windowChoices.firstIndex { !$0.isSelected })
            for frame in [caller, deny, once, primary, menu] {
                #expect(!frame.isEmpty)
                #expect(viewport.insetBy(dx: -1, dy: -1).contains(frame))
            }
            #expect(primary.maxX <= menu.minX + 1)
            #expect(deny.maxX <= once.minX + 1)
            #expect(once.maxX <= primary.minX + 1)
            #expect(abs(deny.midY - primary.midY) <= 2)
            #expect(abs(primary.midY - menu.midY) <= 2)
            if roomy {
                #expect(abs(caller.midY - primary.midY) <= 2)
            } else {
                #expect(caller.minY >= primary.maxY)
            }
            try native.press(AgentApprovalControl.toCallerPane.presentation.identifier(in: scope))
            try native.press(review.deny.identifier(in: scope))
            try native.press(review.approveOnce.identifier(in: scope))
            try native.press(review.allowForWindow.identifier(in: scope))
            #expect(callerVisits == 1)
            #expect(submitted == [.deny, .approveOnce, .allowForWindow(durationSeconds: window.durationSeconds)])
            choicesMenu.performActionForItem(at: alternative)
            #expect(
                submitted == [
                    .deny, .approveOnce, .allowForWindow(durationSeconds: window.durationSeconds),
                    .allowForWindow(durationSeconds: review.windowChoices[alternative].durationSeconds),
                ])
        } catch {
            try? await native.close()
            throw error
        }
        try await native.close()
    }

    private func controlFrame(
        _ control: AgentApprovalControl, scope: String, native: PaneContextNativePopoverWindow
    ) throws -> NSRect {
        let view = try #require(
            native.find(control.presentation.identifier(in: scope)) as? any NSAccessibilityProtocol)
        return view.accessibilityFrame()
    }
}
