import AgentStudioAppIPC
import AgentStudioDeadlineTestSupport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestSupport
import Foundation
import Testing

@Suite("Guarded terminal approval through the CLI", .serialized)
struct AppIPCTerminalApprovalCLITests {
    @Test(
        "Guarded terminal commands preserve the owner's approval outcome in CLI stderr",
        arguments: TerminalMethod.allCases, Resolution.allCases)
    func preservesApprovalError(method: TerminalMethod, resolution: Resolution) async throws {
        let paneId = UUIDv7.generate()
        let workspaceId = UUIDv7.generate()
        let panes = [makePaneSummary(id: paneId, ordinal: 1)]
        let (facts, sink) = AsyncStream.makeStream(of: ApprovalFact.self)
        let clock = TestPushClock(pendingSleepFactSink: { fact in
            if case .registrationSettled(let deadline, _) = fact {
                sink.yield(.expiryRegistered(deadline))
            }
        })
        let observer = TerminalApprovalObserver(sink: sink)
        let clientDeadline = ControlledDeadlineDriver()
        defer {
            sink.finish()
            clientDeadline.close()
        }
        let outcome = try await withLiveServer(
            makeFixture: {
                try LiveServerFixture(
                    channel: .stable, panes: panes, workspaceId: workspaceId,
                    queryPort: FakeQueryPort(panes: panes, workspaceId: workspaceId),
                    runtimePort: FakeRuntimePort(successfulPaneId: paneId),
                    actionApprovalObserver: observer, actionApprovalClock: clock)
            },
            body: { fixture in
                try fixture.server.start()
                let cli = Task {
                    defer { sink.finish() }
                    var environment = ["AGENTSTUDIO_IPC_SOCKET": fixture.paths.socketURL.path]
                    if method == .send { environment["CODEX_THREAD_ID"] = "terminal-approval-fixture" }
                    return await runClientCommandLineOffCooperativePool(
                        arguments: method.arguments(paneId: paneId),
                        environment: environment,
                        deadlineTiming: clientDeadline.timing)
                }
                do {
                    try await settle(resolution, facts: facts, fixture: fixture, clock: clock, method: method)
                    return await cli.value
                } catch {
                    clientDeadline.cancel()
                    _ = await cli.value
                    throw error
                }
            })

        #expect(outcome.exitCode == 1)
        #expect(outcome.standardOutput.isEmpty)
        let lastLine = try #require(outcome.standardError.split(separator: "\n").last, "CLI stderr was empty")
        let error = try JSONDecoder().decode(CLIApprovalError.self, from: Data(lastLine.utf8))
        #expect(error.reason == resolution.rawValue, "Full CLI stderr: \(outcome.standardError)")
    }

    private func settle(
        _ resolution: Resolution, facts: AsyncStream<ApprovalFact>, fixture: LiveServerFixture, clock: TestPushClock,
        method: TerminalMethod
    ) async throws {
        var prompt: IPCApprovalPromptModel?
        var expiryDeadline: TestPushClock.Instant?
        // The command's completion closes the stream even if it exits before admission.
        for await fact in facts {
            switch fact {
            case .pending(let pending):
                let label = method == .send ? "Claimed codex" : "Local caller"
                #expect(pending.requesterLabel == "\(label) · pid \(ProcessInfo.processInfo.processIdentifier)")
                try #require(pending.defaultScope == .workspace(fixture.workspaceId))
                try #require(pending.actions.map(\.method) == [method.rawValue])
                if method == .send {
                    let expected = #"Send terminal input "approval regression\n" · Ends with Enter"#
                    #expect(pending.actions.first?.summary == expected)
                }
                prompt = pending
            case .expiryRegistered(let deadline):
                expiryDeadline = deadline
            }
            guard let prompt else { continue }
            switch resolution {
            case .deny:
                let decision = IPCApprovalDecision.deny(reason: nil)
                try #require(
                    try await fixture.server.resolveActionApproval(requestId: prompt.requestId, decision: decision)
                        == decision)
                return
            case .expire:
                guard let expiryDeadline else { continue }
                try #require(clock.pendingSleepDeadlines == [expiryDeadline])
                clock.advance(to: expiryDeadline)
                return
            }
        }
        Issue.record("CLI exited before \(method.rawValue) reached \(resolution.rawValue) approval state")
    }

    enum TerminalMethod: String, CaseIterable, Sendable {
        case send = "terminal.send"
        case status = "terminal.status"

        func arguments(paneId: UUID) -> [String] {
            let target = [rawValue, "--handle", paneId.uuidString]
            return self == .send ? target + ["--input", "approval regression\n"] : target
        }
    }

    enum Resolution: String, CaseIterable, Sendable {
        case deny = "approvalDenied"
        case expire = "approvalExpired"
    }
}

private struct CLIApprovalError: Decodable {
    let reason: String
}

private enum ApprovalFact: Sendable {
    case pending(IPCApprovalPromptModel)
    case expiryRegistered(TestPushClock.Instant)
}

private struct TerminalApprovalObserver: AppIPCActionApprovalObserver {
    let sink: AsyncStream<ApprovalFact>.Continuation

    func pendingApprovalsDidChange(_ approvals: [IPCApprovalPromptModel]) {
        for approval in approvals { sink.yield(.pending(approval)) }
    }

    func activeGrantsDidChange(_: [IPCTimedSessionGrant]) {}
    func actionDidSettle(_: ActionApprovalBroker.Settlement) {}
}
