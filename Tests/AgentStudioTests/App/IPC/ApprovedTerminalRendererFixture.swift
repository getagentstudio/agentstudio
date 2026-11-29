import AgentStudioInfrastructure
import Dispatch
import Foundation
import Testing

@testable import AgentStudio
@testable import AgentStudioCore
@testable import AgentStudioTerminal
@testable import AgentStudioTestSupport

/// Uses a handleless AppKit mount in the test process; zmx and its PTY execute
/// the exact startup command supplied by the production surface owner.
@MainActor
final class ApprovedTerminalRendererFixture: WorkspaceSurfaceManaging {
    private let zmx: ResumeEvidenceZmxEnvironment
    private var surfaces: [UUID: Ghostty.SurfaceView] = [:]
    private var launches: [Task<Void, Never>] = []
    private var clientsByPaneID: [UUID: ResumeZmxProcessDriver] = [:]
    private(set) var launchedPaneIDs: [UUID] = []

    init(zmx: ResumeEvidenceZmxEnvironment) { self.zmx = zmx }

    func createSurface(
        config: Ghostty.SurfaceConfiguration, metadata: SurfaceMetadata
    ) -> Result<ManagedSurface, SurfaceError> {
        guard let command = config.startupStrategy.startupCommandForSurface,
            let paneId = metadata.paneId, let sessionId = metadata.zmxSessionID,
            config.environmentVariables["ZMX_DIR"] == zmx.harness.zmxDir
        else { return .failure(.operationFailed("Missing an isolated terminal launch")) }
        let surfaceId = UUIDv7.generate()
        let surface = Ghostty.SurfaceView(
            managedSurfaceID: surfaceId, appCommandDispatcher: AppTerminalFixtureCommandDispatcher())
        surfaces[surfaceId] = surface
        launchedPaneIDs.append(paneId)
        zmx.retainSession(sessionId)
        launches.append(
            Task { [weak self, zmx] in
                do {
                    let client = try await Self.launch(command, in: zmx)
                    self?.clientsByPaneID[paneId] = client
                } catch {
                    Issue.record("Could not start the owned real zmx attach: \(error)")
                }
            })
        return .success(ManagedSurface(id: surfaceId, surface: surface, metadata: metadata))
    }

    @concurrent nonisolated private static func launch(
        _ command: String, in zmx: ResumeEvidenceZmxEnvironment
    ) async throws -> ResumeZmxProcessDriver {
        var environment = ZmxTestHarness.hermeticChildEnvironment(
            zmxDir: zmx.harness.zmxDir, scratchHomeDirectory: zmx.harness.scratchHomeDirectory)
        environment["ZMX_SESSION"] = ""
        environment["ZMX_SESSION_PREFIX"] = ""
        let client = try await ResumeZmxProcessDriver.launch(command: command, environment: environment)
        zmx.retainClient(client)
        return client
    }

    func attachClient(for paneID: UUID) async -> ResumeZmxProcessDriver? {
        await joinLaunches()
        return clientsByPaneID[paneID]
    }

    func joinLaunches() async {
        for launch in launches { await launch.value }
        launches.removeAll()
    }

    func syncFocus(activeSurfaceId: UUID?) {}
    func retainSurfacesForUndo(forPaneIDs paneIDs: Set<UUID>) {}
    func retireActiveAndHiddenSurfaces(forPaneIDs paneIDs: Set<UUID>) {}
    func releaseUndoSurfaces(forPaneIDs paneIDs: Set<UUID>) {}
    func attach(_ surfaceId: UUID, to paneId: UUID) -> Ghostty.SurfaceView? { surfaces[surfaceId] }
    func detach(_ surfaceId: UUID, reason: SurfaceDetachReason) {}
    func undoClose(forPaneId paneId: UUID) -> ManagedSurface? { nil }
    func destroy(_ surfaceId: UUID) { surfaces.removeValue(forKey: surfaceId) }
}

struct ApprovedTerminalCommandObservation: Sendable {
    let leader: ZmxProcessIncarnation
    let arguments: [String]
}

/// The production handoff sees the login shell exec `-c`. The command must
/// finish before that same PTY leader execs the final shell without `-c`.
/// Observe the latter so a missing output file has a causal failure edge.
@concurrent nonisolated func waitForApprovedTerminalCommandToReturn(
    sessionId: ZmxSessionID, zmx: ResumeEvidenceZmxEnvironment
) async throws -> ApprovedTerminalCommandObservation {
    guard let encoded = try await zmx.backend.observeSessionIdentity(sessionId) else {
        throw ApprovedTerminalTestFailure.commandProcessRetired
    }
    let leader = try ZmxSessionIdentity.decode(encoded).terminalLeader
    let outcomes = AsyncStream.makeStream(
        of: Result<ApprovedTerminalCommandObservation, ApprovedTerminalTestFailure>.self,
        bufferingPolicy: .bufferingOldest(1))
    let cancellation = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingOldest(1))
    let checking: @Sendable () -> Void = {
        guard let result = approvedTerminalCommandSettlement(leader: leader) else { return }
        outcomes.continuation.yield(result)
        outcomes.continuation.finish()
    }
    let source = DispatchSource.makeProcessSource(
        identifier: leader.pid, eventMask: [.exec, .exit], queue: .global(qos: .utility))
    source.setRegistrationHandler(handler: checking)
    source.setEventHandler(handler: checking)
    source.setCancelHandler {
        outcomes.continuation.finish()
        cancellation.continuation.yield(())
        cancellation.continuation.finish()
    }
    source.resume()

    var iterator = outcomes.stream.makeAsyncIterator()
    let outcome = await iterator.next()
    source.cancel()
    var cancellationIterator = cancellation.stream.makeAsyncIterator()
    _ = await cancellationIterator.next()
    guard let outcome else { throw CancellationError() }
    return try outcome.get()
}

private func approvedTerminalCommandSettlement(
    leader: ZmxProcessIncarnation
) -> Result<ApprovedTerminalCommandObservation, ApprovedTerminalTestFailure>? {
    let syscalls = DarwinColdStartObserverSyscalls()
    switch syscalls.leaderState(of: leader) {
    case .exited:
        return .failure(.commandProcessRetired)
    case .unverifiable:
        return .failure(.commandStateUnavailable)
    case .sameIncarnationAlive:
        break
    }
    guard case .success(let buffer) = syscalls.readProcessArgumentsBuffer(pid: leader.pid),
        let arguments = ProcessArgumentsBufferParser.argumentVector(in: buffer)
    else { return .failure(.commandStateUnavailable) }
    guard !arguments.contains("-c") else { return nil }
    return .success(ApprovedTerminalCommandObservation(leader: leader, arguments: arguments))
}
