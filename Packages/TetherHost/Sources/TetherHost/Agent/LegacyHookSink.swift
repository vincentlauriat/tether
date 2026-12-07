import Foundation
import NIOCore
import NIOPosix
#if canImport(os)
import os
#endif
import Synchronization
import TetherCore

/// Holds the earlier hook port (`127.0.0.1:7342`) while Claude Code's settings still carry Tether's loopback `http`
/// hooks (the upgrade window, `docs/contracts/hook-api-v1.md` §5): those hooks fire from every Claude Code session,
/// and whoever listens there could answer `allow`. Every request gets `200` with an empty body, which Claude Code
/// reads as "no decision" (its own prompt shows), as soon as its head has arrived; the connection then closes. No
/// body is read past the head, nothing is stored or logged.
public final class LegacyHookSink: Sendable {
    /// The only host the sink binds.
    public static let host = "127.0.0.1"
    /// The answer: success with no decision.
    static let answer = Array("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    /// Bytes read while waiting for the end of the head; a longer head is answered anyway.
    static let maxHeadBytes = 16 * 1024
    /// Connections served at once; one past that is closed at accept.
    public static let maxConnections = 32

    public let requestedPort: UInt16
    private let state = Mutex<State>(State())
    private static let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "hook")

    private struct State {
        var channel: (any Channel)?
        var port: UInt16?
        var open = 0
        var answered = 0
    }

    public init(port: UInt16) {
        requestedPort = port
    }

    /// The bound port while the sink holds it.
    public var port: UInt16? { state.withLock { $0.port } }

    /// Requests answered since start.
    public var answered: Int { state.withLock { $0.answered } }

    /// Binds `127.0.0.1:<port>` and serves; returns the bound port.
    @discardableResult
    public func start() async throws -> UInt16 {
        if let port { return port }
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [self] channel in
                let admitted = state.withLock { state -> Bool in
                    guard state.open < Self.maxConnections else { return false }
                    state.open += 1
                    return true
                }
                guard admitted else { return channel.close() }
                channel.closeFuture.whenComplete { [self] _ in state.withLock { $0.open -= 1 } }
                return channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(Responder { [self] in
                        state.withLock { $0.answered += 1 }
                    })
                }
            }
            .bind(host: Self.host, port: Int(requestedPort)).get()
        guard let bound = channel.localAddress?.port, let port = UInt16(exactly: bound) else {
            try? await channel.close()
            throw ChannelError.inappropriateOperationForState
        }
        state.withLock {
            $0.channel = channel
            $0.port = port
        }
        Self.logger.notice("holding the earlier hook port \(port, privacy: .public) until Claude Code's hooks are updated")
        return port
    }

    /// Releases the port.
    public func stop() async {
        let channel = state.withLock { state -> (any Channel)? in
            defer {
                state.channel = nil
                state.port = nil
            }
            return state.channel
        }
        try? await channel?.close()
    }

    /// Answers once the request head is complete (or past `maxHeadBytes`), then closes.
    private final class Responder: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer

        private let onAnswer: @Sendable () -> Void
        private var tail: [UInt8] = []
        private var seen = 0
        private var done = false

        init(onAnswer: @escaping @Sendable () -> Void) {
            self.onAnswer = onAnswer
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard !done else { return }
            let buffer = unwrapInboundIn(data)
            seen += buffer.readableBytes
            // Only the last 3 bytes are kept, to find "\r\n\r\n" across reads.
            tail.append(contentsOf: buffer.readableBytesView)
            let found = tail.count >= 4 && zip(tail.indices, tail.indices.dropFirst(3)).contains { start, end in
                Array(tail[start...end]) == [13, 10, 13, 10]
            }
            tail = Array(tail.suffix(3))
            guard found || seen >= LegacyHookSink.maxHeadBytes else { return }
            done = true
            onAnswer()
            let channel = context.channel
            context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: LegacyHookSink.answer)))
                .whenComplete { _ in channel.close(promise: nil) }
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            context.close(promise: nil)
        }
    }
}

/// Keeps a `LegacyHookSink` on the earlier hook port exactly while Claude Code's settings (read only, through
/// `ClaudeHookInstaller.status()`) still carry Tether's loopback `http` entries: checked at start and every
/// `interval`. A port it cannot bind (taken, or reserved) is logged and retried at the next check; it never affects
/// the rest of `tetherd`.
public actor LegacyHookGuard {
    public static let defaultInterval: Duration = .seconds(30)

    public nonisolated let settingsURL: URL
    public nonisolated let legacyPort: UInt16
    private let interval: Duration
    private var sink: LegacyHookSink?
    private var task: Task<Void, Never>?
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "hook")

    public init(settingsURL: URL, legacyPort: UInt16 = TetherConstants.hookPort,
                interval: Duration = LegacyHookGuard.defaultInterval) {
        self.settingsURL = settingsURL
        self.legacyPort = legacyPort
        self.interval = interval
    }

    /// The port the sink holds, if it holds one.
    public var heldPort: UInt16? { sink?.port }

    /// Checks once now, then every `interval` until `stop()`.
    public func start() async {
        await check()
        let interval = interval
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await self?.check()
            }
        }
    }

    /// Releases the port and stops checking.
    public func stop() async {
        task?.cancel()
        task = nil
        await sink?.stop()
        sink = nil
    }

    /// Holds the port when the settings have outdated Tether entries; releases it once none remain. A file that
    /// cannot be read as settings counts as none (the installer refuses such a file anyway).
    public func check() async {
        let outdated = (try? ClaudeHookInstaller(settingsURL: settingsURL, legacyPort: legacyPort).status())?
            .outdatedEvents.isEmpty == false
        if outdated, sink == nil {
            let candidate = LegacyHookSink(port: legacyPort)
            do {
                try await candidate.start()
                sink = candidate
            } catch {
                logger.error("earlier hook port \(self.legacyPort, privacy: .public) not held: \(String(describing: error), privacy: .public)")
            }
        } else if !outdated, let sink {
            await sink.stop()
            self.sink = nil
            logger.info("earlier hook port released: Claude Code's hooks are up to date")
        }
    }
}
