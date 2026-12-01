import AgentStudioCore
import AgentStudioInfrastructure
import AgentStudioSessions
import Darwin
import Foundation

struct AppPaneTerminalLeaderReader: PaneTerminalLeaderReading {
    let datastore: WorkspaceSQLiteDatastoreActor
    private let zmxDirectory: String

    init(datastore: WorkspaceSQLiteDatastoreActor, zmxDirectory: String = AppDataPaths.zmxDirectory().path) {
        self.datastore = datastore
        self.zmxDirectory = zmxDirectory
    }

    func terminalSessionID(for paneId: UUID) async -> ZmxSessionID? {
        guard case .found(let sessionID) = await observeTerminalSessionID(for: paneId) else { return nil }
        return sessionID
    }

    func observeTerminalSessionID(for paneId: UUID) async -> PaneTerminalObservation<ZmxSessionID> {
        do {
            return try await datastore.terminalSessionID(for: paneId).map(PaneTerminalObservation.found) ?? .absent
        } catch {
            return .unreadable
        }
    }

    @concurrent nonisolated func terminalLeader(for sessionID: ZmxSessionID) async -> ZmxProcessIncarnation? {
        guard case .found(let leader) = await observeTerminalLeader(for: sessionID) else { return nil }
        return leader
    }

    @concurrent nonisolated func observeTerminalLeader(for sessionID: ZmxSessionID) async
        -> PaneTerminalObservation<ZmxProcessIncarnation>
    {
        guard let time = try? await WorkspaceUndoJournalClock.current() else { return .unreadable }
        let path = "\(zmxDirectory)/\(sessionID.rawValue)"
        var statBuffer = stat()
        if lstat(path, &statBuffer) != 0 {
            let code = errno
            return (code == ENOENT || code == ENOTDIR) ? .absent : .unreadable
        }
        do {
            return try .found(ZmxSessionControl.observe(path: path, bootID: time.bootID).terminalLeader)
        } catch {
            return .unreadable
        }
    }
}
