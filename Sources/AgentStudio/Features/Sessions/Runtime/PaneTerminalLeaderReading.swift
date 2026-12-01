import AgentStudioCore
import Foundation

package enum PaneTerminalObservation<Value: Sendable>: Sendable, Equatable where Value: Equatable {
    case found(Value)
    case absent
    case unreadable
}

package protocol PaneTerminalLeaderReading: Sendable {
    func terminalSessionID(for paneId: UUID) async -> ZmxSessionID?
    func terminalLeader(for sessionID: ZmxSessionID) async -> ZmxProcessIncarnation?
    func observeTerminalSessionID(for paneId: UUID) async -> PaneTerminalObservation<ZmxSessionID>
    func observeTerminalLeader(for sessionID: ZmxSessionID) async -> PaneTerminalObservation<ZmxProcessIncarnation>
}

extension PaneTerminalLeaderReading {
    package func observeTerminalSessionID(for paneId: UUID) async -> PaneTerminalObservation<ZmxSessionID> {
        await terminalSessionID(for: paneId).map(PaneTerminalObservation.found) ?? .absent
    }

    package func observeTerminalLeader(for sessionID: ZmxSessionID) async
        -> PaneTerminalObservation<ZmxProcessIncarnation>
    {
        await terminalLeader(for: sessionID).map(PaneTerminalObservation.found) ?? .absent
    }
}
