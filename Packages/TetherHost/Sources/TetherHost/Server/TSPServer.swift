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

/// The remote endpoint of the TSP server (AD-5, AD-9): mutual TLS 1.3 on TCP, advertised over Bonjour.
public struct RemoteListenerConfiguration: Sendable {
    /// The host identity (`TLSIdentity.loadOrCreate(store: KeychainKeyStore(), account: KeychainKeyStore.hostAccount)`
    /// in tetherd); its id is `Welcome.host_id` on TCP connections.
    public var identity: TLSIdentity
    /// SPKI pins of the paired devices, read at every handshake (story 1.9 keeps it in step with `devices.json`).
    public var pairedDevices: PinnedPeers
    /// TCP port: `HostSettings.tspPort` (7341 unless `host.json` overrides it); 0 picks an ephemeral port (tests).
    public var port: UInt16
    /// Bonjour service name; `nil` uses the computer name.
    public var serviceName: String?
    /// Advertise `_tether._tcp`.
    public var advertise: Bool
    /// Accept on the loopback interface only (tests).
    public var loopbackOnly: Bool
    public var liveness: Liveness
    public var handshakeTimeout: Duration

    public init(identity: TLSIdentity, pairedDevices: PinnedPeers, port: UInt16 = TetherConstants.tspPort,
                serviceName: String? = nil, advertise: Bool = true, loopbackOnly: Bool = false,
                liveness: Liveness = .default, handshakeTimeout: Duration = .seconds(10)) {
        self.identity = identity
        self.pairedDevices = pairedDevices
        self.port = port
        self.serviceName = serviceName
        self.advertise = advertise
        self.loopbackOnly = loopbackOnly
        self.liveness = liveness
        self.handshakeTimeout = handshakeTimeout
    }
}

/// The host's TSP server: the local Unix socket (AD-3; same-uid peers only, each one the device `local`) and,
/// once `startRemote` runs, the mutual-TLS TCP listener (AD-5; each peer the device its verified SPKI names).
///
/// One `ConnectionActor` per peer, local or remote, in one table. The server broadcasts the registry's `SessionUpdate` deltas, and a fresh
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
    private var remoteListener: TLSListener?
    private var remoteAcceptTask: Task<Void, Never>?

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
                await self.accept(socket, kind: .local, hostID: nil)
            }
        }
        startBroadcasting()
        logger.info("TSP listening on the local socket")
    }

    /// Starts the remote endpoint: mutual TLS 1.3 on `remote.port`, advertised as `_tether._tcp`. Returns the bound
    /// port. Only peers whose SPKI is in `remote.pairedDevices` get past the handshake; the server never reads a byte
    /// from anyone else. This is the entry point tetherd calls at boot (story 1.6).
    @discardableResult
    public func startRemote(_ remote: RemoteListenerConfiguration) async throws(TLSTransportError) -> UInt16 {
        if let port = remoteListener?.port { return port }
        let listener = try TLSListener(
            identity: remote.identity, peers: remote.pairedDevices,
            configuration: .init(port: remote.port, loopbackOnly: remote.loopbackOnly,
                                 serviceName: remote.serviceName, advertise: remote.advertise,
                                 handshakeTimeout: remote.handshakeTimeout))
        remoteListener = listener
        let port: UInt16
        do {
            port = try await listener.start()
        } catch {
            remoteListener = nil
            throw error
        }
        let connections = listener.connections
        let hostID = remote.identity.id
        let liveness = remote.liveness
        remoteAcceptTask = Task {
            for await connection in connections {
                await self.accept(connection, kind: .remote(deviceID: connection.peerID, liveness: liveness),
                                  hostID: hostID)
            }
        }
        startBroadcasting()
        return port
    }

    /// The remote listener, once started (tests).
    var remote: TLSListener? { remoteListener }

    /// Stops the remote listener and closes every remote connection. The local socket keeps serving.
    public func stopRemote() async {
        remoteListener?.stop()
        remoteListener = nil
        remoteAcceptTask?.cancel()
        remoteAcceptTask = nil
        let remote = connections.filter { $0.value.kind != .local }
        for (id, connection) in remote {
            connections[id] = nil
            await connection.close()
        }
    }

    private func startBroadcasting() {
        guard updatesTask == nil else { return }
        let updates = registry.updates
        updatesTask = Task {
            for await update in updates {
                await self.broadcast(.sessionUpdate(update))
            }
        }
    }

    /// Stops accepting, closes every connection and removes the socket file. Sessions keep running.
    public func stop() async {
        await stopRemote()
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

    private func accept(_ socket: any TSPByteStream, kind: ConnectionKind, hostID: String?) async {
        let listening = kind == .local ? listener != nil : remoteListener != nil
        guard listening else {
            socket.close()
            return
        }
        nextConnectionID += 1
        let id = nextConnectionID
        let connection = ConnectionActor(
            id: id, socket: socket, kind: kind, hostID: hostID, registry: registry, configuration: configuration,
            metrics: metrics,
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
