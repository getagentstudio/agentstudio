import AgentStudioPrimitives
import AgentStudioProgrammaticControl
import CryptoKit
import Darwin
import Foundation

/// Stores only timed credentials for a named caller on one endpoint. The server
/// remains the authority for whether a credential is valid and what it covers.
struct IPCClientSessionTokenCache: Equatable, Sendable {
    let directory: URL
    let entryName: String

    init?(
        socketPath: String, claim: IPCSessionClaim?,
        directory: URL? = nil
    ) {
        guard let claim, !claim.sessionId.isEmpty else { return nil }
        self.directory =
            directory ?? FileManager.default.temporaryDirectory.appending(path: "agentstudio-session-tokens")
        let key = [socketPath, claim.provider, claim.sessionId].joined(separator: "\0")
        entryName = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func token(now: Date) -> String? {
        guard let directoryDescriptor = openDirectory(create: false) else { return nil }
        defer { close(directoryDescriptor) }
        let descriptor = openat(directoryDescriptor, entryName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_uid == getuid(),
            status.st_mode & (S_IFMT | 0o7777) == S_IFREG | 0o600,
            status.st_size > 0, status.st_size <= Self.maximumEntryBytes,
            let bytes = try? file.read(upToCount: Self.maximumEntryBytes + 1), bytes.count <= Self.maximumEntryBytes,
            let entry = try? JSONDecoder().decode(Entry.self, from: bytes), entry.expiresAt > now,
            !entry.token.isEmpty
        else { return nil }
        return entry.token
    }

    func store(_ token: String, expiresAt: Date, now: Date) {
        guard !token.isEmpty, expiresAt > now,
            let bytes = try? JSONEncoder().encode(Entry(token: token, expiresAt: expiresAt)),
            bytes.count <= Self.maximumEntryBytes, let directoryDescriptor = openDirectory(create: true)
        else { return }
        defer { close(directoryDescriptor) }
        let temporaryName = ".\(UUIDv7.generate().uuidString).tmp"
        let descriptor = openat(
            directoryDescriptor, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { unlinkat(directoryDescriptor, temporaryName, 0) }
        guard fchmod(descriptor, 0o600) == 0, (try? file.write(contentsOf: bytes)) != nil else { return }
        _ = renameat(directoryDescriptor, temporaryName, directoryDescriptor, entryName)
    }

    private func openDirectory(create: Bool) -> Int32? {
        if create, mkdir(directory.path, 0o700) != 0, errno != EEXIST { return nil }
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_uid == getuid(),
            status.st_mode & (S_IFMT | 0o7777) == S_IFDIR | 0o700
        else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    private static let maximumEntryBytes = 4096

    private struct Entry: Codable {
        let token: String
        let expiresAt: Date
    }
}
