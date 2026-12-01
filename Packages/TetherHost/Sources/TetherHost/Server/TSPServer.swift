import Darwin
import Foundation
import os
import TetherCore
import TetherTransport

/// Settings of the local TSP server.
public struct TSPServerConfiguration: Sendable {
    /// Socket path; `nil` means `<storage root>/tetherd.sock`. Must fit in `sun_path` (103 bytes).
    public var socketPath: String?
    /// `Welcome.host_id`.
    public var hostID: String
    /// `Welcome.host_version`.
    public var hostVersion: String
    /// The only uid allowed to connect (AD-3).
    public var allowedUID: uid_t
    /// Turns `SessionCreate.argv` into the command the PTY runs (default: through the user's login shell).
    public var launch: @Sendable ([String]) -> [String]
    /// Bulk window of each attachment (TSP §4 backpressure).
    public var bulkWindow: Int

    /// 256 KiB: an attachment enqueues at most this much bulk, and only while less than this is queued.
    public static let defaultBulkWindow = 256 * 1024

    public init(socketPath: String? = nil, hostID: String = "local", hostVersion: String = "0.1.0",
                allowedUID: uid_t = getuid(),
                launch: @escaping @Sendable ([String]) -> [String] = { TSPServer.loginShellCommand($0) },
                bulkWindow: Int = TSPServerConfiguration.defaultBulkWindow) {
        self.socketPath = socketPath
        self.hostID = hostID
        self.hostVersion = hostVersion
        self.allowedUID = allowedUID
        self.launch = launch
        self.bulkWindow = max(bulkWindow, 1)
    }
}

/// The host's TSP server on the local Unix socket (AD-3): same-uid peers only, each one the device `local`.
///
/// One `ConnectionActor` per peer. The server broadcasts the registry's `SessionUpdate` deltas, and a fresh
/// `SessionList` after a client creates a session, to every connection past `Hello`.
public actor TSPServer {
    public nonisolated let registry: SessionRegistry
    public nonisolated let configuration: TSPServerConfiguration
    public nonisolated let socketPath: String

    private let metrics: ResumeMetrics
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "server")
    private var listener: UnixSocketListener?
    private var connections: [UInt64: ConnectionActor] = [:]
    private var nextConnectionID: UInt64 = 0
    private var acceptTask: Task<Void, Never>?
    private var updatesTask: Task<Void, Never>?

    public init(registry: SessionRegistry, configuration: TSPServerConfiguration = TSPServerConfiguration()) {
        self.registry = registry
        self.configuration = configuration
        socketPath = configuration.socketPath
            ?? registry.storage.root.appending(path: "tetherd.sock").path(percentEncoded: false)
        metrics = ResumeMetrics(url: registry.storage.metricsURL)
    }

    /// `argv` run through the user's login shell, so the session gets the user's `PATH`:
    /// `[$SHELL, "-l", "-c", "exec \"$@\"", "tether"] + argv`, or `[$SHELL, "-l"]` for an empty `argv`.
    /// `$SHELL` falls back to `/bin/zsh` when unset or empty.
    public static func loginShellCommand(_ argv: [String],
                                         environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        guard !argv.isEmpty else { return [shell, "-l"] }
        return [shell, "-l", "-c", "exec \"$@\"", "tether"] + argv
    }

    /// Binds the socket (0600) and starts accepting.
    public func start() throws(UnixSocketError) {
        guard listener == nil else { return }
        let listener = try UnixSocketListener(path: socketPath, allowedUID: configuration.allowedUID)
        self.listener = listener
        let connections = listener.connections
        acceptTask = Task {
            for await socket in connections {
                await self.accept(socket)
            }
        }
        let updates = registry.updates
        updatesTask = Task {
            for await update in updates {
                await self.broadcast(.sessionUpdate(update))
            }
        }
        logger.info("TSP listening on the local socket")
    }

    /// Stops accepting, closes every connection and removes the socket file. Sessions keep running.
    public func stop() async {
        listener?.stop()
        listener = nil
        acceptTask?.cancel()
        acceptTask = nil
        updatesTask?.cancel()
        updatesTask = nil
        let open = Array(connections.values)
        connections.removeAll()
        for connection in open {
            await connection.close()
        }
    }

    /// Open connections (tests).
    func openConnections() -> [ConnectionActor] {
        connections.keys.sorted().compactMap { connections[$0] }
    }

    private func accept(_ socket: UnixSocketConnection) async {
        guard listener != nil else {
            socket.close()
            return
        }
        nextConnectionID += 1
        let id = nextConnectionID
        let connection = ConnectionActor(
            id: id, socket: socket, registry: registry, configuration: configuration, metrics: metrics,
            onClose: { [weak self] id in await self?.remove(id) },
            onSessionsChanged: { [weak self] in await self?.sessionsChanged() })
        connections[id] = connection
        await connection.start()
    }

    private func remove(_ id: UInt64) {
        connections[id] = nil
    }

    private func sessionsChanged() async {
        let sessions = await registry.list()
        await broadcast(.sessionList(SessionList(sessions: sessions)))
    }

    private func broadcast(_ message: TSPMessage) async {
        for connection in connections.values {
            await connection.send(message)
        }
    }
}
