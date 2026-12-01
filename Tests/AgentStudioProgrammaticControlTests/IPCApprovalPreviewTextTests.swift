import AgentStudioProgrammaticControl
import Foundation
import Testing

@Suite("IPC approval preview text")
struct IPCApprovalPreviewTextTests {
    @Test("Terminal input displays escaped keystrokes and a trailing Enter")
    func terminalInputUsesOneLine() {
        let preview = IPCApprovalPreviewText.terminalInput("type\ttext\r\n\u{1B}\"\\\n")
        #expect(preview == #"Send terminal input "type\ttext\r\n\u{1B}\"\\\n" · Ends with Enter"#)
        #expect(!IPCApprovalPreviewText.terminalInput("unterminated").contains("Ends with Enter"))
    }

    @Test("The full terminal preview preserves a command after a long prefix and escapes its trailing Enter")
    func terminalInputPreservesFullEscapedTail() {
        let prefix = String(repeating: "x", count: 220)
        let preview = IPCApprovalPreviewText.terminalInput(prefix + "\t; printf 'approval-tail'\r\n")
        #expect(preview == "Send terminal input \"\(prefix)\\t; printf 'approval-tail'\\r\\n\" · Ends with Enter")
    }

    @Test("Launch preview includes every admitted argument and names the preset and directory")
    func launchIncludesEveryArgument() async {
        let longArgument = String(repeating: "x", count: 220)
        let arguments = ["--model", "test model", "", longArgument, "final\nargument"]
        let launch = IPCPaneLaunchSpec.preset(agent: .codex, extraArgs: arguments)
        let preview = await IPCApprovalPreviewText.paneLaunch(
            launch, argv: ["/opt/homebrew/bin/codex"] + arguments, workingDirectory: "/tmp/Project One")
        let command = [
            #""/opt/homebrew/bin/codex""#, #""--model""#, #""test model""#, "\"\"",
            "\"\(longArgument)\"", #""final\nargument""#,
        ].joined(separator: " ")
        #expect(preview == "Start codex\n\(command)\nWorking directory · \"/tmp/Project One\"")
    }

    @Test("Target titles escape controls and retain the distinguishing ID suffix")
    func targetLabelsUseTitleAndSuffix() throws {
        let id = try #require(UUID(uuidString: "01234567-1234-7456-8567-1234AABBCCDD"))
        #expect(
            IPCApprovalPreviewText.destination("Pane", title: "Build\nLogs\u{202E}", id: id)
                == #"Pane Build\nLogs\u{202E} · AABBCCDD"#)
    }
}
