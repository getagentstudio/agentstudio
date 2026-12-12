import AgentStudioInfrastructure
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket
import Synchronization
import Testing

@Suite("Local WebSocket request transport")
struct UnixWebSocketClientTests {
    @Test("A local peer receives masked JSON and a fragmented reply is delivered once")
    func fragmentedRoundTrip() async throws {
        let body = Data(#"{"threadId":"fixture","question":"Choose α or β?"}"#.utf8)
        try await withLocalPeer(mode: .echo) { path, observed in
            let delivery = AsyncStream<Data>.makeStream()
            let running = Task {
                defer { delivery.continuation.finish() }
                try await UnixWebSocketClient.run(
                    .init(
                        socketPath: path, admitPeer: { $0 == ProcessInfo.processInfo.processIdentifier },
                        onConnected: { try await $0.send(body) },
                        onMessage: { value in
                            delivery.continuation.yield(value)
                            throw ReceivedReply.complete
                        }))
            }
            var iterator = delivery.stream.makeAsyncIterator()
            let response = await iterator.next()
            let result = await running.result

            #expect(response == body)
            #expect(observed.value.withLock { $0.masked })
            #expect(observed.value.withLock { $0.body } == body)
            guard case .failure(let error) = result, error is ReceivedReply else {
                Issue.record("The client did not end through the consumer's explicit reply completion")
                return
            }
            #expect(await iterator.next() == nil)
        }
    }

    @Test(
        "Peer retirement ends the client before and after upgrade",
        arguments: [PeerMode.closeBeforeUpgrade, .closeAfterUpgrade])
    func peerRetirementEndsWait(mode: PeerMode) async throws {
        try await withLocalPeer(mode: mode) { path, _ in
            let deliveries = Mutex(0)
            do {
                try await UnixWebSocketClient.run(
                    .init(
                        socketPath: path, admitPeer: { $0 == ProcessInfo.processInfo.processIdentifier },
                        onConnected: { _ in },
                        onMessage: { _ in deliveries.withLock { $0 += 1 } }))
            } catch {
                // A close during negotiation is a failure; a close after upgrade may be normal EOF.
            }
            #expect(deliveries.withLock { $0 } == 0)
        }
    }

    @Test("cancellation closes a peer that accepted the socket but never completed the handshake")
    func cancellationDuringHandshake() async throws {
        try await withLocalPeer(mode: .silent) { path, observed in
            let deliveries = Mutex(0)
            let running = Task {
                defer { observed.accepted.continuation.finish() }
                try await UnixWebSocketClient.run(
                    .init(
                        socketPath: path, admitPeer: { _ in true },
                        onConnected: { _ in deliveries.withLock { $0 += 1 } }, onMessage: { _ in }))
            }
            var iterator = observed.accepted.stream.makeAsyncIterator()
            let accepted: Void? = await iterator.next()
            if accepted == nil {
                _ = await running.result
                Issue.record("The client ended before reaching the held native handshake")
                return
            }
            running.cancel()
            _ = await running.result
            #expect(deliveries.withLock { $0 } == 0, "No RPC capability exists before a verified handshake")
        }
    }

    enum PeerMode: Sendable { case echo, closeBeforeUpgrade, closeAfterUpgrade, silent }
    private enum ReceivedReply: Error { case complete }

    private final class ObservationBox: Sendable {
        let value = Mutex(Observation())
        let accepted = AsyncStream<Void>.makeStream()
    }

    private struct Observation: Sendable {
        var masked = false
        var body: Data?
    }

    private func withLocalPeer(
        mode: PeerMode, operation: (String, ObservationBox) async throws -> Void
    ) async throws {
        let root = URL(fileURLWithPath: "/private/tmp/as-ws-\(UUIDv7.generate().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let socket = root.appendingPathComponent("s").path
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let observed = ObservationBox()
        let peers = Mutex<[any Channel]>([])
        let listener: any Channel
        do {
            listener = try await ServerBootstrap(group: group)
                .childChannelInitializer { channel in
                    peers.withLock { $0.append(channel) }
                    if mode == .closeBeforeUpgrade { return channel.close() }
                    if mode == .silent {
                        observed.accepted.continuation.yield(())
                        return channel.eventLoop.makeSucceededFuture(())
                    }
                    let upgrader = NIOWebSocketServerUpgrader(
                        shouldUpgrade: { channel, head in
                            channel.eventLoop.makeSucceededFuture(head.uri == "/" ? HTTPHeaders() : nil)
                        },
                        upgradePipelineHandler: { channel, _ in
                            if mode == .closeAfterUpgrade { return channel.close() }
                            return channel.pipeline.addHandler(FragmentedEcho(observed: observed))
                        })
                    return channel.pipeline.configureHTTPServerPipeline(
                        withServerUpgrade: (upgraders: [upgrader], completionHandler: { _ in }))
                }
                .bind(unixDomainSocketPath: socket).get()
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
        do {
            try await operation(socket, observed)
        } catch {
            for peer in peers.withLock({ $0 }) { try? await peer.close().get() }
            try? await listener.close().get()
            try? await group.shutdownGracefully()
            throw error
        }
        for peer in peers.withLock({ $0 }) { try? await peer.close().get() }
        try? await listener.close().get()
        try await group.shutdownGracefully()
    }

    private final class FragmentedEcho: ChannelInboundHandler, Sendable {
        typealias InboundIn = WebSocketFrame
        typealias OutboundOut = WebSocketFrame
        private let observed: ObservationBox

        init(observed: ObservationBox) { self.observed = observed }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let frame = unwrapInboundIn(data)
            guard frame.opcode == .text else { return }
            let payload = frame.unmaskedData
            observed.value.withLock {
                $0.masked = frame.maskKey != nil
                $0.body = Data(payload.readableBytesView)
            }
            let bytes = Array(payload.readableBytesView)
            let split = bytes.count / 2
            var first = context.channel.allocator.buffer(capacity: split)
            first.writeBytes(bytes.prefix(split))
            var last = context.channel.allocator.buffer(capacity: bytes.count - split)
            last.writeBytes(bytes.dropFirst(split))
            context.write(wrapOutboundOut(WebSocketFrame(fin: false, opcode: .text, data: first)), promise: nil)
            context.writeAndFlush(
                wrapOutboundOut(WebSocketFrame(fin: true, opcode: .continuation, data: last)), promise: nil)
        }
    }
}
