import AgentStudioCore
import AgentStudioRepoExplorer
import AgentStudioSharedComponents

enum PaneContextPopoverControlProjection {
    nonisolated static func controls() -> PaneContextPopoverControls {
        PaneContextPopoverControls(
            messages: control(.showPaneMessages, identifier: "pane-context.messages"),
            showDetails: control(.showPaneMessageDetails, identifier: "pane-context.message-details"),
            closeDetails: control(.closePaneMessageDetails, identifier: "pane-context.close-message-details"),
            chooseOption: control(.choosePaneMessageOption, identifier: "pane-context.choose-option"),
            requiredField: control(.paneMessageRequiredField, identifier: "pane-context.required"),
            filter: control(.filterPaneMessages, identifier: "pane-context.filter"),
            filters: [nil, MessageKind.needsYou, .failure, .done, .info].map {
                control(
                    .filterPaneMessageKind($0),
                    identifier: "pane-context.filter." + ($0.map { String(describing: $0) } ?? "all"))
            } + [control(.filterResolvedPaneMessages(count: 0), identifier: "pane-context.filter.resolved")],
            submit: control(.submitPaneMessageAnswer, identifier: "pane-context.submit"),
            dismiss: control(.dismissPaneMessage, identifier: "pane-context.dismiss"),
            dismissAllNotices: compactControl(.dismissAllPaneNotices, identifier: "pane-context.dismiss-all-notices"),
            clearResolved: control(.clearResolvedPaneMessage, identifier: "pane-context.clear-resolved"),
            clearAllResolved: control(.clearAllResolvedPaneMessages, identifier: "pane-context.clear-all-resolved"),
            goToPane: compactControl(.goToMessagePane, identifier: "pane-context.go-to-pane"),
            openFile: control(.openPaneMessageFile, identifier: "pane-context.open-file"),
            openPullRequest: control(.openPaneMessagePullRequest, identifier: "pane-context.open-pull-request"),
            moreMessages: control(.loadMorePaneMessages, identifier: "pane-context.more-messages"),
            moreSources: control(.loadMoreMessageSources, identifier: "pane-context.more-sources"))
    }

    nonisolated static func control(_ action: LocalActionSpec, identifier: String) -> PaneContextControlModel {
        let spec = action.actionSpec
        return PaneContextControlModel(
            identifier: identifier, label: spec.label, icon: icon(spec.icon),
            tooltip: spec.controlTooltipRenderValue(provenance: .localAction(rawValue: spec.label)),
            accessibilityLabel: spec.label, accessibilityHelp: spec.helpText)
    }

    nonisolated static func compactControl(_ action: LocalActionSpec, identifier: String) -> PaneContextControlModel {
        let spec = action.actionSpec
        return PaneContextControlModel(
            identifier: identifier, label: action.compactControlLabel, icon: icon(spec.icon),
            tooltip: spec.controlTooltipRenderValue(provenance: .localAction(rawValue: spec.label)),
            accessibilityLabel: spec.label, accessibilityHelp: spec.helpText)
    }

    nonisolated static func icon(_ icon: CommandIcon) -> PaneContextControlModel.Icon {
        switch icon {
        case .system(let symbol): .system(symbol.rawValue)
        case .octicon(let symbol): .octicon(symbol.rawValue)
        }
    }

}
