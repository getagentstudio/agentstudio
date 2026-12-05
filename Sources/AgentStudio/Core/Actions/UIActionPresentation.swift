import AgentStudioInfrastructure
import AgentStudioSharedComponents
import Foundation

package struct ActionSpec: Equatable, Sendable {
    package let label: String
    package let helpText: String
    package let icon: CommandIcon

    package init(label: String, helpText: String, icon: CommandIcon) {
        self.label = label
        self.helpText = helpText
        self.icon = icon
    }
}

extension ActionSpec {
    func controlTooltipSource(
        provenance: CommandDisplayProvenance,
        textOverride: String? = nil,
        shortcutText: ShortcutDisplayText? = nil
    ) -> ControlTooltipSource {
        .display(
            CommandDisplayDescriptor(
                provenance: provenance,
                label: label,
                helpText: helpText,
                compactTooltipText: textOverride,
                shortcutDisplayText: shortcutText
            ))
    }

    package func controlTooltipRenderValue(
        provenance: CommandDisplayProvenance,
        textOverride: String? = nil,
        shortcutText: ShortcutDisplayText? = nil
    ) -> ControlTooltipRenderValue {
        ControlTooltipResolver.resolve(
            controlTooltipSource(
                provenance: provenance,
                textOverride: textOverride,
                shortcutText: shortcutText
            ))
    }

    func controlToolTip(
        textOverride: String? = nil,
        shortcutText: ShortcutDisplayText? = nil
    ) -> String {
        controlTooltipRenderValue(
            provenance: .localAction(rawValue: label),
            textOverride: textOverride,
            shortcutText: shortcutText
        ).text
    }
}

extension KeyBinding {
    var displayText: ShortcutDisplayText {
        ShortcutDisplayText(value: displayString)
    }

    package var displayString: String {
        var keys: [String] = []
        if modifiers.contains(.command) { keys.append("⌘") }
        if modifiers.contains(.shift) { keys.append("⇧") }
        if modifiers.contains(.option) { keys.append("⌥") }
        if modifiers.contains(.control) { keys.append("⌃") }
        keys.append(displayKey)
        return keys.joined()
    }

    private var displayKey: String {
        key.count == 1 ? key.uppercased() : key
    }
}

package enum LocalActionSpec {
    case goToMessagePane
    case sidebarPaneBranch
    case sidebarPaneNote
    case sidebarPaneDrawer
    case showPaneAgentLine
    case paneSessionStatus(AgentSessionStatus)
    case compactPaneSessionStatus(AgentSessionStatus)
    case paneAgentConnectionIssue(AgentConnectionRefusalReason)
    case showPaneMessages
    case showPaneMessageKind(MessageKind)
    case paneMessageAsk
    case submitPaneMessageAnswer
    case approvePaneMessage
    case denyPaneMessage
    case paneMessageApprovalReason
    case showPaneMessagesFromCard
    case answerPaneMessage
    case selectPaneMessageChoice(AskChoice)
    case dismissPaneMessage
    case dismissAllPaneNotices
    case clearResolvedPaneMessage
    case clearAllResolvedPaneMessages
    case openPaneMessageFile
    case openPaneMessagePullRequest
    case loadMorePaneMessages
    case loadMoreMessageSources
    case showPaneMessageDetails
    case closePaneMessageDetails
    case choosePaneMessageOption
    case paneMessageRequiredField
    case filterPaneMessages
    case filterPaneMessageKind(MessageKind?)
    case filterPaneMessageCount(kind: MessageKind, count: Int)
    case filterResolvedPaneMessages(count: Int)
    case paneMessageFilterNoneSelected
    case paneMessageFilterNoLoadedContent
    case paneMessageFilterEmpty(kinds: [MessageKind], includesResolved: Bool = false)

    case quickOpen
    case commandPalette
    case goToPane
    case createNewInTab
    case createNewInPane
    case openInEditorMenu
    case goToTerminal
    case openInCursor
    case openInVSCode
    case revealInFinder
    case copyPath
    case copyPaneId
    case copySessionId
    case revealDataLocationInFinder
    case clearFilter
    case refreshWorktrees
    case chooseFolderToScan
    case openAllInTabs
    case extractPaneToNewTab
    case movePaneToTabMenu
    case openGitHubInNewTab
    case arrangements
    case arrangementOtherGroup
    case arrangementAgentProvider(BridgeAgentProviderName)
    case arrangementTerminalPrompt
    case arrangementTerminalOnlyZoom
    case arrangementPaneKind(PaneContent, repositoryLinked: Bool)
    case arrangementPaneStatusMark(StatusLine.Kind?)
    case arrangementPaneVisibility
    case arrangementValueUnavailable
    case arrangementDataReadout(String)
    case addTerminalToTab
    case showArrangements
    case saveCurrentLayoutAsArrangement
    case showPane
    case hidePane
    case addDrawerTerminal
    case browserBack
    case browserForward
    case browserStop
    case browserReload
    case browserHome
    case browserCloseTab
    case browserAddFavorite
    case browserRemoveFavorite
    case emptyTerminal
    case openRepoWorktree
    case forkThisWorktree
    case renameArrangement
    case deleteArrangement
    case addFavorite
    case clearAllHistory
    case inboxNoNotifications
    case groupInboxNotifications
    case deleteInboxNotifications
    case showRepoExplorerOrganization
    case sortRepoExplorerItems
    case groupRepoExplorerWorktrees
    case subgroupRepoExplorerWorktrees
    case noRepoExplorerSubgroups
    case cancel
    case add
    case rename
    case openPaneLocationInFinder
    case openPaneLocationInBookmarkedEditor
    case openPaneLocationInEditorMenu
    case toggleDrawer(isExpanded: Bool)
    case addDrawerPane
    case previewPane

    package var actionSpec: ActionSpec {
        switch self {
        case .arrangementOtherGroup:
            return ActionSpec(label: "Other", helpText: "Panes without a linked worktree", icon: .system(.folder))
        case .arrangementAgentProvider(let provider):
            let label: String
            switch provider.value {
            case "claude-code": label = "Claude"
            case "codex": label = "Codex"
            case "cursor": label = "Cursor"
            default: label = provider.value
            }
            return ActionSpec(label: label, helpText: label, icon: .system(.terminal))
        case .arrangementTerminalPrompt:
            return ActionSpec(label: ">_", helpText: "Terminal pane", icon: .system(.terminal))
        case .arrangementTerminalOnlyZoom:
            return ActionSpec(
                label: "Pane Zoom", helpText: "Zoom is for terminal panes", icon: .system(.squareArrowTriangle4Outward))
        case .arrangementPaneKind(let content, let repositoryLinked):
            switch content {
            case .terminal:
                return ActionSpec(
                    label: "Terminal", helpText: "Terminal pane",
                    icon: repositoryLinked ? .octicon(.gitWorktree) : .system(.terminal))
            case .bridgePanel:
                return ActionSpec(label: "Bridge", helpText: "Bridge review pane", icon: .octicon(.gitBranch))
            case .webview:
                return ActionSpec(label: "Browser", helpText: "Browser pane", icon: .system(.globe))
            case .codeViewer:
                return ActionSpec(label: "Code", helpText: "Code viewer pane", icon: .octicon(.codeSquare))
            case .unsupported:
                return ActionSpec(label: "Pane", helpText: "Unsupported pane", icon: .system(.squareSplit2x1))
            }
        case .arrangementPaneVisibility:
            return ActionSpec(
                label: "Pane Visibility", helpText: "Manage panes in this arrangement", icon: .system(.rectangle3Group))
        case .arrangementPaneStatusMark(let kind):
            let filled = kind == .needsYou || kind == .working || kind == .monitoring || kind == .failed
            return ActionSpec(
                label: "Pane status", helpText: "Pane status", icon: .system(filled ? .circleFill : .circle))
        case .arrangementValueUnavailable:
            return ActionSpec(label: "—", helpText: "No authoritative value available", icon: .system(.circle))
        case .arrangementDataReadout(let text):
            return ActionSpec(label: text, helpText: text, icon: .system(.infoCircle))
        case .sidebarPaneBranch:
            return ActionSpec(label: "Branch", helpText: "Pane worktree branch", icon: .octicon(.gitBranch))
        case .sidebarPaneNote:
            return ActionSpec(label: "Pane note", helpText: "Pane note", icon: .system(.longTextPageAndPencil))
        case .sidebarPaneDrawer:
            return ActionSpec(label: "Drawer", helpText: "Drawer pane", icon: .system(.rectangleBottomhalfFilled))
        case .showPaneAgentLine:
            return PaneContextLineActionSpecs.agentLine
        case .paneAgentConnectionIssue(let reason):
            return PaneContextLineActionSpecs.connectionIssue(reason)
        case .paneSessionStatus(let status):
            return PaneContextLineActionSpecs.sessionStatus(status)
        case .compactPaneSessionStatus(let status):
            return PaneContextLineActionSpecs.compactSessionStatus(status)
        case .goToMessagePane:
            return ActionSpec(label: "Go to pane", helpText: "Focus this message's pane", icon: .system(.terminal))
        case .showPaneMessages:
            return ActionSpec(label: "Messages", helpText: "Show this pane's messages", icon: .system(.bell))
        case .showPaneMessageKind(let kind):
            let messages = Self.showPaneMessages.actionSpec
            let icon: CommandIcon =
                switch kind {
                case .failure: .system(.xmark)
                case .needsYou: .system(.flag)
                case .done: .system(.checkmark)
                case .info: .system(.infoCircle)
                }
            return ActionSpec(label: messages.label, helpText: messages.helpText, icon: icon)
        case .paneMessageAsk:
            return ActionSpec(label: "Ask", helpText: "Ask", icon: .system(.questionmark))
        case .submitPaneMessageAnswer:
            return ActionSpec(label: "Submit", helpText: "Submit this answer", icon: .system(.checkmarkCircle))
        case .approvePaneMessage:
            return ActionSpec(label: "Approve", helpText: "Approve", icon: .system(.checkmark))
        case .denyPaneMessage:
            return ActionSpec(label: "Deny", helpText: "Deny", icon: .system(.xmark))
        case .paneMessageApprovalReason:
            return ActionSpec(label: "Reason (optional)", helpText: "Reason (optional)", icon: .system(.docText))
        case .showPaneMessagesFromCard:
            return ActionSpec(
                label: "Show messages", helpText: Self.showPaneMessages.actionSpec.helpText, icon: .system(.bell))
        case .selectPaneMessageChoice(let choice):
            let label = PaneContextChoiceDisplay.label(choice.label)
            return ActionSpec(label: label, helpText: "Select \(label)", icon: .system(.checkmarkCircle))
        case .answerPaneMessage:
            return ActionSpec(label: "Answer", helpText: "Answer this message", icon: .system(.checkmarkCircle))
        case .dismissPaneMessage:
            return ActionSpec(
                label: "Dismiss", helpText: "Dismiss this message; hand a blocking ask back to the provider",
                icon: .system(.xmarkCircle))
        case .dismissAllPaneNotices:
            return ActionSpec(
                label: "Dismiss all notices",
                helpText: "Dismiss all notices in this pane and its drawer panes; asks stay open",
                icon: .system(.trash))
        case .clearResolvedPaneMessage:
            return ActionSpec(
                label: "Clear resolved message", helpText: "Hide this resolved message from history",
                icon: .system(.xmarkCircle))
        case .clearAllResolvedPaneMessages:
            return ActionSpec(
                label: "Clear resolved",
                helpText:
                    "Hide resolved messages in this pane and its drawer panes; keep outstanding questions and notices",
                icon: .system(.trash))
        case .openPaneMessageFile:
            return ActionSpec(label: "Open file", helpText: "Open this message's file", icon: .system(.docText))
        case .openPaneMessagePullRequest:
            return ActionSpec(
                label: "Open pull request", helpText: "Open this pull request", icon: .octicon(.gitPullRequest))
        case .loadMorePaneMessages:
            return ActionSpec(
                label: "More messages", helpText: "Load more messages from this pane", icon: .system(.chevronDown))
        case .loadMoreMessageSources:
            return ActionSpec(
                label: "More panes", helpText: "Load messages from more drawer panes", icon: .system(.chevronDown))
        case .showPaneMessageDetails:
            return ActionSpec(label: "Details", helpText: "Show the full content", icon: .system(.chevronRight))
        case .closePaneMessageDetails:
            return ActionSpec(label: "Close details", helpText: "Close the details panel", icon: .system(.xmarkCircle))
        case .choosePaneMessageOption:
            return ActionSpec(label: "Choose…", helpText: "Choose an answer", icon: .system(.chevronDown))
        case .paneMessageRequiredField:
            return ActionSpec(label: "required", helpText: "required", icon: .system(.asterisk))
        case .filterPaneMessages:
            return ActionSpec(
                label: "Filter", helpText: "Filter messages", icon: .system(.line3HorizontalDecreaseCircle))
        case .filterPaneMessageCount(let kind, let count):
            let type = Self.filterPaneMessageKind(kind).actionSpec
            let label = type.label + ", " + String(count)
            return ActionSpec(label: label, helpText: type.label, icon: type.icon)
        case .filterResolvedPaneMessages(let count):
            return ActionSpec(label: "Resolved, \(count)", helpText: "Resolved messages", icon: .system(.clock))
        case .paneMessageFilterNoneSelected:
            return ActionSpec(
                label: "Select at least one filter", helpText: "Select at least one filter",
                icon: .system(.line3HorizontalDecreaseCircle))
        case .paneMessageFilterNoLoadedContent:
            return ActionSpec(
                label: "No messages loaded for this filter.", helpText: "No messages loaded for this filter.",
                icon: .system(.line3Horizontal))
        case .paneMessageFilterEmpty(let kinds, let includesResolved):
            let names = kinds.map { kind in
                switch kind {
                case .needsYou: "needs you"
                case .failure: "failed"
                case .done: "done"
                case .info: "info"
                }
            }
            let selectedNames = names + (includesResolved ? ["resolved"] : [])
            let label = "No " + selectedNames.joined(separator: " or ") + " messages"
            return ActionSpec(label: label, helpText: label, icon: .system(.line3HorizontalDecreaseCircle))
        case .filterPaneMessageKind(let kind):
            let label: String
            switch kind {
            case nil: label = "All"
            case .failure?: label = "Failed"
            case .needsYou?: label = "Needs you"
            case .done?: label = "Done"
            case .info?: label = "Info"
            }
            let icon =
                kind.map { Self.showPaneMessageKind($0).actionSpec.icon } ?? Self.filterPaneMessages.actionSpec.icon
            return ActionSpec(label: label, helpText: label, icon: icon)
        case .quickOpen:
            return ActionSpec(
                label: "Quick Open", helpText: "Show the quick-open palette", icon: .system(.magnifyingglass))
        case .forkThisWorktree:
            return ActionSpec(
                label: "Fork This Worktree",
                helpText: "Fork this worktree with its uncommitted, untracked, and ignored files",
                icon: .octicon(.repoForked))
        case .commandPalette:
            return ActionSpec(
                label: "Command Palette", helpText: "Show the command palette", icon: .system(.command))
        case .goToPane:
            return ActionSpec(label: "Go to Pane", helpText: "Show the pane picker", icon: .system(.terminal))
        case .createNewInTab:
            return ActionSpec(
                label: "Create New in Tab", helpText: "Choose what to create in a new tab",
                icon: .system(.plusRectangle))
        case .createNewInPane:
            return ActionSpec(
                label: "Create New in Pane", helpText: "Choose what to create in the current pane",
                icon: .system(.rectangleSplit2x1))
        case .openInEditorMenu:
            return ActionSpec(
                label: "Open in Editor", helpText: "Choose an editor to open this worktree",
                icon: .system(.ellipsisCircle))
        case .goToTerminal:
            return ActionSpec(
                label: "Go to Terminal", helpText: "Focus the existing terminal for this worktree",
                icon: .system(.terminal))
        case .openInCursor:
            return ActionSpec(
                label: "Cursor", helpText: "Open this worktree in Cursor", icon: .octicon(.codeSquare))
        case .openInVSCode:
            return ActionSpec(
                label: "VS Code", helpText: "Open this worktree in VS Code", icon: .octicon(.vscode))
        case .revealInFinder:
            return ActionSpec(
                label: "Reveal in Finder", helpText: "Reveal this path in Finder", icon: .system(.folder))
        case .copyPaneId:
            return ActionSpec(
                label: "Copy Pane ID", helpText: "Copy the full pane ID", icon: .system(.documentOnDocument))
        case .copySessionId:
            return ActionSpec(
                label: "Copy Session ID", helpText: "Copy the full session ID", icon: .system(.documentOnDocument))
        case .copyPath:
            return ActionSpec(
                label: "Copy Path", helpText: "Copy this path to the clipboard", icon: .system(.documentOnDocument))
        case .revealDataLocationInFinder:
            return ActionSpec(
                label: "Reveal in Finder", helpText: "Reveal the AgentStudio data folder in Finder",
                icon: .system(.folder))
        case .clearFilter:
            return ActionSpec(
                label: "Clear Filter", helpText: "Clear filter", icon: .system(.xmarkCircleFill))
        case .refreshWorktrees:
            return ActionSpec(
                label: "Refresh Worktrees", helpText: "Refresh watched worktrees", icon: .system(.arrowClockwise))
        case .chooseFolderToScan:
            return ActionSpec(
                label: "Choose a Folder to Scan…", helpText: "Choose a folder to scan",
                icon: .system(.folderFillBadgePlus))
        case .openAllInTabs:
            return ActionSpec(
                label: "Open All In Tabs", helpText: "Open all recent worktrees in tabs",
                icon: .system(.rectangleStack))
        case .extractPaneToNewTab:
            return ActionSpec(
                label: "Extract Pane to New Tab", helpText: "Move the active pane into a new tab",
                icon: .system(.arrowUpRightSquare))
        case .movePaneToTabMenu:
            return ActionSpec(
                label: "Move Pane to Tab", helpText: "Move the active pane into another tab",
                icon: .system(.filemenuAndPointerArrow))
        case .openGitHubInNewTab:
            return ActionSpec(
                label: "Open GitHub in New Tab", helpText: "Open GitHub in a new tab", icon: .system(.globe))
        case .arrangements:
            return ActionSpec(
                label: "Arrangements", helpText: "Manage tab arrangements", icon: .system(.rectangle3GroupFill))
        case .addTerminalToTab:
            return ActionSpec(
                label: "Add Terminal to Tab",
                helpText: "Choose where to add a terminal in the tab",
                icon: .system(.terminal)
            )
        case .showArrangements:
            return ActionSpec(
                label: "Show Arrangements",
                helpText: "Show arrangements for the active tab",
                icon: Self.arrangements.actionSpec.icon
            )
        case .saveCurrentLayoutAsArrangement:
            return ActionSpec(
                label: "Save Current Layout as Arrangement", helpText: "Save current layout as arrangement",
                icon: .system(.plus))
        case .showPane:
            return ActionSpec(label: "Show Pane", helpText: "Show pane", icon: .system(.eye))
        case .hidePane:
            return ActionSpec(label: "Hide Pane", helpText: "Hide pane", icon: .system(.eyeSlash))
        case .addDrawerTerminal:
            return ActionSpec(
                label: "Add Drawer Terminal", helpText: "Add a drawer terminal", icon: .system(.plus))
        case .browserBack:
            return ActionSpec(label: "Back", helpText: "Back (⌘[)", icon: .system(.chevronLeft))
        case .browserForward:
            return ActionSpec(label: "Forward", helpText: "Forward (⌘])", icon: .system(.chevronRight))
        case .browserStop:
            return ActionSpec(label: "Stop Loading", helpText: "Stop loading", icon: .system(.xmark))
        case .browserReload:
            return ActionSpec(label: "Reload", helpText: "Reload (⌘R)", icon: .system(.arrowClockwise))
        case .browserHome:
            return ActionSpec(label: "New Tab Page", helpText: "New tab page", icon: .system(.house))
        case .browserCloseTab:
            return ActionSpec(label: "Close Tab", helpText: "Close this browser tab (⌘⌫)", icon: .system(.xmark))
        case .browserAddFavorite:
            return ActionSpec(
                label: "Add to Favorites", helpText: "Add to favorites (⌘D)", icon: .system(.star))
        case .browserRemoveFavorite:
            return ActionSpec(
                label: "Remove from Favorites", helpText: "Remove from favorites (⌘D)", icon: .system(.starFill))
        case .emptyTerminal:
            return ActionSpec(
                label: "Empty Terminal", helpText: "Open a new empty terminal tab", icon: .system(.terminal))
        case .openRepoWorktree:
            return ActionSpec(
                label: "Open Worktree...", helpText: "Open a discovered worktree in a tab", icon: .system(.folder))
        case .renameArrangement:
            return ActionSpec(label: "Rename...", helpText: "Rename this arrangement", icon: .system(.pencil))
        case .deleteArrangement:
            return ActionSpec(label: "Delete", helpText: "Delete this arrangement", icon: .system(.trash))
        case .addFavorite:
            return ActionSpec(
                label: "Add Favorite", helpText: "Add a saved favorite URL", icon: .system(.plus))
        case .clearAllHistory:
            return ActionSpec(
                label: "Clear All History", helpText: "Clear all saved browser history", icon: .system(.trash))
        case .inboxNoNotifications:
            return ActionSpec(label: "No notifications yet", helpText: "No notifications yet", icon: .system(.bell))
        case .groupInboxNotifications:
            return ActionSpec(
                label: "Group Inbox Notifications",
                helpText: "Group inbox notifications",
                icon: .system(.squareStack3dUp)
            )
        case .deleteInboxNotifications:
            return ActionSpec(
                label: "Delete Inbox Notifications",
                helpText: "Open delete actions for inbox notifications",
                icon: .system(.deleteLeft)
            )
        case .sortRepoExplorerItems:
            return ActionSpec(
                label: "Sort", helpText: "Choose how sidebar items are sorted", icon: .system(.arrowUpArrowDown))
        case .showRepoExplorerOrganization:
            return ActionSpec(
                label: "Organization",
                helpText: "Choose how sidebar items are grouped",
                icon: .system(.sliderHorizontal3)
            )
        case .groupRepoExplorerWorktrees:
            return ActionSpec(
                label: "Group",
                helpText: "Choose how sidebar items are grouped",
                icon: .system(.square2Layers3d)
            )
        case .noRepoExplorerSubgroups:
            return ActionSpec(
                label: "No subgroups", helpText: "Subgrouping is unavailable for this grouping", icon: .system(.circle))
        case .subgroupRepoExplorerWorktrees:
            return ActionSpec(
                label: "Subgroup",
                helpText: "Choose how sidebar items are subgrouped",
                icon: .system(.listBulletIndent)
            )
        case .cancel:
            return ActionSpec(label: "Cancel", helpText: "Cancel this action", icon: .system(.xmarkCircle))
        case .add:
            return ActionSpec(label: "Add", helpText: "Add this item", icon: .system(.plusCircle))
        case .rename:
            return ActionSpec(label: "Rename", helpText: "Rename this item", icon: .system(.pencil))
        case .openPaneLocationInFinder:
            return ActionSpec(
                label: "Open pane location in Finder", helpText: "Open pane location in Finder",
                icon: .system(.finder))
        case .openPaneLocationInBookmarkedEditor:
            return ActionSpec(
                label: "Open pane location in bookmarked editor",
                helpText: "Open pane location in the bookmarked editor",
                icon: .octicon(.codeSquare))
        case .openPaneLocationInEditorMenu:
            return ActionSpec(
                label: "Open pane location in app menu",
                helpText: "Choose an app for this pane location",
                icon: .system(.chevronUpChevronDown)
            )
        case .toggleDrawer(let isExpanded):
            return ActionSpec(
                label: isExpanded ? "Collapse Drawer" : "Expand Drawer",
                helpText: isExpanded ? "Collapse drawer" : "Expand drawer",
                icon: .system(.rectangleBottomhalfFilled)
            )
        case .addDrawerPane:
            return ActionSpec(label: "Add Drawer Pane", helpText: "Add drawer pane", icon: .system(.plus))
        case .previewPane:
            return ActionSpec(
                label: "Preview Pane",
                helpText: "Preview the selected pane while holding Space",
                icon: .system(.eye)
            )
        }
    }
}

extension LocalActionSpec {
    /// Popover-only visible copy; the action identity and full tooltip retain the catalog wording.
    package var compactControlLabel: String {
        switch self {
        case .dismissAllPaneNotices: "Dismiss all"
        case .goToMessagePane: "To pane"
        case .filterPaneMessageCount(_, let count), .filterResolvedPaneMessages(let count): String(count)
        default: actionSpec.label
        }
    }
}
