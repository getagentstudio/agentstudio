import AgentStudioCore
import AgentStudioInfrastructure
import Darwin
import Foundation

/// Read only the current attempt's private, atomically published shell outcome.
struct TerminalRecoveryOutcomeMarker: Sendable {
    struct Outcome: Equatable, Sendable {
        let scrollbackReplayed: Bool
        let resumedTool: DetectedResumeTool?
    }

    let file: URL
    private let directory: URL

    @concurrent nonisolated static func reserve() async -> Self? {
        let name = "agentstudio-recovery-\(UUIDv7.generate().uuidString.lowercased())"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        guard Darwin.mkdir(directory.path, 0o700) == 0 else { return nil }
        return Self(file: directory.appendingPathComponent("outcome"), directory: directory)
    }

    @concurrent nonisolated func read() async -> Outcome? {
        let descriptor = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { Darwin.close(descriptor) }

        var bytes = [UInt8](repeating: 0, count: 64)
        var information = stat()
        guard fstat(descriptor, &information) == 0,
            information.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            information.st_uid == geteuid(), information.st_mode & 0o077 == 0,
            information.st_size > 0, information.st_size < bytes.count
        else { return nil }

        let count = bytes.withUnsafeMutableBytes {
            Darwin.read(descriptor, $0.baseAddress, $0.count)
        }
        guard count == information.st_size,
            let contents = String(bytes: bytes.prefix(count), encoding: .utf8)
        else { return nil }

        let lines = contents.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count == 3, lines[2].isEmpty, lines[1].hasPrefix("resumed=") else { return nil }
        let replayed: Bool
        switch lines[0] {
        case "replayed=0": replayed = false
        case "replayed=1": replayed = true
        default: return nil
        }
        let tool = lines[1].dropFirst("resumed=".count)
        if tool == "none" { return Outcome(scrollbackReplayed: replayed, resumedTool: nil) }
        guard let resumedTool = DetectedResumeTool(rawValue: String(tool)) else { return nil }
        return Outcome(scrollbackReplayed: replayed, resumedTool: resumedTool)
    }

    @concurrent nonisolated func discard() async {
        // Move the entire owned directory first. A delayed writer can then
        // neither publish a marker nor leave a temporary file at its old path.
        let retired = directory.deletingLastPathComponent().appendingPathComponent(
            "\(directory.lastPathComponent)-retired", isDirectory: true)
        if Darwin.renamex_np(directory.path, retired.path, UInt32(RENAME_EXCL)) == 0 {
            try? FileManager.default.removeItem(at: retired)
        }
    }
}
