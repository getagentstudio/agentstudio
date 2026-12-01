import AgentStudioCore
import AgentStudioSessions
import Synchronization

enum PaneRestorePresentationPhase: Sendable {
    case incompatibleDaemon, restoring, restoreFailed, settled
}

enum CLILaunchPresentationOutcome: Sendable {
    case handedOff, failed, unconfirmed
}

/// Joins the latest terminal and verified Sessions facts before the existing display publication lane.
actor PaneStatusReconciliationProjector {
    private struct TerminalFacts: Sendable {
        var launchLabel: String?
        var launchOutcome: CLILaunchPresentationOutcome?
        var restorePhase: PaneRestorePresentationPhase?
        var retired = false
    }

    private struct PaneFacts {
        var launchLabel: String?
        var launchOutcome: CLILaunchPresentationOutcome?
        var restorePhase: PaneRestorePresentationPhase?
        var hasVerified = false
        var provider: BridgeAgentProviderName?

        var presentation: PaneRuntimeStatusPresentation? {
            let title = hasVerified ? launchLabel.flatMap { _ in provider?.value } : launchLabel
            let line = recoveryLine ?? launchLine
            return title == nil && line == nil ? nil : .init(title: title, line: line)
        }

        private var recoveryLine: StatusLine? {
            switch restorePhase {
            case .incompatibleDaemon: .init(kind: .failed, text: "Incompatible daemon")
            case .restoring: .init(kind: .working, text: "Restoring")
            case .restoreFailed: .init(kind: .failed, text: "Restore failed")
            case .settled, nil: nil
            }
        }

        private var launchLine: StatusLine? {
            guard launchLabel != nil, !hasVerified else { return nil }
            switch launchOutcome {
            case nil: return .init(kind: .working, text: "Starting")
            case .handedOff: return .init(kind: .idle, text: "Started")
            case .failed: return .init(kind: .failed, text: "Failed to start")
            case .unconfirmed: return nil
            }
        }
    }

    nonisolated let publicationLane: PaneContextPublicationLane
    private nonisolated let terminalInbox = Mutex<[PaneId: TerminalFacts]>([:])
    private nonisolated let terminalWake: AsyncStream<Void>.Continuation
    private let terminalWakes: AsyncStream<Void>
    private let isPresent: @Sendable (PaneId) -> Bool
    private var factsByPane: [PaneId: PaneFacts] = [:]
    private var drainTask: Task<Void, Never>?

    init(publicationLane: PaneContextPublicationLane, isPresent: @escaping @Sendable (PaneId) -> Bool) {
        self.publicationLane = publicationLane
        self.isPresent = isPresent
        let wakes = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        terminalWake = wakes.continuation
        terminalWakes = wakes.stream
    }

    func start() async {
        guard drainTask == nil else { return }
        drainTask = Task { [weak self, terminalWakes] in
            for await _ in terminalWakes {
                guard let self else { return }
                await self.drainTerminalFacts()
            }
        }
        await publicationLane.start()
    }

    nonisolated func submitLaunch(_ label: String, for pane: PaneId) {
        submit(for: pane) { $0.launchLabel = label }
    }

    nonisolated func submitLaunchOutcome(_ outcome: CLILaunchPresentationOutcome, for pane: PaneId) {
        submit(for: pane) { $0.launchOutcome = outcome }
    }

    nonisolated func submitRestorePhase(_ phase: PaneRestorePresentationPhase, for pane: PaneId) {
        submit(for: pane) { $0.restorePhase = phase }
    }

    nonisolated func retire(_ pane: PaneId) {
        submit(for: pane) { $0.retired = true }
    }

    func publishPendingTerminalStatus() async {
        drainTerminalFacts()
        await publicationLane.publishPending()
    }

    func receiveSessionStatus(_ updates: [PaneId: SessionStatusPublication]) {
        drainTerminalFacts()
        for (pane, update) in updates where isPresent(pane) {
            if case .set(let status) = update, status.evidence == .verifiedLive || status.evidence == .verifiedEnded {
                factsByPane[pane, default: .init()].hasVerified = true
                factsByPane[pane]?.provider = status.provider
            }
            publishStatus(for: pane)
        }
    }

    func shutdown() async {
        terminalWake.finish()
        await drainTask?.value
        drainTask = nil
        factsByPane.removeAll()
        await publicationLane.shutdown()
    }

    private nonisolated func submit(for pane: PaneId, _ update: (inout TerminalFacts) -> Void) {
        terminalInbox.withLock { update(&$0[pane, default: .init()]) }
        terminalWake.yield(())
    }

    private func drainTerminalFacts() {
        let updates = terminalInbox.withLock { pending in
            defer { pending.removeAll() }
            return pending
        }
        for (pane, update) in updates {
            if update.retired {
                factsByPane.removeValue(forKey: pane)
                publicationLane.mailbox.retire(pane)
                continue
            }
            guard isPresent(pane) else { continue }
            if let label = update.launchLabel { factsByPane[pane, default: .init()].launchLabel = label }
            if let outcome = update.launchOutcome { factsByPane[pane, default: .init()].launchOutcome = outcome }
            if let phase = update.restorePhase { factsByPane[pane, default: .init()].restorePhase = phase }
            publishStatus(for: pane)
        }
    }

    private func publishStatus(for pane: PaneId) {
        publicationLane.mailbox.offerRuntimeStatus(factsByPane[pane]?.presentation, for: pane)
    }
}
