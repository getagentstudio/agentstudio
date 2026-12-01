import AgentStudioAppIPC
import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTerminal
import Foundation

@MainActor
protocol AgentStudioIPCLayoutActionExecuting: AnyObject {
    func execute(_ action: WorkspaceActionCommand) async -> Bool
    func execute(
        _ action: WorkspaceActionCommand,
        ownPaneAssertion: WorkspaceOwnPaneAssertion
    ) async -> WorkspaceScopedActionOutcome
    func executeDrawerBrowserOpen(
        _ action: WorkspaceActionCommand,
        ownPaneAssertion: WorkspaceOwnPaneAssertion?
    ) async -> DrawerBrowserOpenOutcome
}

extension WorkspaceActionExecutor: AgentStudioIPCLayoutActionExecuting {}

@MainActor
struct AgentStudioIPCLayoutAdapter: AppIPCLayoutPort, @unchecked Sendable {
    private let workspaceStore: WorkspaceStore
    private let windowLifecycleReader: any WorkspaceWindowLifecycleReading
    private weak var paneFocusControl: (any PaneFocusAppControlling & AnyObject)?
    private let workspaceActionExecutor: any AgentStudioIPCLayoutActionExecuting
    private let drawerBrowserShows: DrawerBrowserShows?

    init(
        workspaceStore: WorkspaceStore,
        windowLifecycleReader: any WorkspaceWindowLifecycleReading,
        paneFocusControl: any PaneFocusAppControlling & AnyObject,
        workspaceActionExecutor: any AgentStudioIPCLayoutActionExecuting,
        drawerBrowserShows: DrawerBrowserShows? = nil
    ) {
        self.workspaceStore = workspaceStore
        self.windowLifecycleReader = windowLifecycleReader
        self.paneFocusControl = paneFocusControl
        self.workspaceActionExecutor = workspaceActionExecutor
        self.drawerBrowserShows = drawerBrowserShows
    }

    func preparePaneStart(
        _ parameters: IPCPaneStartParams,
        coordinator: WorkspaceSurfaceCoordinator,
        executor: WorkspaceActionExecutor,
        resumeCandidateStore: PaneResumeCandidateStore?
    ) async -> IPCPreparedPaneStart {
        let launch: ExplicitTerminalLaunch
        do {
            launch = try await ExplicitTerminalLaunchAdmission.resolve(parameters)
        } catch let reason as IPCActionFailureReason {
            return IPCPreparedPaneStart(targets: []) { .refused(reason: reason) }
        } catch {
            return IPCPreparedPaneStart(targets: []) { .failed(reason: .executionFailed) }
        }
        guard let placement = coordinator.reviewedTerminalLaunchPlacement(parameters.placement) else {
            return IPCPreparedPaneStart(targets: []) { .refused(reason: .targetNotFound) }
        }
        let workspaceName = workspaceStore.programmaticControlTargetNames(
            paneIds: [], workspaceIds: [placement.workspaceId]
        ).workspaces[placement.workspaceId]
        let destination = reviewedLaunchDestination(placement, workspaceName: workspaceName)
        let summary = await IPCApprovalPreviewText.paneLaunch(
            parameters.launch, argv: launch.argv, workingDirectory: launch.cwd.path)
        let target = IPCReviewedActionTarget(
            workspaceId: placement.workspaceId, targetId: placement.destinationId,
            preview: .init(
                method: "pane.start", destination: destination, summary: summary,
                targetPaneId: nil, workspaceName: workspaceName))
        return IPCPreparedPaneStart(targets: [target]) {
            let unavailable = IPCPaneStartResult.failed(reason: .executionFailed)
            return await executor.executeExplicitTerminalAction(unavailable: unavailable) { coordinator in
                await coordinator.launchExplicitTerminal(
                    parameters, reviewedPlacement: placement, reviewedLaunch: launch,
                    resumeCandidateStore: resumeCandidateStore)
            }
        }
    }

    private func reviewedLaunchDestination(_ placement: ExplicitTerminalPlacement, workspaceName: String?) -> String {
        let workspace = IPCApprovalPreviewText.destination(
            "Workspace", title: workspaceName, id: placement.workspaceId)
        switch placement {
        case .newTab:
            return "New tab in \(workspace)"
        case .split(let anchor, let direction):
            return "Split \(direction.rawValue) in \(workspace) / \(reviewedLaunchAnchor(anchor))"
        case .drawer(let anchor):
            return "Drawer in \(workspace) / \(reviewedLaunchAnchor(anchor))"
        }
    }

    private func reviewedLaunchAnchor(_ anchor: ExplicitTerminalPlacement.Anchor) -> String {
        let names = workspaceStore.programmaticControlTargetNames(
            paneIds: [anchor.paneId], tabIds: [anchor.tabId], workspaceIds: [])
        let tab = IPCApprovalPreviewText.destination(
            "Tab", title: names.tabs[anchor.tabId], id: anchor.tabId)
        let pane = IPCApprovalPreviewText.destination(
            "Pane", title: names.panes[anchor.paneId], id: anchor.paneId)
        return "\(tab) / \(pane)"
    }

    /// Opens an admitted page in a main pane's drawer browser in the
    /// background and replaces that pane's browser notice. Any authenticated
    /// caller may name any main pane; a drawer child or a drawer terminal is
    /// refused. Refusals change nothing.
    func browseDrawer(_ params: IPCDrawerBrowseParams) async throws -> IPCDrawerBrowseResult {
        guard hasActiveWindow() else {
            throw AppIPCLayoutError(reason: .noActiveWindow)
        }
        guard let drawerBrowserShows else { throw AppIPCLayoutError(reason: .validationRejected) }
        let snapshot = workspaceStore.programmaticControlSnapshot()
        let paneId = try resolvePaneId(try IPCHandle.parse(params.parentPaneHandle), in: snapshot)
        try validateBrowseTarget(paneId, in: snapshot)
        let url = try await DrawerBrowserPageAdmission.admit(params.page)
        let shown = try await drawerBrowserShows.show(
            parentPaneId: paneId, noticeBody: DrawerBrowserPageAdmission.noticeBody(for: url)
        ) { [self] in
            try await openDrawerBrowser(
                .addDrawerChildInBackground(
                    parentPaneId: paneId, childPaneId: UUIDv7.generate(),
                    content: .webview(WebviewState(url: url))),
                ownPaneAssertion: nil,
                refusedName: "drawer.browse")
        }
        let tab: IPCDrawerBrowseTabOutcome =
            switch shown.opened.tab {
            case .newBrowser: .newBrowser
            case .newTab: .newTab
            case .reusedTab: .reusedTab
            }
        return IPCDrawerBrowseResult(
            parentPaneId: paneId, childPaneId: shown.opened.childPaneId, tab: tab,
            notice: shown.noticePosted ? .posted : .failed, correlationId: params.correlationId)
    }

    func focusPane(_ handle: IPCHandle) async throws -> IPCPaneFocusResult {
        guard hasActiveWindow() else {
            throw AppIPCLayoutError(reason: .noActiveWindow)
        }
        guard handle.kind == .pane else {
            throw AppIPCLayoutError(reason: .validationRejected)
        }

        let snapshot = workspaceStore.programmaticControlSnapshot()
        let paneId = try resolvePaneId(handle, in: snapshot)
        guard let paneFocusControl else {
            throw AppIPCLayoutError(reason: .noActiveWindow)
        }

        do {
            try await paneFocusControl.focusPane(paneId)
        } catch PaneFocusAppControlError.targetNotFound {
            throw AppIPCLayoutError(reason: .targetNotFound)
        } catch PaneFocusAppControlError.validationRejected {
            throw AppIPCLayoutError(reason: .validationRejected)
        }

        return IPCPaneFocusResult(paneId: paneId, focused: true)
    }

    func splitPane(_ params: IPCPaneSplitParams) async throws -> IPCPaneSplitResult {
        guard hasActiveWindow() else {
            throw AppIPCLayoutError(reason: .noActiveWindow)
        }
        let snapshot = workspaceStore.programmaticControlSnapshot()
        let paneId = try resolvePaneId(try IPCHandle.parse(params.handle), in: snapshot)
        let tabId = try resolveTabId(forPaneId: paneId, in: snapshot)
        try await executeLayoutAction(
            .insertPane(
                source: .newTerminal,
                targetTabId: tabId,
                targetPaneId: paneId,
                direction: SplitNewDirection(params.direction),
                sizingMode: .halveTarget
            )
        )
        return IPCPaneSplitResult(
            targetPaneId: paneId, direction: params.direction, correlationId: params.correlationId)
    }

    func closePane(
        _ params: IPCPaneCloseParams,
        ownPaneAssertion: AppIPCOwnPaneAssertion?
    ) async throws -> IPCPaneCloseResult {
        guard hasActiveWindow() else {
            throw AppIPCLayoutError(reason: .noActiveWindow)
        }
        let snapshot = workspaceStore.programmaticControlSnapshot()
        let paneId = try resolvePaneId(try IPCHandle.parse(params.handle), in: snapshot)
        let tabId = try resolveTabId(forPaneId: paneId, in: snapshot)
        try await executeLayoutAction(
            closeAction(tabId: tabId, paneId: paneId, in: snapshot, ownPaneAssertion: ownPaneAssertion),
            ownPaneAssertion: ownPaneAssertion,
            refusedName: "pane.close"
        )
        return IPCPaneCloseResult(paneId: paneId, correlationId: params.correlationId)
    }

    /// A pane agent may close only its own drawer child, whose parent is the
    /// agent's bound pane. That close takes the drawer-close semantics the
    /// catalog's `closeDrawerPane` uses, which re-select an unminimized sibling;
    /// the validator re-checks the parent relationship when the gesture runs.
    private func closeAction(
        tabId: UUID,
        paneId: UUID,
        in snapshot: ProgrammaticControlWorkspaceSnapshot,
        ownPaneAssertion: AppIPCOwnPaneAssertion?
    ) -> WorkspaceActionCommand {
        guard let ownPaneAssertion,
            snapshot.panes.contains(where: { $0.id == paneId && $0.isDrawerChild })
        else {
            return .closePane(tabId: tabId, paneId: paneId)
        }
        return .removeDrawerPane(parentPaneId: ownPaneAssertion.boundPaneId, drawerPaneId: paneId)
    }

    func addDrawerPane(
        _ params: IPCDrawerAddPaneParams,
        ownPaneAssertion: AppIPCOwnPaneAssertion?
    ) async throws -> IPCDrawerAddPaneResult {
        guard hasActiveWindow() else {
            throw AppIPCLayoutError(reason: .noActiveWindow)
        }
        let snapshot = workspaceStore.programmaticControlSnapshot()
        let paneId = try resolvePaneId(try IPCHandle.parse(params.parentPaneHandle), in: snapshot)
        try validateDrawerParent(paneId, in: snapshot)
        let content = try Self.backgroundDrawerChildContent(params.content ?? .terminal)
        // IPC creates drawer children in the background: the drawer's
        // expansion, selection and keyboard focus stay as they were. The child
        // is named up front so the caller can target it.
        let childPaneId = UUIDv7.generate()
        let action = WorkspaceActionCommand.addDrawerChildInBackground(
            parentPaneId: paneId, childPaneId: childPaneId, content: content)
        if case .webview = content {
            // A drawer has one browser: a second browser call adds a tab to it
            // and returns that browser, not a new child.
            let result = try await openDrawerBrowser(
                action, ownPaneAssertion: ownPaneAssertion, refusedName: "drawer.addPane")
            return IPCDrawerAddPaneResult(
                parentPaneId: paneId, childPaneId: result.childPaneId, correlationId: params.correlationId)
        }
        try await executeLayoutAction(action, ownPaneAssertion: ownPaneAssertion, refusedName: "drawer.addPane")
        guard
            workspaceStore.programmaticControlSnapshot().panes.contains(where: {
                $0.id == childPaneId && $0.isDrawerChild
            })
        else {
            throw AppIPCLayoutError(reason: .validationRejected)
        }
        return IPCDrawerAddPaneResult(
            parentPaneId: paneId, childPaneId: childPaneId, correlationId: params.correlationId)
    }

    /// Drawers hold terminals and browsers only; Bridge, code-viewer and
    /// non-http(s) browser requests are refused before any pane is created.
    private static func backgroundDrawerChildContent(
        _ content: IPCDrawerChildContent
    ) throws -> BackgroundDrawerChildContent {
        switch content {
        case .terminal:
            return .terminal
        case .browser:
            guard let url = content.admissibleBrowserURL else {
                throw AppIPCLayoutError(reason: .validationRejected)
            }
            return .webview(WebviewState(url: url))
        case .bridge, .codeViewer:
            throw AppIPCLayoutError(reason: .validationRejected)
        }
    }

    func toggleDrawer(_ params: IPCDrawerToggleParams) async throws -> IPCDrawerToggleResult {
        guard hasActiveWindow() else {
            throw AppIPCLayoutError(reason: .noActiveWindow)
        }
        let snapshot = workspaceStore.programmaticControlSnapshot()
        let paneId = try resolvePaneId(try IPCHandle.parse(params.parentPaneHandle), in: snapshot)
        try validateDrawerParent(paneId, in: snapshot)
        try await executeLayoutAction(.toggleDrawer(paneId: paneId))
        return IPCDrawerToggleResult(parentPaneId: paneId, correlationId: params.correlationId)
    }

    private func hasActiveWindow() -> Bool {
        let lifecycle = windowLifecycleReader.snapshot()
        guard let currentWindowId = lifecycle.preferredWorkspaceWindowId else {
            return false
        }
        return lifecycle.registeredWindowIds.contains(currentWindowId)
    }

    private func resolvePaneId(
        _ handle: IPCHandle,
        in snapshot: ProgrammaticControlWorkspaceSnapshot
    ) throws -> UUID {
        guard handle.kind == .pane else {
            throw AppIPCLayoutError(reason: .validationRejected)
        }
        switch handle.reference {
        case .canonicalUUID(let paneId):
            guard snapshot.panes.contains(where: { $0.id == paneId }) else {
                throw AppIPCLayoutError(reason: .targetNotFound)
            }
            return paneId

        case .friendlyOrdinal(let ordinal):
            guard let pane = snapshot.panes[safe: ordinal - 1] else {
                throw AppIPCLayoutError(reason: .targetNotFound)
            }
            return pane.id
        }
    }

    private func resolveTabId(
        forPaneId paneId: UUID,
        in snapshot: ProgrammaticControlWorkspaceSnapshot
    ) throws -> UUID {
        guard let pane = snapshot.panes.first(where: { $0.id == paneId }),
            let tabId = pane.tabId
        else {
            throw AppIPCLayoutError(reason: .targetNotFound)
        }
        return tabId
    }

    private func validateDrawerParent(
        _ paneId: UUID,
        in snapshot: ProgrammaticControlWorkspaceSnapshot
    ) throws {
        guard let pane = snapshot.panes.first(where: { $0.id == paneId }) else {
            throw AppIPCLayoutError(reason: .targetNotFound)
        }
        guard !pane.isDrawerChild else {
            throw AppIPCLayoutError(reason: .validationRejected)
        }
    }

    /// `drawer.browse` may name any main pane: one that exists and isn't a
    /// drawer child (a drawer terminal is a drawer child too).
    private func validateBrowseTarget(
        _ paneId: UUID,
        in snapshot: ProgrammaticControlWorkspaceSnapshot
    ) throws {
        guard let pane = snapshot.panes.first(where: { $0.id == paneId }) else {
            throw AppIPCLayoutError(reason: .targetNotFound)
        }
        guard !pane.isDrawerChild else {
            throw AppIPCLayoutError(reason: .notMainPane)
        }
    }

    /// Opens a page in a drawer's browser through the executor's typed route,
    /// with the same own-pane re-check and refusals as other layout actions.
    private func openDrawerBrowser(
        _ action: WorkspaceActionCommand,
        ownPaneAssertion: AppIPCOwnPaneAssertion?,
        refusedName: String
    ) async throws -> DrawerBrowserOpenResult {
        let outcome = await workspaceActionExecutor.executeDrawerBrowserOpen(
            action,
            ownPaneAssertion: ownPaneAssertion.map { WorkspaceOwnPaneAssertion(boundPaneId: $0.boundPaneId) }
        )
        switch outcome {
        case .opened(let result):
            return result
        case .outsideOwnPane:
            throw AuthorizationError.notYetAllowed(refusedName)
        case .rejected:
            throw AppIPCLayoutError(reason: .validationRejected)
        }
    }

    private func executeLayoutAction(_ action: WorkspaceActionCommand) async throws {
        guard await workspaceActionExecutor.execute(action) else {
            throw AppIPCLayoutError(reason: .validationRejected)
        }
    }

    /// A pane agent's layout effect re-checks its own-pane assertion inside
    /// the executor's validation, after every queued gesture ahead of it.
    private func executeLayoutAction(
        _ action: WorkspaceActionCommand,
        ownPaneAssertion: AppIPCOwnPaneAssertion?,
        refusedName: String
    ) async throws {
        guard let ownPaneAssertion else {
            try await executeLayoutAction(action)
            return
        }
        switch await workspaceActionExecutor.execute(
            action, ownPaneAssertion: WorkspaceOwnPaneAssertion(boundPaneId: ownPaneAssertion.boundPaneId))
        {
        case .applied:
            return
        case .outsideOwnPane:
            throw AuthorizationError.notYetAllowed(refusedName)
        case .rejected:
            throw AppIPCLayoutError(reason: .validationRejected)
        }
    }
}

extension SplitNewDirection {
    fileprivate init(_ direction: IPCPaneSplitDirection) {
        switch direction {
        case .left:
            self = .left
        case .right:
            self = .right
        }
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? {
        guard indices.contains(index) else { return nil }
        return self[index]
    }
}
