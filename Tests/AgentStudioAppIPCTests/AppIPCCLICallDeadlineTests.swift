import AgentStudioAppIPC
import AgentStudioDeadlineTestSupport
import AgentStudioIPCClientCore
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import AgentStudioTestHarness
import Foundation
import Synchronization
import Testing

@Suite("App IPC CLI call deadline", .serialized)
struct AppIPCCLICallDeadlineTests {
    @Test("a CLI call whose reply-read stage passes the call limit reports outcomeUnknown")
    func replyReadDeadlineReportsUnknownOutcome() async throws {
        let submitted = HeldStep<CapabilitiesSubmission>("system.capabilities request submitted")
        let heldReply = HeldStep<Data>("system.capabilities reply held before delivery")
        let driver = ControlledDeadlineDriver()
        defer { driver.close() }

        let observed = try await withLiveServer(
            makeFixture: {
                try LiveServerFixture(
                    makeConnectionIO: { connection in
                        let live = AppIPCConnectionIO.live(connection)
                        let wire = Mutex(CapabilitiesRequestCapture())
                        return AppIPCConnectionIO(
                            receive: { limit in
                                let bytes = try live.receive(limit)
                                if let request = try wire.withLock({ try $0.receive(bytes) }) {
                                    try submitted.arriveBlocking(request)
                                }
                                return bytes
                            },
                            send: { bytes in
                                if wire.withLock({ $0.hasCapabilitiesRequest }) {
                                    try heldReply.arriveBlocking(bytes)
                                }
                                try live.send(bytes)
                            },
                            close: live.close
                        )
                    }
                )
            },
            releaseHeldWork: {
                submitted.release()
                heldReply.release()
            },
            body: { fixture in
                try fixture.server.start()
                let client = Task {
                    defer {
                        submitted.retire()
                        heldReply.retire()
                    }
                    return await runClientCommandLineOffCooperativePool(
                        arguments: ["system.capabilities"],
                        environment: ["AGENTSTUDIO_IPC_SOCKET": fixture.paths.socketURL.path],
                        correlationId: UUIDv7.generate(), deadlineTiming: driver.timing)
                }

                let outcome: ClientCommandLineOutcome
                do {
                    let request = try await submitted.firstArrival()
                    try #require(request.methods == ["auth.claimLocalSession", "system.capabilities"])
                    submitted.release()
                    let replyBytes = try await heldReply.firstArrival()
                    var replyDecoder = NDJSONFrameDecoder(maxFrameBytes: IPCFramePolicy.maximumResponseFrameBytes)
                    let replyFrame = try #require(replyDecoder.append(replyBytes).first)
                    let reply = try JSONRPCCodec.decodeDiscoveryResponse(replyFrame)
                    try #require(reply.id == request.id && reply.error == nil && reply.resultBytes != nil)
                    try await valueFromDedicatedThread {
                        try driver.advance(by: CLIPolicy.ordinaryCallLimit)
                    }
                    outcome = await client.value
                } catch {
                    driver.cancel()
                    submitted.release()
                    heldReply.release()
                    _ = await client.result
                    throw error
                }
                heldReply.release()
                return outcome
            }
        )

        #expect(observed.exitCode != 0)
        #expect(observed.standardError == "outcomeUnknown\n")
    }
}

private struct CapabilitiesSubmission: Sendable {
    let id: JSONRPCIdentifier
    let methods: [String]
}

private struct CapabilitiesRequestCapture {
    private var decoder = NDJSONFrameDecoder(maxFrameBytes: IPCFramePolicy.maximumRequestFrameBytes)
    private var methods: [String] = []
    private(set) var hasCapabilitiesRequest = false

    mutating func receive(_ bytes: Data) throws -> CapabilitiesSubmission? {
        for frame in try decoder.append(bytes) {
            let request = try JSONRPCCodec.decodeRequest(frame)
            methods.append(request.method)
            if request.method == "system.capabilities", let id = request.id {
                hasCapabilitiesRequest = true
                return CapabilitiesSubmission(id: id, methods: methods)
            }
        }
        return nil
    }
}
