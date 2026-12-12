import Darwin
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket
import Synchronization

/// A capability for one live connection; retaining it does not keep a closed connection usable.
package struct UnixWebSocketSender: Sendable {
    private let writeBody: @Sendable (Data) async throws -> Void
    private let closeChannel: @Sendable () async -> Void

    init(writer: NIOAsyncChannelOutboundWriter<WebSocketFrame>, channel: any Channel) {
        writeBody = { body in
            guard body.count <= AppPolicies.IPC.offlineNoticeMaximumPayloadBytes else {
                throw UnixWebSocketClient.Failure.messageTooLarge
            }
            var buffer = channel.allocator.buffer(capacity: body.count)
            buffer.writeBytes(body)
            try await writer.write(WebSocketFrame(fin: true, opcode: .text, maskKey: .random(), data: buffer))
        }
        closeChannel = { try? await channel.close().get() }
    }

    package func send(_ body: Data) async throws { try await writeBody(body) }
    package func close() async { await closeChannel() }
}

/// Owns the local WebSocket handshake and framing, leaving RPC identity and admission to its caller.
package enum UnixWebSocketClient {
    package struct Props: Sendable {
        package let socketPath: String
        package let admitPeer: @Sendable (Int32) -> Bool
        package let onConnected: @Sendable (UnixWebSocketSender) async throws -> Void
        package let onMessage: @Sendable (Data) async throws -> Void

        package init(
            socketPath: String,
            admitPeer: @escaping @Sendable (Int32) -> Bool,
            onConnected: @escaping @Sendable (UnixWebSocketSender) async throws -> Void,
            onMessage: @escaping @Sendable (Data) async throws -> Void
        ) {
            self.socketPath = socketPath
            self.admitPeer = admitPeer
            self.onConnected = onConnected
            self.onMessage = onMessage
        }
    }

    package enum Failure: Error, Sendable {
        case invalidSocketPath
        case upgradeDeclined
        case messageTooLarge
        case unsupportedFrame
        case peerRejected
    }

    private enum UpgradeResult: Sendable {
        case websocket(NIOAsyncChannel<WebSocketFrame, WebSocketFrame>)
        case declined
    }

    @concurrent
    package static func run(_ props: Props) async throws {
        guard props.socketPath.hasPrefix("/"), !props.socketPath.contains("\0") else {
            throw Failure.invalidSocketPath
        }
        let group = MultiThreadedEventLoopGroup(numberOfThreads: AppPolicies.NativeRequests.webSocketWorkerCount)
        do {
            try await run(props, group: group)
            try await group.shutdownGracefully()
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
    }

    private static func run(_ props: Props, group: MultiThreadedEventLoopGroup) async throws {
        let cancellation = ConnectionCancellation()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let negotiation: EventLoopFuture<UpgradeResult> = try await ClientBootstrap(group: group)
                .connectTimeout(.seconds(AppPolicies.NativeRequests.connectionTimeoutSeconds))
                .connect(unixDomainSocketPath: props.socketPath) { channel in
                    cancellation.bind(channel)
                    return channel.eventLoop.makeCompletedFuture {
                        try configureUpgrade(channel)
                    }
                }
            guard case .websocket(let channel) = try await negotiation.get() else { throw Failure.upgradeDeclined }
            try await channel.executeThenClose { inbound, outbound in
                let peer = try await channel.channel.getOption(
                    ChannelOptions.Types.SocketOption(level: SOL_LOCAL, name: LOCAL_PEERPID)
                ).get()
                guard peer > 1, props.admitPeer(peer) else { throw Failure.peerRejected }
                let sender = UnixWebSocketSender(writer: outbound, channel: channel.channel)
                try Task.checkCancellation()
                try await props.onConnected(sender)
                for try await frame in inbound {
                    try Task.checkCancellation()
                    switch frame.opcode {
                    case .text:
                        let payload = frame.unmaskedData
                        guard payload.readableBytes <= AppPolicies.IPC.offlineNoticeMaximumPayloadBytes else {
                            throw Failure.messageTooLarge
                        }
                        try await props.onMessage(Data(payload.readableBytesView))
                    case .ping:
                        try await outbound.write(
                            WebSocketFrame(fin: true, opcode: .pong, maskKey: .random(), data: frame.unmaskedData))
                    case .pong: break
                    case .connectionClose: return
                    default: throw Failure.unsupportedFrame
                    }
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func configureUpgrade(_ channel: any Channel) throws -> EventLoopFuture<UpgradeResult> {
        let limit = AppPolicies.IPC.offlineNoticeMaximumPayloadBytes
        let upgrader = NIOTypedWebSocketClientUpgrader<UpgradeResult>(
            maxFrameSize: limit,
            upgradePipelineHandler: { channel, _ in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(
                        NIOWebSocketFrameAggregator(
                            minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: limit,
                            maxAccumulatedFrameSize: limit))
                    return .websocket(try NIOAsyncChannel(wrappingChannelSynchronously: channel))
                }
            })
        let head = HTTPRequestHead(
            version: .http1_1, method: .GET, uri: "/", headers: ["Host": "localhost", "Content-Length": "0"])
        let timeout = channel.eventLoop.scheduleTask(in: .seconds(AppPolicies.NativeRequests.connectionTimeoutSeconds))
        {
            channel.close(promise: nil)
        }
        do {
            return try channel.pipeline.syncOperations.configureUpgradableHTTPClientPipeline(
                configuration: .init(
                    upgradeConfiguration: .init(
                        upgradeRequestHead: head, upgraders: [upgrader],
                        notUpgradingCompletionHandler: { channel in
                            channel.close().map { .declined }
                        }))
            ).always { _ in timeout.cancel() }
        } catch {
            timeout.cancel()
            throw error
        }
    }

    private final class ConnectionCancellation: Sendable {
        private let state = Mutex<(channel: (any Channel)?, cancelled: Bool)>((nil, false))
        func bind(_ channel: any Channel) {
            let cancelled = state.withLock { value in
                value.channel = channel
                return value.cancelled
            }
            if cancelled { channel.close(promise: nil) }
        }
        func cancel() {
            let channel = state.withLock { value in
                value.cancelled = true
                return value.channel
            }
            channel?.close(promise: nil)
        }
    }
}
