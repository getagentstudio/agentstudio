import AgentStudioIPCTransport
import AgentStudioPrimitives
import AgentStudioProgrammaticControl
import Foundation
import Testing

@testable import AgentStudioIPCClientCore

/// Records native calls behind the transport seam. Nothing here opens a socket,
/// discovers an app or waits: the live process gate, lease and settlement are
/// the parent's App port and its tests.
private final class NativeTransportRecorder: @unchecked Sendable {
    struct Report {
        let params: IPCNativeSessionEventParams
        let environment: [String: String]
        let remainingBudget: Duration
    }

    struct Ask {
        let params: IPCNativeRequestAskParams
        let environment: [String: String]
    }

    enum AskReply {
        case outcome(IPCPaneAskOutcome)
        case failure
    }

    private let lock = NSLock()
    private let disposition: IPCNativeSessionEventDisposition?
    private let askReply: AskReply
    private var recordedReports: [Report] = []
    private var recordedAsks: [Ask] = []

    /// A `nil` disposition makes the report call fail like an unreachable app.
    init(disposition: IPCNativeSessionEventDisposition? = .accepted, askReply: AskReply = .outcome(.expired)) {
        self.disposition = disposition
        self.askReply = askReply
    }

    var reports: [Report] { lock.withLock { recordedReports } }
    var asks: [Ask] { lock.withLock { recordedAsks } }

    var transport: ProviderNativeRequestTransport {
        ProviderNativeRequestTransport(
            report: { params, environment, deadline in
                self.lock.withLock {
                    self.recordedReports.append(
                        Report(params: params, environment: environment, remainingBudget: deadline.remainingBudget))
                }
                guard let disposition = self.disposition else { throw NativeTransportFailure() }
                return IPCNativeSessionEventResult(disposition: disposition, correlationId: params.correlationId)
            },
            ask: { params, environment, _ in
                self.lock.withLock { self.recordedAsks.append(Ask(params: params, environment: environment)) }
                switch self.askReply {
                case .outcome(let outcome): return outcome
                case .failure: throw NativeTransportFailure()
                }
            })
    }
}

private struct NativeTransportFailure: Error {}

private let wallClock = Date(timeIntervalSinceReferenceDate: 800_000_000)

private let paneLessMarkedEnvironment = [
    ProviderNativeHookPolicy.markerVariable: "1",
    "AGENTSTUDIO_CLI": "/fixture/agentstudio",
    "AGENTSTUDIO_IPC_SOCKET": "/fixture/agentstudio.sock",
]

private func claudePayload(
    event: String, sessionId: String = "claude-session-1", agentId: String? = nil,
    toolName: String = "Read", toolInput: String = #"{"file_path":"/recorded/file_path"}"#
) -> Data {
    let agent = agentId.map { #","agent_id":"\#($0)""# } ?? ""
    return Data(
        #"""
        {"session_id":"\#(sessionId)","hook_event_name":"\#(event)","prompt_id":"prompt-1","tool_name":"\#(toolName)","tool_use_id":"toolu_1","tool_input":\#(toolInput),"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Read","ruleContent":"//recorded/**"}],"behavior":"allow","destination":"session"}]\#(agent)}
        """#.utf8)
}

private func runClaude(
    event: String, input: Data, environment: [String: String] = paneLessMarkedEnvironment,
    recorder: NativeTransportRecorder, deadline: CallDeadline = CallDeadline(limit: CLIPolicy.hookCallLimit),
    output: @escaping (String) -> Void = { _ in }, askLimits: @escaping (Duration) -> Void = { _ in },
    reads: @escaping () -> Void = {}
) -> Int32? {
    ClaudeCodeHookInvocation.handle(
        ClaudeCodeHookInvocationInputs(
            arguments: ["hook", "claude", event], environment: environment,
            standardInput: {
                reads()
                return input
            },
            identifierGenerator: { UUIDv7.generate() }, diagnosticSink: { _ in }, deadline: deadline,
            wallNow: { wallClock }, standardOutputSink: output, nativeTransport: recorder.transport,
            askDeadline: { limit in
                askLimits(limit)
                return CallDeadline(limit: limit)
            }))
}

@Suite("Native hook reporting identity and silence")
struct ProviderHookNativeReportingTests {
    @Test("a marked pane-less Claude hook reports the decoded payload's own session, clearing inherited identities")
    func markedPaneLessHookUsesPayloadIdentity() throws {
        let recorder = NativeTransportRecorder()
        var environment = paneLessMarkedEnvironment
        environment["CLAUDE_CODE_SESSION_ID"] = "parent-claude"
        environment["CODEX_THREAD_ID"] = "parent-codex"
        environment["AGENTSTUDIO_AGENT_SESSION_ID"] = "override"
        environment["AGENTSTUDIO_SESSION_TOKEN"] = "parent-grant"
        var output: [String] = []
        var reads = 0
        let input = claudePayload(event: "PreToolUse", toolName: "Bash", toolInput: #"{"command":"ls","timeout":5}"#)

        let exit = runClaude(
            event: "PreToolUse", input: input, environment: environment, recorder: recorder,
            output: { output.append($0) }, reads: { reads += 1 })

        #expect(exit == 0)
        #expect(reads == 1)
        #expect(output.isEmpty)
        #expect(recorder.asks.isEmpty)
        let report = try #require(recorder.reports.first)
        #expect(recorder.reports.count == 1)
        #expect(report.params.provider.identifier == IPCNativeSessionProvider.claudeCode)
        #expect(report.params.event.name == .toolActivity)
        #expect(report.params.event.conversationId == "claude-session-1")
        #expect(report.params.event.toolId == "toolu_1")
        #expect(report.params.codexSocketPath == nil)
        #expect(
            report.params.toolSignature
                == (try IPCNativeToolSignature.signature(toolInputJSON: Data(#"{"timeout":5,"command":"ls"}"#.utf8))))
        #expect(report.environment["CLAUDE_CODE_SESSION_ID"] == "claude-session-1")
        for inherited in ["CODEX_THREAD_ID", "AGENTSTUDIO_AGENT_SESSION_ID", "AGENTSTUDIO_SESSION_TOKEN"] {
            #expect(report.environment[inherited] == nil, "\(inherited)")
        }
        #expect(report.environment["AGENTSTUDIO_CLI"] == "/fixture/agentstudio")
        #expect(report.environment["AGENTSTUDIO_IPC_SOCKET"] == "/fixture/agentstudio.sock")
        #expect(report.remainingBudget <= CLIPolicy.hookCallLimit)
    }

    @Test("the derived environment authenticates through the ordinary global resolver as one claim")
    func derivedEnvironmentResolvesOneClaim() throws {
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appending(path: "native-hook-absent-cache-\(UUIDv7.generate().uuidString)")
        var inherited = paneLessMarkedEnvironment
        inherited["CODEX_THREAD_ID"] = "parent-codex"
        inherited["ANTIGRAVITY_CONVERSATION_ID"] = "parent-agy"
        inherited["AGENTSTUDIO_AGENT_SESSION_ID"] = "override"
        let derived = try #require(
            ProviderNativeHookEnvironment.derive(
                environment: inherited, provider: IPCNativeSessionProvider.claudeCode, sessionId: "claude-session-1"))
        let global = try AgentStudioIPCClientArguments.parseGlobal(
            ["native.session.event"], environment: derived, now: wallClock,
            sessionTokenCacheDirectory: cacheDirectory, standardInputProvider: { Data() })
        let claim = IPCSessionClaim(provider: IPCNativeSessionProvider.claudeCode, sessionId: "claude-session-1")
        #expect(
            global.configuration.sessionAuthentication
                == .claim(claim, paneToken: nil, sessionToken: nil, usesCachedToken: false))
        #expect(global.configuration.socketPath == "/fixture/agentstudio.sock")

        var paneDerived = derived
        paneDerived["AGENTSTUDIO_PANE_TOKEN"] = "pane-token"
        let paneGlobal = try AgentStudioIPCClientArguments.parseGlobal(
            ["native.request.ask"], environment: paneDerived, now: wallClock,
            sessionTokenCacheDirectory: cacheDirectory, standardInputProvider: { Data() })
        #expect(paneGlobal.configuration.sessionAuthentication == .paneLogin(claim))

        let descriptors = try IPCCompiledInvocationResolver().resolve(
            arguments: ["native.session.event"], authenticationMethod: global.configuration.authenticationMethod,
            inputs: .init(examples: .init(illustrativeIdentifier: UUIDv7.generate())))
        #expect(descriptors.map(\.metadata.name) == ["auth.claimLocalSession", "native.session.event"])
        #expect(!FileManager.default.fileExists(atPath: cacheDirectory.path))
        #expect(
            ProviderNativeHookEnvironment.derive(environment: inherited, provider: "cursor", sessionId: "s") == nil)
        #expect(
            ProviderNativeHookEnvironment.derive(
                environment: inherited, provider: IPCNativeSessionProvider.codex, sessionId: "  ") == nil)
    }

    @Test("an unmarked hook outside a pane reads nothing and never reaches the transport")
    func unmarkedHookStaysSilent() {
        let recorder = NativeTransportRecorder()
        var reads = 0
        var environment = paneLessMarkedEnvironment
        environment.removeValue(forKey: ProviderNativeHookPolicy.markerVariable)
        let exit = runClaude(
            event: "PermissionRequest", input: claudePayload(event: "PermissionRequest"), environment: environment,
            recorder: recorder, reads: { reads += 1 })
        #expect(exit == 0)
        #expect(reads == 0)
        #expect(recorder.reports.isEmpty)
        #expect(recorder.asks.isEmpty)
    }

    @Test("background sessions and subagent payloads are excluded from native reporting and asks")
    func backgroundAndSubagentAreExcluded() {
        let background = NativeTransportRecorder()
        var environment = paneLessMarkedEnvironment
        environment["CLAUDE_CODE_SESSION_KIND"] = "bg"
        #expect(
            runClaude(
                event: "PermissionRequest", input: claudePayload(event: "PermissionRequest"),
                environment: environment, recorder: background) == 0)
        #expect(background.reports.isEmpty)
        #expect(background.asks.isEmpty)

        let subagent = NativeTransportRecorder()
        var output: [String] = []
        #expect(
            runClaude(
                event: "PermissionRequest", input: claudePayload(event: "PermissionRequest", agentId: "agent-7"),
                recorder: subagent, output: { output.append($0) }) == 0)
        #expect(subagent.reports.isEmpty)
        #expect(subagent.asks.isEmpty)
        #expect(output.isEmpty)
    }

    @Test("a spent short deadline reports nothing and never asks")
    func spentDeadlineReportsNothing() {
        let recorder = NativeTransportRecorder(
            askReply: .outcome(.answered(value: .decision(decision: .approve, reason: nil))))
        var output: [String] = []
        #expect(
            runClaude(
                event: "PermissionRequest", input: claudePayload(event: "PermissionRequest"), recorder: recorder,
                deadline: CallDeadline(limit: .zero), output: { output.append($0) }) == 0)
        #expect(recorder.reports.isEmpty)
        #expect(recorder.asks.isEmpty)
        #expect(output.isEmpty)
    }

    @Test("Codex reports its payload session within the original deadline and never prints or asks")
    func codexReportsWithoutDecision() throws {
        let recorder = NativeTransportRecorder()
        var environment = paneLessMarkedEnvironment
        environment["CLAUDE_CODE_SESSION_ID"] = "parent-claude"
        let input = Data(
            #"{"session_id":"thread-1","turn_id":"turn-1","hook_event_name":"PreToolUse","tool_name":"shell","tool_use_id":"call_1","tool_input":{"command":["git","status"]}}"#
                .utf8)
        let status = ProviderHookInvocation.runCodexHook(
            .init(
                eventName: "PreToolUse", environment: environment, standardInput: { input },
                correlationIdProvider: { UUIDv7.generate() }, delivery: unusedPaneDelivery,
                standardErrorSink: { _ in }, nativeTransport: recorder.transport))
        #expect(status == 0)
        #expect(recorder.asks.isEmpty)
        let report = try #require(recorder.reports.first)
        #expect(report.params.provider.identifier == IPCNativeSessionProvider.codex)
        #expect(report.params.event.conversationId == "thread-1")
        #expect(report.params.event.turnId == "turn-1")
        #expect(report.params.event.toolId == "call_1")
        #expect(
            report.params.toolSignature
                == (try IPCNativeToolSignature.signature(toolInputJSON: Data(#"{"command":["git","status"]}"#.utf8))))
        #expect(report.environment["CODEX_THREAD_ID"] == "thread-1")
        #expect(report.environment["CLAUDE_CODE_SESSION_ID"] == nil)
        #expect(report.remainingBudget <= CLIPolicy.hookCallLimit)
        #expect(
            report.params.codexSocketPath == NSHomeDirectory() + "/.codex/app-server-control/app-server-control.sock")

        let sessionEnd = NativeTransportRecorder()
        _ = ProviderHookInvocation.runCodexHook(
            .init(
                eventName: "SessionEnd", environment: paneLessMarkedEnvironment,
                standardInput: { Data(#"{"session_id":"thread-1","hook_event_name":"SessionEnd"}"#.utf8) },
                correlationIdProvider: { UUIDv7.generate() }, delivery: unusedPaneDelivery,
                standardErrorSink: { _ in }, nativeTransport: sessionEnd.transport))
        let endReport = try #require(sessionEnd.reports.first)
        #expect(endReport.params.event.name == .sessionEnd)
        #expect(endReport.remainingBudget <= CLIPolicy.synchronousLifecycleHookLimit)
    }

    @Test("a Codex report carries its own CODEX_HOME control socket candidate; other providers carry none")
    func codexSocketCandidateFollowsCodexHome() throws {
        let input = Data(#"{"session_id":"thread-1","hook_event_name":"SessionStart"}"#.utf8)
        func codexReport(codexHome: String?) throws -> IPCNativeSessionEventParams {
            let recorder = NativeTransportRecorder()
            var environment = paneLessMarkedEnvironment
            environment["CODEX_HOME"] = codexHome
            _ = ProviderHookInvocation.runCodexHook(
                .init(
                    eventName: "SessionStart", environment: environment, standardInput: { input },
                    correlationIdProvider: { UUIDv7.generate() }, delivery: unusedPaneDelivery,
                    standardErrorSink: { _ in }, nativeTransport: recorder.transport))
            return try #require(recorder.reports.first).params
        }
        let defaultCandidate = NSHomeDirectory() + "/.codex/app-server-control/app-server-control.sock"
        #expect(
            try codexReport(codexHome: "/custom/codex-home").codexSocketPath
                == "/custom/codex-home/app-server-control/app-server-control.sock")
        #expect(
            try codexReport(codexHome: "/custom/codex-home/").codexSocketPath
                == "/custom/codex-home/app-server-control/app-server-control.sock")
        #expect(try codexReport(codexHome: nil).codexSocketPath == defaultCandidate)
        #expect(try codexReport(codexHome: "").codexSocketPath == defaultCandidate)
        // A relative or NUL-bearing home is malformed: still reported, with no
        // candidate rather than a guess at a different home.
        let relative = try codexReport(codexHome: "relative/codex-home")
        #expect(relative.codexSocketPath == nil)
        #expect(relative.event.conversationId == "thread-1")
        #expect(try codexReport(codexHome: "/custom/\u{0}home").codexSocketPath == nil)

        #expect(
            ProviderNativeHookEnvironment.codexSocketCandidate(environment: [:], homeDirectory: "/Users/fixture")
                == "/Users/fixture/.codex/app-server-control/app-server-control.sock")
        #expect(ProviderNativeHookEnvironment.codexSocketCandidate(environment: [:], homeDirectory: "") == nil)

        var codexHomeEnvironment = paneLessMarkedEnvironment
        codexHomeEnvironment["CODEX_HOME"] = "/custom/codex-home"
        let claude = NativeTransportRecorder()
        _ = runClaude(
            event: "PreToolUse", input: claudePayload(event: "PreToolUse"), environment: codexHomeEnvironment,
            recorder: claude)
        #expect(try #require(claude.reports.first).params.codexSocketPath == nil)
        let agy = NativeTransportRecorder()
        _ = ProviderHookInvocation.runAgyHook(
            .init(
                eventName: "PreToolUse", environment: codexHomeEnvironment,
                standardInput: {
                    Data(
                        #"{"conversationId":"agy-1","hookEventName":"PreToolUse","invocationNum":"3","toolCall":{"id":"tool-1","name":"read_file"}}"#
                            .utf8)
                },
                correlationIdProvider: { UUIDv7.generate() }, delivery: unusedPaneDelivery,
                standardErrorSink: { _ in }, nativeTransport: agy.transport))
        #expect(try #require(agy.reports.first).params.codexSocketPath == nil)
    }

    @Test("Agy reports within its short deadline, never asks, and its wrapper protocol bytes are unchanged")
    func agyReportsOnlyAndKeepsProtocol() throws {
        let recorder = NativeTransportRecorder()
        let input = Data(
            #"{"conversationId":"agy-1","hookEventName":"PreToolUse","invocationNum":"3","toolCall":{"id":"tool-1","name":"read_file"}}"#
                .utf8)
        let status = ProviderHookInvocation.runAgyHook(
            .init(
                eventName: "PreToolUse", environment: paneLessMarkedEnvironment, standardInput: { input },
                correlationIdProvider: { UUIDv7.generate() }, delivery: unusedPaneDelivery,
                standardErrorSink: { _ in }, nativeTransport: recorder.transport))
        #expect(status == 0)
        #expect(recorder.asks.isEmpty)
        let report = try #require(recorder.reports.first)
        #expect(report.params.provider.identifier == IPCNativeSessionProvider.agy)
        #expect(report.params.event.toolId == "tool-1")
        #expect(report.params.toolSignature == nil)
        #expect(report.environment["ANTIGRAVITY_CONVERSATION_ID"] == "agy-1")
        #expect(report.remainingBudget <= CLIPolicy.asyncLifecycleHookLimit)

        let body = ProviderHookScript.body(provider: .agy, version: ProviderIntegrationVersion.current(for: .agy))
        let protocolPrefix = """
            #!/bin/sh
            # Agent Studio hook for agy, integration version 3. Installed by `agentstudio package install`.
            case "${1:-}" in
                Stop) printf '{"decision":""}\\n' ;;
                PreToolUse) printf '{"decision":"allow"}\\n' ;;
                *) printf '{}\\n' ;;
            esac

            """
        #expect(body.hasPrefix(protocolPrefix))
        #expect(body.contains(#"{ "$cli" hook agy "${1:-}" >/dev/null 2>&1; } 2>/dev/null"#))
    }
}

private let unusedPaneDelivery = ProviderHookDelivery(
    deliver: { _, _, _ in Issue.record("a pane-less hook must not use pane delivery") },
    recordRefusal: { _, _, _ in Issue.record("a pane-less hook must not record a pane refusal") },
    reportStatus: { _, _, _ in Issue.record("a pane-less hook must not report pane status") })

@Suite("Claude native PermissionRequest callback")
struct ClaudeNativePermissionTests {
    private static let allow =
        #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#

    @Test("an explicit approval prints allow, after reporting, with the human ask policy and readable tool input")
    func approvalPrintsAllow() throws {
        let recorder = NativeTransportRecorder(
            askReply: .outcome(.answered(value: .decision(decision: .approve, reason: nil))))
        var output: [String] = []
        var askLimits: [Duration] = []
        let exit = runClaude(
            event: "PermissionRequest", input: claudePayload(event: "PermissionRequest"), recorder: recorder,
            output: { output.append($0) }, askLimits: { askLimits.append($0) })
        #expect(exit == 0)
        #expect(output == [Self.allow])
        #expect(askLimits == [ProviderNativeHookPolicy.humanAnswerWait + ProviderNativeHookPolicy.askTransportMargin])
        let report = try #require(recorder.reports.first)
        #expect(report.params.event.name == .permission)
        let ask = try #require(recorder.asks.first)
        #expect(ask.params.provider == report.params.provider)
        #expect(ask.params.conversationId == "claude-session-1")
        #expect(ask.params.turnId == "prompt-1")
        #expect(ask.params.turnId == report.params.event.turnId)
        #expect(ask.params.toolName == "Read")
        #expect(ask.params.toolId == "toolu_1")
        #expect(ask.params.toolSignature == report.params.toolSignature)
        #expect(ask.params.reason == .approval)
        #expect(ask.params.form == .approval)
        #expect(ask.params.deadline == wallClock.addingTimeInterval(60))
        #expect(ask.params.requestId != ask.params.correlationId)
        #expect(ask.params.requestId.uuid.6 >> 4 == 7)
        #expect(ask.params.body.contains("Read"))
        #expect(ask.params.body.contains("/recorded/file_path"))
        #expect(!ask.params.body.contains("addRules"))
        #expect(ask.environment["CLAUDE_CODE_SESSION_ID"] == "claude-session-1")
    }

    @Test("a callback without a native turn identity asks with none rather than an inferred one")
    func absentTurnIdentityStaysAbsent() throws {
        for promptField in ["", #""prompt_id":"","#] {
            let recorder = NativeTransportRecorder()
            let input = Data(
                #"{"session_id":"claude-session-1","hook_event_name":"PermissionRequest",\#(promptField)"tool_name":"Read","tool_input":{"file_path":"/recorded/file_path"}}"#
                    .utf8)
            _ = runClaude(event: "PermissionRequest", input: input, recorder: recorder)
            let ask = try #require(recorder.asks.first)
            #expect(ask.params.turnId == nil)
            #expect(ask.params.toolId == nil)
            let encoded = try #require(
                JSONSerialization.jsonObject(with: JSONEncoder().encode(ask.params)) as? [String: Any])
            #expect(encoded["turnId"] == nil)
        }
    }

    @Test("an explicit denial prints deny with the optional message")
    func denialPrintsDeny() {
        let recorder = NativeTransportRecorder(
            askReply: .outcome(.answered(value: .decision(decision: .deny, reason: "Not now"))))
        var output: [String] = []
        _ = runClaude(
            event: "PermissionRequest", input: claudePayload(event: "PermissionRequest"), recorder: recorder,
            output: { output.append($0) })
        #expect(
            output == [
                #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"Not now"},"hookEventName":"PermissionRequest"}}"#
            ])
    }

    @Test(
        "withdrawal, staleness, expiry, hand-back, mismatched answers and transport failure print nothing",
        arguments: [
            NativeTransportRecorder.AskReply.outcome(.withdrawn), .outcome(.stale), .outcome(.expired),
            .outcome(.handedBack), .outcome(.answered(value: .text(value: "yes"))),
            .outcome(.answered(value: .choices(ids: ["0"]))), .failure,
        ].indices)
    fileprivate func nonAnswersPrintNothing(caseIndex: Int) {
        let replies: [NativeTransportRecorder.AskReply] = [
            .outcome(.withdrawn), .outcome(.stale), .outcome(.expired), .outcome(.handedBack),
            .outcome(.answered(value: .text(value: "yes"))), .outcome(.answered(value: .choices(ids: ["0"]))),
            .failure,
        ]
        let recorder = NativeTransportRecorder(askReply: replies[caseIndex])
        var output: [String] = []
        #expect(
            runClaude(
                event: "PermissionRequest", input: claudePayload(event: "PermissionRequest"), recorder: recorder,
                output: { output.append($0) }) == 0)
        #expect(recorder.asks.count == 1)
        #expect(output.isEmpty)
    }

    @Test("an ignored or failed native report never opens an ask", arguments: [true, false])
    func unacceptedReportSkipsAsk(ignored: Bool) {
        let recorder = NativeTransportRecorder(
            disposition: ignored ? .ignored : nil,
            askReply: .outcome(.answered(value: .decision(decision: .approve, reason: nil))))
        var output: [String] = []
        _ = runClaude(
            event: "PermissionRequest", input: claudePayload(event: "PermissionRequest"), recorder: recorder,
            output: { output.append($0) })
        #expect(recorder.reports.count == 1)
        #expect(recorder.asks.isEmpty)
        #expect(output.isEmpty)
    }

    @Test("ExitPlanMode, an oversized body and a mismatched announced event never ask")
    func unsupportedRequestsNeverAsk() {
        let approve = NativeTransportRecorder.AskReply.outcome(
            .answered(value: .decision(decision: .approve, reason: nil)))
        let plan = NativeTransportRecorder(askReply: approve)
        _ = runClaude(
            event: "PermissionRequest",
            input: claudePayload(event: "PermissionRequest", toolName: "ExitPlanMode", toolInput: #"{"plan":"p"}"#),
            recorder: plan)
        #expect(plan.reports.count == 1)
        #expect(plan.asks.isEmpty)

        let oversized = NativeTransportRecorder(askReply: approve)
        let large = String(repeating: "x", count: ProviderNativeAskLimits.maximumBodyBytes)
        _ = runClaude(
            event: "PermissionRequest",
            input: claudePayload(event: "PermissionRequest", toolName: "Write", toolInput: #"{"content":"\#(large)"}"#),
            recorder: oversized)
        #expect(oversized.asks.isEmpty)

        let mismatched = NativeTransportRecorder(askReply: approve)
        var output: [String] = []
        _ = runClaude(
            event: "PreToolUse", input: claudePayload(event: "PermissionRequest"), recorder: mismatched,
            output: { output.append($0) })
        #expect(mismatched.asks.isEmpty)
        #expect(output.isEmpty)
    }

    @Test("AskUserQuestion answers carry every original field plus answers keyed by exact question text")
    func questionAnswerKeepsOriginalInput() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/claude-code-2.1.286/AskUserQuestion.PermissionRequest.json")
        let input = try Data(contentsOf: fixture)
        let recorder = NativeTransportRecorder(askReply: .outcome(.answered(value: .choices(ids: ["1"]))))
        var output: [String] = []
        _ = runClaude(event: "PermissionRequest", input: input, recorder: recorder, output: { output.append($0) })
        let ask = try #require(recorder.asks.first)
        #expect(ask.params.reason == .question)
        #expect(
            ask.params.form
                == .choice(
                    options: [.init(id: "0", label: "Option A"), .init(id: "1", label: "Option B")],
                    allowsMultiple: false))
        #expect(ask.params.body.contains("Choose a fixture option?"))
        let printed = try #require(output.first)
        #expect(output.count == 1)
        let document = try #require(
            JSONSerialization.jsonObject(with: Data(printed.utf8)) as? [String: Any])
        let specific = try #require(document["hookSpecificOutput"] as? [String: Any])
        #expect(specific["hookEventName"] as? String == "PermissionRequest")
        let decision = try #require(specific["decision"] as? [String: Any])
        #expect(decision["behavior"] as? String == "allow")
        let updated = try #require(decision["updatedInput"] as? [String: Any])
        let payload = try #require(JSONSerialization.jsonObject(with: input) as? [String: Any])
        let original = try #require(payload["tool_input"] as? [String: Any])
        #expect((updated["questions"] as? NSArray)?.isEqual(original["questions"]) == true)
        #expect(updated["answers"] as? [String: String] == ["Choose a fixture option?": "Option B"])
        #expect(Set(updated.keys) == Set(original.keys).union(["answers"]))
    }

    @Test("several questions use one reversible elicitation form; multi-select joins in option order")
    func multipleQuestionsMapReversibly() throws {
        let input: [String: Any] = [
            "questions": [
                [
                    "question": "Which branch?", "header": "Branch", "multiSelect": false,
                    "options": [["label": "main", "description": "d"], ["label": "dev", "description": "d"]],
                ],
                [
                    "question": "Which checks?", "header": "Checks", "multiSelect": true,
                    "options": [
                        ["label": "lint", "description": "d"], ["label": "test", "description": "d"],
                        ["label": "build", "description": "d"],
                    ],
                ],
            ],
            "extra": ["kept": true],
        ]
        let plan = try #require(ClaudeNativePermissionPlan.make(toolName: "AskUserQuestion", toolInput: input))
        guard case .elicitation(let schema) = plan.form else {
            Issue.record("expected an elicitation form")
            return
        }
        #expect(schema.properties.map(\.name) == ["q0", "q1o0", "q1o1", "q1o2"])
        #expect(schema.required == ["q0"])
        #expect(
            schema.properties.first?.type
                == .string(choices: ["main", "dev"], minLength: nil, maxLength: nil, format: nil))
        let answer = IPCPaneAskOutcome.answered(
            value: .form(
                values: .init(properties: [
                    "q0": .string(value: "dev"), "q1o2": .boolean(value: true), "q1o0": .boolean(value: true),
                    "q1o1": .boolean(value: false),
                ])))
        let printed = try #require(plan.decisionOutput(for: answer))
        let document = try #require(JSONSerialization.jsonObject(with: Data(printed.utf8)) as? [String: Any])
        let decision = try #require(
            (document["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
        let updated = try #require(decision["updatedInput"] as? [String: Any])
        #expect(updated["answers"] as? [String: String] == ["Which branch?": "dev", "Which checks?": "lint, build"])
        #expect((updated["extra"] as? [String: Bool]) == ["kept": true])

        let noneSelected = IPCPaneAskOutcome.answered(
            value: .form(values: .init(properties: ["q0": .string(value: "dev")])))
        #expect(plan.decisionOutput(for: noneSelected) == nil)
        let unknownChoice = IPCPaneAskOutcome.answered(
            value: .form(values: .init(properties: ["q0": .string(value: "other"), "q1o0": .boolean(value: true)])))
        #expect(plan.decisionOutput(for: unknownChoice) == nil)
        let extraField = IPCPaneAskOutcome.answered(
            value: .form(
                values: .init(properties: [
                    "q0": .string(value: "dev"), "q1o0": .boolean(value: true), "q9": .string(value: "x"),
                ])))
        #expect(plan.decisionOutput(for: extraField) == nil)
    }

    @Test("duplicate question texts, oversized choices and unrepresentable forms produce no plan")
    func unrepresentableQuestionsHaveNoPlan() {
        let question: (String) -> [String: Any] = { text in
            ["question": text, "header": "H", "multiSelect": false, "options": [["label": "A", "description": "d"]]]
        }
        #expect(
            ClaudeNativePermissionPlan.make(
                toolName: "AskUserQuestion", toolInput: ["questions": [question("Same?"), question("Same?")]]) == nil)
        let manyOptions = (0...ProviderNativeAskLimits.maximumChoices).map { ["label": "L\($0)", "description": "d"] }
        #expect(
            ClaudeNativePermissionPlan.make(
                toolName: "AskUserQuestion",
                toolInput: [
                    "questions": [["question": "Q?", "header": "H", "multiSelect": false, "options": manyOptions]]
                ])
                == nil)
        let manyBooleans = (0..<3).map { index -> [String: Any] in
            [
                "question": "Q\(index)?", "header": "H", "multiSelect": true,
                "options": (0..<6).map { ["label": "L\($0)", "description": "d"] },
            ]
        }
        #expect(
            ClaudeNativePermissionPlan.make(toolName: "AskUserQuestion", toolInput: ["questions": manyBooleans]) == nil)
        #expect(ClaudeNativePermissionPlan.make(toolName: "ExitPlanMode", toolInput: ["plan": "p"]) == nil)
    }
}
