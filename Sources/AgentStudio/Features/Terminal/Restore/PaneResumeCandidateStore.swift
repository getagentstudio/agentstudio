import AgentStudioCore
import Foundation

/// SQLite remains owned by the workspace datastore. This capture surface
/// applies the distinction between an observed exit and an unavailable probe.
package struct PaneResumeCandidateStore: Sendable {
    private let datastore: WorkspaceSQLiteDatastoreActor

    package init(datastore: WorkspaceSQLiteDatastoreActor) {
        self.datastore = datastore
    }

    package func preferredCandidate(paneId: PaneId, sessionId: ZmxSessionID) async throws -> PaneResumeRecord? {
        guard let record = try await datastore.paneResumeCandidate(paneId: paneId, sessionId: sessionId),
            let executable = record.invocation.argv.first, !executable.contains("/"),
            let rule = PaneResumeCommandRule(executablePath: "/\(executable)"),
            rule.relaunchArguments(record.invocation.argv) == record.invocation.argv
        else { return nil }
        if case .detectedCommand(let tool, _, _) = record.invocation {
            guard rule.tool == tool else { return nil }
        }
        return record
    }

    package func saveCLILaunch(
        paneId: PaneId, sessionId: ZmxSessionID, label: String, argv: [String], cwd: String
    ) async throws {
        guard let executable = argv.first, !executable.isEmpty else { return }
        let path = executable.hasPrefix("/") ? executable : "/\(executable)"
        guard let rule = PaneResumeCommandRule(executablePath: path), let safeArgv = rule.relaunchArguments(argv)
        else { return }
        try await datastore.savePaneResumeCandidate(
            .init(
                paneId: paneId, sessionId: sessionId,
                invocation: .cliLaunch(label: label, argv: safeArgv, cwd: cwd), capturedAt: Date()))
    }

    package func clearCLILaunch(paneId: PaneId, sessionId: ZmxSessionID) async throws {
        try await datastore.clearPaneResumeCandidate(paneId: paneId, sessionId: sessionId, source: .cliLaunch)
    }

    package func capture(
        _ binding: ScrollbackPaneBinding, wrapperPID: Int32,
        hasLiveHook: @Sendable (PaneId) async -> Bool
    ) async throws {
        try await capture(
            binding, wrapperPID: wrapperPID, hasLiveHook: hasLiveHook,
            detector: .init(processes: DarwinPaneResumeProcessReader()))
    }

    func capture(
        _ binding: ScrollbackPaneBinding, wrapperPID: Int32,
        hasLiveHook: @Sendable (PaneId) async -> Bool, detector: PaneResumeDetector
    ) async throws {
        let previous = try await datastore.paneResumeCandidate(paneId: binding.paneID, sessionId: binding.sessionID)
        let hasCLILaunch = previous?.source == .cliLaunch
        if !hasCLILaunch, await hasLiveHook(binding.paneID) {
            if previous?.source == .detectedRule { try await clearDetectedCandidate(for: binding) }
            return
        }
        let detection = await detector.detect(wrapperPID: wrapperPID, inspectCommand: !hasCLILaunch)
        try Task.checkCancellation()
        switch detection {
        case .command(let invocation):
            if previous?.invocation == invocation { return }
            try await datastore.savePaneResumeCandidate(
                .init(
                    paneId: binding.paneID, sessionId: binding.sessionID, invocation: invocation, capturedAt: Date()))
        case .noCandidate:
            if previous?.source == .detectedRule { try await clearDetectedCandidate(for: binding) }
        case .shellIdle:
            if previous != nil { try await clearDetectedCandidate(for: binding) }
            if hasCLILaunch { try await clearCLILaunch(paneId: binding.paneID, sessionId: binding.sessionID) }
        case .unavailable:
            break
        }
    }

    private func clearDetectedCandidate(for binding: ScrollbackPaneBinding) async throws {
        try await datastore.clearPaneResumeCandidate(
            paneId: binding.paneID, sessionId: binding.sessionID, source: .detectedRule)
    }
}
