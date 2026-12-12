import AgentStudioPrimitives
import AgentStudioProgrammaticControl
import Testing

@testable import AgentStudioIPCClientCore

@Suite("Hook Agent Line projection")
struct ProviderHookAgentLineTests {
    @Test(
        "tool names select fixed captions without exposing raw tool text",
        arguments: [
            ("Read", "Reading files"), ("apply_patch", "Editing files"),
            ("run_command", "Running a command"), ("private-tool-text", "Using a tool"),
        ])
    func toolCaptions(name: String, expected: String) {
        #expect(ProviderHookAgentLine.update(for: event(.toolActivity, tool: name)) == .set(expected))
    }

    @Test("terminal turn facts clear progress", arguments: [IPCSessionEventName.turnDone, .turnAbort, .turnFailed])
    func terminalFactsClear(name: IPCSessionEventName) {
        #expect(ProviderHookAgentLine.update(for: event(name)) == .clear)
    }

    @Test(
        "identity and subagent facts never allocate a line write",
        arguments: [IPCSessionEventName.sessionStart, .sessionEnd, .subagentActivity])
    func unrelatedFactsPreserve(name: IPCSessionEventName) {
        #expect(ProviderHookAgentLine.update(for: event(name)) == nil)
    }

    private func event(_ name: IPCSessionEventName, tool: String? = nil) -> IPCSessionEventIdentity {
        var fields = IPCSessionProviderEventFields()
        fields.toolName = tool
        return .init(
            name: name, conversationId: "fixture", turnId: "turn", requestId: nil, toolId: "tool",
            subagentId: nil, occurrenceId: UUIDv7.generate(), providerFields: fields)
    }
}
