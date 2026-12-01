import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTerminal
import Foundation

enum ExplicitTerminalPlacement: Equatable, Sendable {
    struct Anchor: Equatable, Sendable {
        let workspaceId: UUID
        let tabId: UUID
        let arrangementId: UUID
        let paneId: UUID
    }

    case newTab(workspaceId: UUID)
    case split(Anchor, direction: IPCPaneSplitDirection)
    case drawer(Anchor)

    var workspaceId: UUID {
        switch self {
        case .newTab(let workspaceId): workspaceId
        case .split(let anchor, _), .drawer(let anchor): anchor.workspaceId
        }
    }

    var destinationId: UUID {
        switch self {
        case .newTab(let workspaceId): workspaceId
        case .split(let anchor, _), .drawer(let anchor): anchor.paneId
        }
    }
}

struct ExplicitTerminalLaunch: Equatable, Sendable {
    let cwd: URL
    let label: String
    let argv: [String]

    /// The cold command can fall back to a shell if its folder disappeared.
    /// The requested executable runs only after its exact directory is entered.
    var startupArgv: [String] {
        ["/bin/sh", "-c", "cd \"$1\" || exit 125; shift; exec \"$@\"", "agentstudio-pane-start", cwd.path] + argv
    }
}

enum ExplicitTerminalLaunchAdmission {
    struct SearchEnvironment: Sendable {
        let inheritedPath: String?
        let homeDirectory: URL
        let systemRoot: URL

        fileprivate static var current: Self {
            .init(
                inheritedPath: ProcessInfo.processInfo.environment["PATH"],
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
                systemRoot: URL(fileURLWithPath: "/", isDirectory: true))
        }

        fileprivate var directories: [URL] {
            let inherited = (inheritedPath ?? "/usr/bin:/bin").split(separator: ":").compactMap { directory -> URL? in
                guard directory.hasPrefix("/") else { return nil }
                return URL(fileURLWithPath: String(directory), isDirectory: true)
            }
            // Finder and Dock launches commonly inherit only the system PATH.
            let systemTools = ["opt/homebrew/bin", "opt/homebrew/sbin", "usr/local/bin"].map {
                systemRoot.appendingPathComponent($0, isDirectory: true)
            }
            let userTools = [".local/bin", ".bun/bin", ".cargo/bin", ".antigravity/antigravity/bin"].map {
                homeDirectory.appendingPathComponent($0, isDirectory: true)
            }
            var seenPaths: Set<String> = []
            return (inherited + systemTools + userTools).map(\.standardizedFileURL).filter {
                seenPaths.insert($0.path).inserted
            }
        }
    }

    @concurrent nonisolated static func resolve(
        _ parameters: IPCPaneStartParams, searchEnvironment: SearchEnvironment? = nil
    ) async throws -> ExplicitTerminalLaunch {
        guard parameters.cwd.hasPrefix("/"), !parameters.cwd.contains("\0") else {
            throw IPCActionFailureReason.invalidWorkingDirectory
        }
        let folder = URL(fileURLWithPath: parameters.cwd, isDirectory: true).standardizedFileURL
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue
        else {
            throw IPCActionFailureReason.invalidWorkingDirectory
        }
        let (command, args) = requestedCommand(parameters.launch)
        guard !command.isEmpty, !command.contains("\0"), !args.contains(where: { $0.contains("\0") }),
            let executable = executablePath(command, relativeTo: folder, searchEnvironment: searchEnvironment)
        else { throw IPCActionFailureReason.executionFailed }
        let label = parameters.label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultLabel = URL(fileURLWithPath: command).lastPathComponent
        return .init(
            cwd: folder, label: (label?.isEmpty == false ? label : nil) ?? defaultLabel, argv: [executable] + args)
    }

    private static func requestedCommand(_ launch: IPCPaneLaunchSpec) -> (String, [String]) {
        switch launch {
        case .preset(let agent, let extras):
            (agent == .cursor ? "cursor-agent" : agent.rawValue, extras)
        case .command(let command, let args):
            (command, args)
        }
    }

    private static func executablePath(
        _ command: String, relativeTo folder: URL, searchEnvironment: SearchEnvironment?
    ) -> String? {
        let candidates: [URL]
        if command.hasPrefix("/") {
            candidates = [URL(fileURLWithPath: command)]
        } else if command.contains("/") {
            candidates = [folder.appendingPathComponent(command)]
        } else {
            candidates = (searchEnvironment ?? .current).directories.map {
                $0.appendingPathComponent(command, isDirectory: false)
            }
        }
        return candidates.lazy.map(\.standardizedFileURL.path).first {
            var isDirectory = ObjCBool(false)
            return FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) && !isDirectory.boolValue
                && FileManager.default.isExecutableFile(atPath: $0)
        }
    }
}

@MainActor
extension WorkspaceSurfaceCoordinator {
    func reviewedTerminalLaunchPlacement(_ placement: IPCPanePlacement) -> ExplicitTerminalPlacement? {
        let workspaceId = store.identityAtom.workspaceId
        switch placement {
        case .newTab(let requestedWorkspaceId):
            return requestedWorkspaceId == workspaceId ? .newTab(workspaceId: workspaceId) : nil
        case .split(let paneId, let direction):
            guard let target = terminalInsertionTarget(paneId) else { return nil }
            return .split(
                .init(
                    workspaceId: workspaceId, tabId: target.id, arrangementId: target.activeArrangementId,
                    paneId: paneId),
                direction: direction)
        case .drawer(let paneId):
            guard let target = terminalInsertionTarget(paneId), store.paneAtom.pane(paneId)?.drawer != nil else {
                return nil
            }
            return .drawer(
                .init(
                    workspaceId: workspaceId, tabId: target.id, arrangementId: target.activeArrangementId,
                    paneId: paneId))
        }
    }

    private func terminalInsertionTarget(_ paneId: UUID) -> Tab? {
        guard let pane = store.paneAtom.pane(paneId), !pane.isDrawerChild, pane.residency == .active,
            let tab = store.tabLayoutAtom.tabContaining(paneId: paneId), tab.layout.contains(paneId)
        else { return nil }
        return tab
    }

    func launchExplicitTerminal(
        _ parameters: IPCPaneStartParams,
        reviewedPlacement: ExplicitTerminalPlacement, reviewedLaunch: ExplicitTerminalLaunch,
        resumeCandidateStore: PaneResumeCandidateStore?
    ) async -> IPCPaneStartResult {
        let launch: ExplicitTerminalLaunch
        do {
            launch = try await ExplicitTerminalLaunchAdmission.resolve(parameters)
        } catch let reason as IPCActionFailureReason {
            return .refused(reason: reason)
        } catch {
            return .failed(reason: .executionFailed)
        }

        guard launch == reviewedLaunch, reviewedTerminalLaunchPlacement(parameters.placement) == reviewedPlacement
        else {
            return .refused(reason: .targetStale)
        }
        guard sessionConfig.isOperational, let zmxPath = sessionConfig.zmxPath,
            let resumeCandidateStore, !windowLifecycleStore.terminalContainerBounds.isEmpty
        else { return .refused(reason: .executionFailed) }

        return await createExplicitTerminal(
            launch, placement: workspacePlacement(reviewedPlacement, launch: launch),
            workspaceId: reviewedPlacement.workspaceId,
            zmxPath: zmxPath, resumeCandidateStore: resumeCandidateStore)
    }

    private func workspacePlacement(
        _ placement: ExplicitTerminalPlacement, launch: ExplicitTerminalLaunch
    ) -> WorkspaceTerminalPlacement {
        switch placement {
        case .newTab:
            .newTab
        case .split(let anchor, let direction):
            .split(
                .init(
                    tabID: anchor.tabId, anchorID: anchor.paneId, direction: .horizontal,
                    position: direction == .left ? .before : .after, sizingMode: .halveTarget))
        case .drawer(let anchor):
            .drawer(
                .init(
                    tabID: anchor.tabId, parentID: anchor.paneId, anchorID: nil, direction: .right,
                    sizingMode: .halveTarget, presentation: .background,
                    explicitLaunchDirectory: launch.cwd, explicitTitle: launch.label))
        }
    }

    private func createExplicitTerminal(
        _ launch: ExplicitTerminalLaunch, placement: WorkspaceTerminalPlacement, workspaceId: UUID,
        zmxPath: String, resumeCandidateStore: PaneResumeCandidateStore
    ) async -> IPCPaneStartResult {
        let zmxDirectory = URL(fileURLWithPath: sessionConfig.zmxDir, isDirectory: true)
        let zmxExecutable = URL(fileURLWithPath: zmxPath)
        let loginShell = URL(fileURLWithPath: SessionConfiguration.defaultShell())
        let pane: Pane
        let attemptId = ColdRestoreAttemptID.generate()
        let observer = ColdStartObserver()
        do {
            pane = try await store.createTerminalPane(
                metadata: PaneMetadata(
                    launchDirectory: launch.cwd, title: launch.label, facets: .init(cwd: launch.cwd)),
                placement: placement, nameForPane: { _ in launch.label },
                willPublish: { [self] pane in
                    prepareTerminalPaneSlot(pane)
                    if let sessionId = pane.terminalState?.zmxSessionID {
                        coldStartAttachExitBinding.register(paneID: pane.id, observer: observer)
                        let plan = TerminalColdRestorePlan(
                            zmxExecutable: zmxExecutable, zmxDirectory: zmxDirectory, sessionID: sessionId,
                            loginShell: loginShell, folderCandidates: [launch.cwd],
                            notice: .init(linesByCandidateIndex: [""]), replayFile: nil,
                            resume: .cliLaunch(label: launch.label, argv: launch.startupArgv, cwd: launch.cwd.path),
                            attemptID: attemptId)
                        coldRestartPlansByPaneID[pane.id] = .init(plan: plan, observationOwner: .caller)
                    }
                })
        } catch {
            return .failed(reason: .executionFailed)
        }

        let paneIdentity = PaneId(existingUUID: pane.id)
        defer { coldStartAttachExitBinding.unregister(paneID: pane.id) }
        paneStatusReconciliation?.submitLaunch(launch.label, for: paneIdentity)
        await paneStatusReconciliation?.publishPendingTerminalStatus()
        guard let sessionId = pane.terminalState?.zmxSessionID,
            let tabId = store.tabLayoutAtom.tabContaining(paneId: pane.parentPaneId ?? pane.id)?.id
        else { return .uncertain(paneId: pane.id) }
        do {
            try await resumeCandidateStore.saveCLILaunch(
                paneId: PaneId(existingUUID: pane.id), sessionId: sessionId,
                label: launch.label, argv: launch.argv, cwd: launch.cwd.path)
        } catch {
            // The pane is already durable. Tell the caller that the complete
            // launch and resume-record outcome could not be established.
            ensureTerminalPaneView(pane)
            paneStatusReconciliation?.submitLaunchOutcome(.unconfirmed, for: paneIdentity)
            return .uncertain(paneId: pane.id)
        }

        guard isCurrentTerminalPane(pane) else { return .uncertain(paneId: pane.id) }
        traceTerminalLayoutInsertedAndViewCreateStarted(pane)
        ensureTerminalPaneView(pane)
        guard let surfaceId = viewRegistry.terminalView(for: pane.id)?.surfaceId else {
            paneStatusReconciliation?.submitLaunchOutcome(.failed, for: paneIdentity)
            return .uncertain(paneId: pane.id)
        }
        let outcome = await Self.observeExplicitTerminalHandoff(
            observer, directory: zmxDirectory, sessionId: sessionId, attemptId: attemptId)
        if isCurrentTerminalPane(pane), viewRegistry.terminalView(for: pane.id)?.surfaceId == surfaceId {
            let presentationOutcome: CLILaunchPresentationOutcome =
                switch outcome {
                case .handedOff: .handedOff
                case .failed: .failed
                case .unobservable: .unconfirmed
                }
            paneStatusReconciliation?.submitLaunchOutcome(presentationOutcome, for: paneIdentity)
        }
        switch outcome {
        case .handedOff:
            guard isCurrentTerminalPane(pane) else { return .uncertain(paneId: pane.id) }
            return .started(paneId: pane.id, tabId: tabId, workspaceId: workspaceId, launchLabel: launch.label)
        case .failed:
            return .failed(reason: .executionFailed)
        case .unobservable:
            return .uncertain(paneId: pane.id)
        }
    }
}
