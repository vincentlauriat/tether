#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
#if canImport(os)
import os
#endif
import Synchronization
import TetherCore

/// Why the hook listener could not start.
public enum HookListenerError: Error, Equatable, Sendable {
    /// The path does not fit in `sun_path` (103 bytes on Darwin).
    case pathTooLong(String)
    /// Something other than a socket exists at the path; it is never removed.
    case notASocket(String)
    /// The bind failed.
    case bindFailed(String)
}

/// One authenticated hook request on a known route.
public struct HookRequest: Sendable {
    public var route: ClaudeAdapter.Route
    /// `X-Tether-Session`, `nil` when missing or empty.
    public var sessionHeader: String?
    public var body: Data
}

/// The Claude Code hook listener (AD-10, `docs/contracts/hook-api-v1.md`): HTTP/1.1 with swift-nio on a Unix socket
/// in the host's 0700 data directory, reached by the installed command hooks through `curl --unix-socket`.
///
/// - The socket is mode 0600, and a peer whose uid (`LOCAL_PEERCRED`) is not `allowedUID` is closed before a byte is
///   read. No TCP port: no other user, and no sandboxed app with a network-server entitlement, can bind it first.
/// - `POST /v1/claude/event` and `POST /v1/claude/permission`. A request without `Authorization: Bearer <token>` gets
///   401 as soon as its head arrives, and the connection closes without reading the body. Every other request (bad
///   JSON, unknown route or method, oversized body) gets 200 with an empty body: no decision.
/// - At most `maxConnections` connections at once; a connection past that is closed at accept.
/// - The handler runs before the answer is written. It returns the answer body: `nil` for "no decision" (empty), or a
///   JSON body (the `PermissionRequest` decision, E03 story 3). When the client closes the connection first, the
///   handler's task is cancelled.
/// - Unparseable HTTP framing closes the connection (a non-blocking error for Claude Code); no 400 is sent.
public final class HookListener: Sendable {
    public static let eventPath = "/v1/claude/event"
    public static let permissionPath = "/v1/claude/permission"
    public static let sessionHeader = "X-Tether-Session"
    /// Largest body read; a larger one is drained and dropped (still 200 empty).
    public static let defaultMaxBodyBytes = 8 * 1024 * 1024
    /// Connections served at once: every hooked Claude Code session holds one per hook in flight, a parked
    /// `PermissionRequest` included.
    public static let defaultMaxConnections = 32

    public let socketPath: String
    public let allowedUID: uid_t
    public let maxConnections: Int
    private let token: HookToken
    private let maxBodyBytes: Int
    private let handler: @Sendable (HookRequest) async -> Data?
    private let state = Mutex<State>(State())
    private let counters = Mutex<Counters>(Counters())
    private static let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "hook")

    /// The request a connection is handling, and whether the connection has closed.
    private struct Inflight {
        var task: Task<Data?, Never>?
        var closed = false
    }

    private struct State {
        var channel: (any Channel)?
        var task: Task<Void, Never>?
        /// Inode of the bound socket file, so `stop()` removes only this listener's socket.
        var inode: ino_t?
    }

    private struct Counters {
        var open = 0
        var refusedForUID = 0
        var refusedForLimit = 0
    }

    /// - Parameters:
    ///   - socketPath: `<data dir>/hooks.sock` in `tetherd`; must fit in `sun_path`.
    ///   - allowedUID: the only uid served (the daemon's own).
    public init(socketPath: String, allowedUID: uid_t = getuid(), token: HookToken,
                maxBodyBytes: Int = HookListener.defaultMaxBodyBytes,
                maxConnections: Int = HookListener.defaultMaxConnections,
                handler: @escaping @Sendable (HookRequest) async -> Data?) {
        self.socketPath = socketPath
        self.allowedUID = allowedUID
        self.token = token
        self.maxBodyBytes = max(maxBodyBytes, 0)
        self.maxConnections = max(maxConnections, 1)
        self.handler = handler
    }

    /// Whether the listener is serving.
    public var isServing: Bool { state.withLock { $0.channel != nil } }

    /// Peers closed at accept because their uid was not `allowedUID`.
    public var refusedForUID: Int { counters.withLock { $0.refusedForUID } }

    /// Peers closed at accept because `maxConnections` were open.
    public var refusedForLimit: Int { counters.withLock { $0.refusedForLimit } }

    /// Binds the socket (replacing a stale socket at the path, refusing any other file), sets it 0600 and starts
    /// serving.
    public func start() async throws(HookListenerError) {
        if isServing { return }
        let path = socketPath
        guard !path.isEmpty, path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw .pathTooLong(path)
        }
        var existing = stat()
        if lstat(path, &existing) == 0, (existing.st_mode & S_IFMT) != S_IFSOCK {
            throw .notASocket(path)
        }
        // Bound in a fresh 0700 directory beside the target, set 0600, then renamed into place: the socket is never
        // reachable at a mode wider than 0600, even with `--hook-socket` outside the 0700 data directory. No
        // process-wide `umask` change, which would race every file other threads create meanwhile.
        let directory = (path as NSString).deletingLastPathComponent
        var template = Array("\(directory.isEmpty ? "." : directory)/.hXXXXXX".utf8CString)
        guard let staging = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress!) }).map({ String(cString: $0) })
        else { throw .bindFailed("mkdtemp: \(String(cString: strerror(errno)))") }
        let stagingPath = staging + "/s"
        guard stagingPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            rmdir(staging)
            throw .pathTooLong(path)
        }
        let server: NIOAsyncChannel<NIOAsyncChannel<HTTPServerRequestPart, HTTPServerResponsePart>, Never>
        do {
            server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .bind(unixDomainSocketPath: stagingPath) { [self] channel in
                    admit(channel).flatMapThrowing {
                        // No pipelining assistance: it stops reading while an answer is pending, and NIO has no early
                        // EOF for Unix sockets, so a hook that gives up (curl killed at Claude Code's timeout) would go
                        // unnoticed. Reading on lets the close cancel the parked request; NIOAsyncChannel's back
                        // pressure still bounds what a client can queue, and requests are answered in order.
                        try channel.pipeline.syncOperations.configureHTTPServerPipeline(withPipeliningAssistance: false,
                                                                                         withErrorHandling: false)
                        return try NIOAsyncChannel<HTTPServerRequestPart, HTTPServerResponsePart>(
                            wrappingChannelSynchronously: channel)
                    }
                }
        } catch {
            unlink(stagingPath)
            rmdir(staging)
            throw .bindFailed(String(describing: error))
        }
        var bound = stat()
        guard chmod(stagingPath, 0o600) == 0, rename(stagingPath, path) == 0, lstat(path, &bound) == 0 else {
            let reason = String(cString: strerror(errno))
            try? await server.channel.close()
            unlink(stagingPath)
            rmdir(staging)
            throw .bindFailed("chmod or rename: \(reason)")
        }
        rmdir(staging)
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
            $0.inode = bound.st_ino
        }
        Self.logger.info("hook listener on its Unix socket")
    }

    /// Stops accepting, closes every connection and removes the socket file (only if it is still this listener's).
    public func stop() async {
        let (channel, task, inode) = state.withLock { state -> ((any Channel)?, Task<Void, Never>?, ino_t?) in
            defer { state = State() }
            return (state.channel, state.task, state.inode)
        }
        try? await channel?.close()
        task?.cancel()
        await task?.value
        var info = stat()
        if let inode, lstat(socketPath, &info) == 0, (info.st_mode & S_IFMT) == S_IFSOCK, info.st_ino == inode {
            unlink(socketPath)
        }
    }

    /// Accept-time checks, on the child channel's event loop before any byte is read: the peer's uid, then the
    /// connection limit. A refused peer only sees the close (a failed initializer alone leaves the channel open).
    private func admit(_ channel: any Channel) -> EventLoopFuture<Void> {
        checkPeer(channel).flatMapErrorThrowing { error in
            channel.close(promise: nil)
            throw error
        }
    }

    private func checkPeer(_ channel: any Channel) -> EventLoopFuture<Void> {
        guard let provider = channel as? any SocketOptionProvider else {
            return channel.eventLoop.makeFailedFuture(Refused.noCredentials)
        }
        #if canImport(Darwin)
        let credentials: EventLoopFuture<xucred> = provider.unsafeGetSocketOption(
            level: SocketOptionLevel(SOL_LOCAL), name: SocketOptionName(LOCAL_PEERCRED))
        let peerUID = credentials.map { $0.cr_version == UInt32(XUCRED_VERSION) ? $0.cr_uid : nil }
        #else
        let credentials: EventLoopFuture<LinuxPeerCredentials> = provider.unsafeGetSocketOption(
            level: SocketOptionLevel(SOL_SOCKET), name: SocketOptionName(SO_PEERCRED))
        let peerUID = credentials.map { Optional($0.uid) }
        #endif
        return peerUID.flatMapThrowing { [self] (uid: uid_t?) in
            guard uid == allowedUID else {
                counters.withLock { $0.refusedForUID += 1 }
                Self.logger.notice("closed a hook peer with a foreign uid")
                throw Refused.foreignUID
            }
            let admitted = counters.withLock { counters -> Bool in
                guard counters.open < maxConnections else {
                    counters.refusedForLimit += 1
                    return false
                }
                counters.open += 1
                return true
            }
            guard admitted else {
                Self.logger.notice("closed a hook connection: \(self.maxConnections) already open")
                throw Refused.tooManyConnections
            }
            channel.closeFuture.whenComplete { [self] _ in counters.withLock { $0.open -= 1 } }
        }
    }

    private enum Refused: Error {
        case noCredentials
        case foreignUID
        case tooManyConnections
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
                        guard token.authorizes(requestHead.headers.first(name: "Authorization")) else {
                            // Refused before the body is read: nothing of it is buffered.
                            try await outbound.write(.head(HTTPResponseHead(
                                version: requestHead.version, status: .unauthorized,
                                headers: HTTPHeaders([("Content-Length", "0"), ("Connection", "close")]))))
                            try await outbound.write(.end(nil))
                            return
                        }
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

    /// Runs the handler for a known route and answers 200 with its body (empty for `nil`); the token was checked on
    /// the head. The handler's task is cancelled if the connection closes while it runs (Claude Code gave up).
    private func answer(_ head: HTTPRequestHead, body: Data?, inflight: borrowing Mutex<Inflight>) async
        -> (HTTPResponseStatus, Data?) {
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

#if !canImport(Darwin)
/// Linux `struct ucred` (`pid`, `uid`, `gid`), which Glibc only declares under `_GNU_SOURCE`.
struct LinuxPeerCredentials {
    var pid: Int32 = 0
    var uid: uid_t = 0
    var gid: gid_t = 0
}
#endif
