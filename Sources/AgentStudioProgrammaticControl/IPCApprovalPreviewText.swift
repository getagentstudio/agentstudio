import Foundation

/// Display text for the local approval card. Escaping here never changes the admitted action.
package enum IPCApprovalPreviewText {
    package static func terminalInput(_ input: String) -> String {
        let preview = escaped(input, limit: 140, quoting: true)
        let endsWithEnter = input.unicodeScalars.last == "\n" || input.unicodeScalars.last == "\r"
        return "Send terminal input \"\(preview)\"" + (endsWithEnter ? " · Ends with Enter" : "")
    }

    @concurrent nonisolated package static func paneLaunch(
        _ launch: IPCPaneLaunchSpec, argv: [String], workingDirectory: String
    ) async -> String {
        let heading: String
        switch launch {
        case .preset(let agent, _): heading = "Start \(agent.rawValue)"
        case .command: heading = "Start command"
        }
        // The IPC request bounds the input. Display every admitted argument in the scrollable card.
        let command = argv.map { "\"\(escaped($0, quoting: true))\"" }.joined(separator: " ")
        return "\(heading)\n\(command)\nWorking directory · \"\(escaped(workingDirectory, quoting: true))\""
    }

    package static func destination(_ kind: String, title: String?, id: UUID) -> String {
        let name = title.map { escaped($0, limit: 80, quoting: false) }
        let target = name.flatMap { $0.isEmpty ? nil : "\(kind) \($0)" } ?? kind
        return "\(target) · \(id.uuidString.suffix(8))"
    }

    private static func escaped(_ input: String, limit: Int? = nil, quoting: Bool) -> String {
        var rendered = ""
        var remaining = limit.map { max(0, $0 - 1) }
        for scalar in input.unicodeScalars {
            let token = escape(scalar, quoting: quoting)
            if let budget = remaining {
                let length = token.unicodeScalars.count
                guard length <= budget else { return rendered + "…" }
                remaining = budget - length
            }
            rendered += token
        }
        return rendered
    }

    private static func escape(_ scalar: Unicode.Scalar, quoting: Bool) -> String {
        switch scalar {
        case "\\": "\\\\"
        case "\"": quoting ? "\\\"" : "\""
        case "\n": "\\n"
        case "\r": "\\r"
        case "\t": "\\t"
        default:
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            default: String(scalar)
            }
        }
    }
}
