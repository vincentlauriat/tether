import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import os
import Synchronization
import TetherCore

/// Why the hook listener could not start.
public enum HookListenerError: Error, Equatable, Sendable {
    /// AD-10: the listener binds `127.0.0.1` only.
    case nonLoopbackBind(String)
    /// The bind failed (port in use, …).
    case bindFailed(String)
}

/// One authenticated hook request on a known route.
public struct HookRequest: Sendable {
    public var route: ClaudeAdapter.Route
    /// `X-Tether-Session`, `nil` when missing or empty (Claude Code interpolates an unlisted variable as "").
    public var sessionHeader: String?
    public var body: Data
}

/// The Claude Code hook listener (AD-10, `docs/contracts/hook-api-v1.md`): HTTP/1.1 on `127.0.0.1` with swift-nio.
///
/// - `POST /v1/claude/event` and `POST /v1/claude/permission`; a request without `Authorization: Bearer <token>`
///   gets 401. Every other request (bad JSON, unknown route or method, oversized body) gets 200 with an empty body,
///   which Claude Code reads as success with no decision. Nothing ever answers 4xx/5xx besides the 401.
/// - The handler runs before the answer is written. It returns the answer body: `nil` for "no decision" (empty), or a
///   JSON body (the `PermissionRequest` decision, E03 story 3). When the client closes the connection first, the
///   handler's task is cancelled.
/// - Unparseable HTTP framing closes the connection (a non-blocking error for Claude Code); no 400 is sent.
public final class HookListener: Sendable {
    /// The only host the listener binds (AD-10).
    public static let loopbackHost = "127.0.0.1"
    public static let eventPath = "/v1/claude/event"
    public static let permissionPath = "/v1/claude/permission"
    public static let sessionHeader = "X-Tether-Session"
    /// Largest body read; a larger one is drained and dropped (still 200 empty).
    public static let defaultMaxBodyBytes = 8 * 1024 * 1024

    public let host: String
    public let requestedPort: UInt16
    private let token: HookToken
    private let maxBodyBytes: Int
    private let handler: @Sendable (HookRequest) async -> Data?
    private let state = Mutex<State>(State())
    private static let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "hook")

    /// The request a connection is handling, and whether the connection has closed.
    private struct Inflight {
        var task: Task<Data?, Never>?
        var closed = false
    }

    private struct State {
        var channel: (any Channel)?
        var task: Task<Void, Never>?
        var port: UInt16?
    }

    /// - Parameters:
    ///   - host: must be `127.0.0.1`; anything else throws `nonLoopbackBind`.
    ///   - port: 7342 in `tetherd`, 0 for an ephemeral port (tests).
    public init(host: String = HookListener.loopbackHost, port: UInt16, token: HookToken,
                maxBodyBytes: Int = HookListener.defaultMaxBodyBytes,
                handler: @escaping @Sendable (HookRequest) async -> Data?) throws(HookListenerError) {
        guard host == Self.loopbackHost else { throw .nonLoopbackBind(host) }
        self.host = host
        requestedPort = port
        self.token = token
        self.maxBodyBytes = max(maxBodyBytes, 0)
        self.handler = handler
    }

    /// The bound port once started.
    public var port: UInt16? { state.withLock { $0.port } }

    /// Binds and starts serving; returns the bound port.
    @discardableResult
    public func start() async throws(HookListenerError) -> UInt16 {
        if let port { return port }
        let server: NIOAsyncChannel<NIOAsyncChannel<HTTPServerRequestPart, HTTPServerResponsePart>, Never>
        do {
            server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
                .bind(host: host, port: Int(requestedPort)) { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.configureHTTPServerPipeline(withErrorHandling: false)
                        return try NIOAsyncChannel<HTTPServerRequestPart, HTTPServerResponsePart>(
                            wrappingChannelSynchronously: channel)
                    }
                }
        } catch {
            throw .bindFailed(String(describing: error))
        }
        guard let address = server.channel.localAddress, address.ipAddress == Self.loopbackHost,
              let bound = address.port, let port = UInt16(exactly: bound) else {
            try? await server.channel.close()
            throw .nonLoopbackBind(server.channel.localAddress?.ipAddress ?? "unknown")
        }
        let task = Task { [self] in
            do {
                try await server.executeThenClose { connections in
                    await withDiscardingTaskGroup { group in
                        do {
                            for try await connection in connections {
                                group.addTask { await self.serve(connection) }
                            }
                        } catch {
                            Self.logger.debug("hook listener accept loop ended")
                        }
                    }
                }
            } catch {
                Self.logger.debug("hook listener closed")
            }
        }
        state.withLock {
            $0.channel = server.channel
            $0.task = task
            $0.port = port
        }
        Self.logger.info("hook listener on 127.0.0.1:\(port, privacy: .public)")
        return port
    }

    /// Stops accepting and closes every connection.
    public func stop() async {
        let (channel, task) = state.withLock { state -> ((any Channel)?, Task<Void, Never>?) in
            defer { state = State() }
            return (state.channel, state.task)
        }
        try? await channel?.close()
        task?.cancel()
        await task?.value
    }

    private func serve(_ connection: NIOAsyncChannel<HTTPServerRequestPart, HTTPServerResponsePart>) async {
        // The request being handled on this connection; cancelled if the connection closes first (one callback per
        // connection, however many keep-alive requests it carries).
        let inflight = Mutex<Inflight>(Inflight())
        connection.channel.closeFuture.whenComplete { _ in
            inflight.withLock {
                $0.closed = true
                $0.task?.cancel()
            }
        }
        do {
            try await connection.executeThenClose { inbound, outbound in
                var head: HTTPRequestHead?
                var body = ByteBuffer()
                var oversized = false
                for try await part in inbound {
                    switch part {
                    case .head(let requestHead):
                        head = requestHead
                        body.clear()
                        oversized = false
                        if requestHead.headers[canonicalForm: "expect"].contains(where: { $0.lowercased() == "100-continue" }) {
                            try await outbound.write(.head(HTTPResponseHead(version: requestHead.version, status: .continue)))
                        }
                    case .body(var chunk):
                        guard !oversized else { continue }
                        if body.readableBytes + chunk.readableBytes > maxBodyBytes {
                            oversized = true
                            body.clear()
                        } else {
                            body.writeBuffer(&chunk)
                        }
                    case .end:
                        guard let requestHead = head else { continue }
                        head = nil
                        let (status, answerBody) = await answer(requestHead, body: oversized ? nil : Data(body.readableBytesView),
                                                                inflight: inflight)
                        var headers = HTTPHeaders([("Content-Length", String(answerBody?.count ?? 0))])
                        if answerBody != nil {
                            headers.add(name: "Content-Type", value: "application/json")
                        }
                        if !requestHead.isKeepAlive {
                            headers.add(name: "Connection", value: "close")
                        }
                        try await outbound.write(.head(HTTPResponseHead(version: requestHead.version, status: status,
                                                                         headers: headers)))
                        if let answerBody {
                            try await outbound.write(.body(.byteBuffer(ByteBuffer(bytes: answerBody))))
                        }
                        try await outbound.write(.end(nil))
                        if !requestHead.isKeepAlive { return }
                    }
                }
            }
        } catch {
            Self.logger.debug("hook connection closed on a framing or socket error")
        }
    }

    /// 401 for a bad token; otherwise runs the handler for a known route and answers 200 with its body (empty for
    /// `nil`). The handler's task is cancelled if the connection closes while it runs (Claude Code gave up).
    private func answer(_ head: HTTPRequestHead, body: Data?, inflight: borrowing Mutex<Inflight>) async
        -> (HTTPResponseStatus, Data?) {
        guard token.authorizes(head.headers.first(name: "Authorization")) else { return (.unauthorized, nil) }
        let path = head.uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)
        let route: ClaudeAdapter.Route? = switch path {
        case Self.eventPath: .event
        case Self.permissionPath: .permission
        default: nil
        }
        guard head.method == .POST, let route, let body else { return (.ok, nil) }
        let session = head.headers.first(name: Self.sessionHeader).flatMap { $0.isEmpty ? nil : $0 }
        let request = HookRequest(route: route, sessionHeader: session, body: body)
        let handler = handler
        let task = Task { await handler(request) }
        inflight.withLock {
            $0.task = task
            if $0.closed { task.cancel() }
        }
        let answer = await task.value
        inflight.withLock { $0.task = nil }
        return (.ok, answer)
    }
}
