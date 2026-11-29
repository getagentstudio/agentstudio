import AgentStudioCore
import Foundation

/// Only recognized process executable paths reach argv inspection. The replayed
/// command is built from a fixed launcher and the rule's accepted tokens.
struct PaneResumeCommandRule: Sendable {
    let tool: DetectedResumeTool
    private let launcher: String
    private let wrappedCursor: Bool

    init?(executablePath: String) {
        guard executablePath.hasPrefix("/") else { return nil }
        let components = executablePath.split(separator: "/")
        guard let executable = components.last else { return nil }
        wrappedCursor =
            executable == "node"
            && components.suffix(4).prefix(2).elementsEqual(["cursor-agent", "versions"])
        if components.suffix(3).dropLast().elementsEqual(["claude", "versions"]) {
            tool = .claude
            launcher = "claude"
        } else if wrappedCursor || executable == "cursor-agent" {
            tool = .cursor
            launcher = "cursor-agent"
        } else if let direct = DetectedResumeTool(rawValue: String(executable)) {
            tool = direct
            launcher = direct.rawValue
        } else {
            return nil
        }
    }

    func relaunchArguments(_ observed: [String]) -> [String]? {
        guard !observed.isEmpty else { return nil }
        let arguments: ArraySlice<String>
        if wrappedCursor {
            guard observed.count >= 2, Self.isCursorScript(observed[1]) else { return nil }
            arguments = observed.dropFirst(2)
        } else {
            arguments = observed.dropFirst()
        }
        switch tool {
        case .claude:
            if arguments.isEmpty || arguments.elementsEqual(["--continue"]) {
                return [launcher] + arguments
            }
            if arguments.count == 2, arguments.first == "--resume", Self.isSessionID(arguments.last) {
                return [launcher] + arguments
            }
        case .codex:
            if arguments.isEmpty || arguments.elementsEqual(["--no-daemon"]) {
                return [launcher, "--no-daemon"]
            }
            if arguments.count == 2, arguments.first == "resume", let sessionId = arguments.last,
                Self.isSessionID(sessionId)
            {
                return [launcher, "resume", "--no-daemon", sessionId]
            }
            if arguments.count == 3, arguments.prefix(2).elementsEqual(["resume", "--no-daemon"]),
                Self.isSessionID(arguments.last)
            {
                return [launcher] + arguments
            }
        case .agy, .cursor:
            if arguments.isEmpty { return [launcher] }
            if arguments.count == 2, arguments.first == "--resume", let sessionID = arguments.last,
                Self.isSafeResumeSessionID(sessionID)
            {
                return [launcher, "--resume", sessionID]
            }
        case .ssh:
            if arguments.count == 1, let destination = arguments.first, Self.isSSHDestination(destination) {
                return [launcher, destination]
            }
        }
        return nil
    }

    private static func isSessionID(_ value: String?) -> Bool {
        guard let value else { return false }
        return UUID(uuidString: value) != nil
    }

    private static func isSafeResumeSessionID(_ value: String) -> Bool {
        let bytes = value.utf8
        // The ID is replayed as a separate argv element. Keep option-shaped
        // values out of that position as well as shell metacharacters.
        guard (1...128).contains(bytes.count), bytes.first != 45 else { return false }
        return bytes.allSatisfy { isASCIIAlphanumeric($0) || $0 == 45 || $0 == 46 || $0 == 95 }
    }

    private static func isCursorScript(_ value: String) -> Bool {
        let components = value.split(separator: "/")
        guard value.hasPrefix("/"), components.contains("cursor-agent"), components.contains("versions"),
            let script = components.last
        else { return false }
        return script.hasSuffix(".js") || script.hasSuffix(".mjs") || script.hasSuffix(".cjs")
    }

    private static func isSSHDestination(_ value: String) -> Bool {
        guard value.utf8.count <= 255 else { return false }
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count) else { return false }
        return parts.allSatisfy { part in
            guard let first = part.utf8.first, isASCIIAlphanumeric(first) else { return false }
            return part.utf8.allSatisfy { isASCIIAlphanumeric($0) || $0 == 45 || $0 == 46 || $0 == 95 }
        }
    }

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }
}
