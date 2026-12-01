import AgentStudioCore
import Foundation

extension TerminalColdRestorePlanBuilder {
    package static func applyingResumeEvidence(
        _ evidence: ResumeEvidence, providerIdentifier: String, providerSessionId: String,
        to plan: TerminalColdRestorePlan
    ) -> TerminalColdRestorePlan {
        let invocation: ResumeInvocation?
        let outcome: String
        switch evidence {
        case .knownExited:
            invocation = nil
            outcome = ""
        case .interruptedCandidate(let candidate):
            invocation = candidate
            if case .providerSession(let provider, let sessionId, _) = candidate {
                outcome = "Resumed \(provider.displayName) session \(sessionId.rawValue.prefix(8)) after restart"
            } else {
                outcome = ""
            }
        case .unknown:
            invocation = nil
            let provider =
                ResumeProvider(providerIdentifier: providerIdentifier)?.displayName
                ?? (providerIdentifier == "cursor" ? "Cursor" : providerIdentifier)
            let printable = providerSessionId.unicodeScalars.filter { (32...126).contains($0.value) }.map { String($0) }
                .joined()
            let shortId = String(printable.prefix(8))
            let identity = shortId.isEmpty ? provider : "\(provider) session \(shortId)"
            outcome = "Could not determine whether \(identity) exited; resume it manually."
        }
        return composingOutcome(outcome, invocation: invocation, onto: plan)
    }

    package static func applyingStoredResume(
        _ record: PaneResumeRecord, to plan: TerminalColdRestorePlan
    ) -> TerminalColdRestorePlan {
        guard plan.resume == nil, record.sessionId == plan.sessionID else { return plan }
        return composingOutcome("", invocation: record.invocation, onto: plan)
    }

    package static func applyingUncheckedAgentStateNotice(to plan: TerminalColdRestorePlan) -> TerminalColdRestorePlan {
        composingOutcome(
            "Agent state couldn't be checked before restore; if an agent was running here, resume it manually.",
            invocation: nil, onto: plan)
    }

    private static func composingOutcome(
        _ outcome: String, invocation: ResumeInvocation?, onto plan: TerminalColdRestorePlan
    ) -> TerminalColdRestorePlan {
        TerminalColdRestorePlan(
            zmxExecutable: plan.zmxExecutable, zmxDirectory: plan.zmxDirectory, sessionID: plan.sessionID,
            loginShell: plan.loginShell, folderCandidates: plan.folderCandidates,
            notice: .init(
                linesByCandidateIndex: plan.notice.linesByCandidateIndex.map {
                    outcome.isEmpty ? $0 : "\($0)\n\(outcome)"
                }),
            replayFile: plan.replayFile, resume: invocation, attemptID: plan.attemptID,
            outcomeMarkerFile: plan.outcomeMarkerFile)
    }
}
