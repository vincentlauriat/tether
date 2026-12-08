#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
#if canImport(os)
import os
#endif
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
    /// `Welcome.host_name` and the pairing QR's `name`: the display name devices show (the computer name in tetherd).
    public var hostName: String?
    /// The only uid allowed to connect (AD-3).
    public var allowedUID: uid_t
    /// Turns `SessionCreate.argv` into the command the PTY runs (default: through the user's login shell).
    public var launch: @Sendable ([String]) -> [String]
    /// Bulk window of each attachment (TSP §4 backpressure).
    public var bulkWindow: Int

    /// 256 KiB: an attachment enqueues at most this much bulk, and only while less than this is queued.
    public static let defaultBulkWindow = 256 * 1024

    public init(socketPath: String? = nil, hostID: String = "local", hostVersion: String = "0.1.0",
                hostName: String? = nil, allowedUID: uid_t = getuid(),
                launch: @escaping @Sendable ([String]) -> [String] = { TSPServer.loginShellCommand($0) },
                bulkWindow: Int = TSPServerConfiguration.defaultBulkWindow) {
        self.socketPath = socketPath
        self.hostID = hostID
        self.hostVersion = hostVersion
        self.hostName = hostName.flatMap(PairingInvitation.cleanName)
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
    /// Bind the remote listener to 127.0.0.1 only (tests, smoke runs).
    public var loopbackOnly: Bool
    /// Bind the remote listener to this one address (`tetherd --listen`); the pairing QR then carries only it.
    public var bindAddress: String?
    public var liveness: Liveness
    public var handshakeTimeout: Duration
    /// Pairing (story 1.9): when set, its `peers` are the paired devices, its `window` admits unknown devices while a
    /// code is live, and the local socket answers `host.pairing_*` and `host.device_*`.
    public var pairing: PairingStore?
    /// The machine's addresses for the pairing QR (LAN, then Tailscale). Ignored in loopback-only mode.
    public var addresses: @Sendable () -> [String]

    /// The address the loopback-only listener binds, and the only one its pairing QR may carry.
    public static let loopbackAddress = "127.0.0.1"

    /// What the pairing QR advertises: the addresses the listener actually serves. A loopback-only listener
    /// answers on 127.0.0.1 alone, so advertising LAN or Tailscale addresses would only leak them.
    public func advertisedAddresses() -> [String] {
        if loopbackOnly { return [Self.loopbackAddress] }
        if let bindAddress { return [bindAddress] }
        return addresses()
    }

    public init(identity: TLSIdentity, pairedDevices: PinnedPeers, port: UInt16 = TetherConstants.tspPort,
                serviceName: String? = nil, advertise: Bool = true, loopbackOnly: Bool = false,
                liveness: Liveness = .default, handshakeTimeout: Duration = .seconds(10)) {
        self.init(identity: identity, pairedDevices: pairedDevices, pairing: nil, port: port,
                  serviceName: serviceName, advertise: advertise, loopbackOnly: loopbackOnly, liveness: liveness,
                  handshakeTimeout: handshakeTimeout, addresses: { HostAddresses.current() })
    }

    /// The endpoint with pairing: `pairing.peers` are the paired devices. tetherd builds the store with
    /// `PairingStore(storage:hostID: identity.id, hostSPKI: identity.spkiHash)` and calls `load()` first.
    public init(identity: TLSIdentity, pairing: PairingStore, port: UInt16 = TetherConstants.tspPort,
                serviceName: String? = nil, advertise: Bool = true, loopbackOnly: Bool = false,
                bindAddress: String? = nil, liveness: Liveness = .default, handshakeTimeout: Duration = .seconds(10),
                addresses: @escaping @Sendable () -> [String] = { HostAddresses.current() }) {
        self.init(identity: identity, pairedDevices: pairing.peers, pairing: pairing, port: port,
                  serviceName: serviceName, advertise: advertise, loopbackOnly: loopbackOnly, liveness: liveness,
                  handshakeTimeout: handshakeTimeout, addresses: addresses)
        self.bindAddress = bindAddress
    }

    private init(identity: TLSIdentity, pairedDevices: PinnedPeers, pairing: PairingStore?, port: UInt16,
                 serviceName: String?, advertise: Bool, loopbackOnly: Bool, liveness: Liveness,
                 handshakeTimeout: Duration, addresses: @escaping @Sendable () -> [String]) {
        self.identity = identity
        self.pairedDevices = pairedDevices
        self.pairing = pairing
        self.addresses = addresses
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
    private var remoteListener: HostTLSListener?
    private var remoteAcceptTask: Task<Void, Never>?
    private var remoteConfiguration: RemoteListenerConfiguration?
    private var remotePort: UInt16?
    private var eventLog: AgentEventLog?
    private var eventsTask: Task<Void, Never>?
    private var push: PushService?
    private var approvals: ApprovalBroker?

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
        let window = remote.pairing?.window
        let listener = try HostTLSListener(
            identity: remote.identity, peers: remote.pairedDevices,
            pairingOpen: { window?.isOpen() ?? false },
            configuration: .init(port: remote.port, loopbackOnly: remote.loopbackOnly,
                                 serviceName: remote.serviceName, advertise: remote.advertise,
                                 handshakeTimeout: remote.handshakeTimeout,
                                 txtRecord: HostServiceTXT.record(hostID: remote.identity.id),
                                 bindAddress: remote.bindAddress))
        remoteListener = listener
        let port: UInt16
        do {
            port = try await listener.start()
        } catch {
            remoteListener = nil
            throw error
        }
        remoteConfiguration = remote
        remotePort = port
        let connections = listener.connections
        remoteAcceptTask = Task {
            for await connection in connections {
                await self.acceptRemote(connection)
            }
        }
        startBroadcasting()
        return port
    }

    /// The remote listener, once started (tests).
    var remote: HostTLSListener? { remoteListener }

    /// Stops the remote listener and closes every remote connection. The local socket keeps serving.
    public func stopRemote() async {
        remoteListener?.stop()
        remoteListener = nil
        remoteConfiguration = nil
        remotePort = nil
        remoteAcceptTask?.cancel()
        remoteAcceptTask = nil
        let remote = connections.filter { $0.value.kind != .local }
        for (id, connection) in remote {
            connections[id] = nil
            await connection.close()
        }
    }

    /// Serves `log`'s events: every new `Event` is broadcast, `Welcome.ev_seq` is its head and `Hello.ev_ack` is
    /// replayed from its ring (`docs/contracts/agent-events-v1.md` §5). Called once by `AgentBridge.start`.
    public func serveEvents(from log: AgentEventLog) {
        guard eventLog == nil else { return }
        eventLog = log
        let events = log.events
        eventsTask = Task {
            for await event in events {
                await self.broadcast(.event(event))
            }
        }
    }

    private func eventReplay(_ evAck: UInt64?) async -> AgentEventLog.Replay {
        guard let eventLog else { return await ConnectionHooks.noEvents(evAck) }
        return await eventLog.replay(from: evAck)
    }

    private func startBroadcasting() {
        guard updatesTask == nil else { return }
        let updates = registry.updates
        updatesTask = Task {
            for await update in updates {
                await self.publish(update)
            }
        }
    }

    /// Sends content-free APNs alerts for the registry's updates through `service`, records the devices'
    /// `PushRegister`s and answers `host.key_import` (E03 story 4). Called once by `tetherd` at boot (story 1.6).
    public func servePush(_ service: PushService) {
        guard push == nil else { return }
        push = service
    }

    /// Sends permission requests to the devices and takes their answers through `broker` (E03 story 3). Called once
    /// by `AgentBridge.start`. From then on the broker is the only source of approval alerts, which carry the real
    /// `request_id`.
    public func serveApprovals(_ broker: ApprovalBroker) async {
        guard approvals == nil else { return }
        approvals = broker
        await broker.connect(ApprovalBroker.Outlet(
            canReachDevice: { [weak self] in await self?.approvalDeviceReachable() ?? false },
            readyDevices: { [weak self] in await self?.readyDeviceIDs() ?? [] },
            deliver: { [weak self] message in await self?.broadcast(message) },
            push: { [weak self] sessionID, requestID in await self?.pushApproval(sessionID, requestID) },
            deviceName: { [weak self] deviceID in await self?.deviceName(deviceID) }))
    }

    private func publish(_ update: SessionUpdate) async {
        await broadcast(.sessionUpdate(update))
        if update.state == .exited, let approvals {
            await approvals.sessionEnded(update.sessionID)
        }
        guard let push, let kind = PushService.alertKind(for: update) else { return }
        // With a broker, approval alerts come from it (with their request_id), never from the state change.
        if kind == .approval, approvals != nil { return }
        await push.sessionUpdated(update, connectedDevices: connectedDeviceIDs())
    }

    /// AD-10: a remote device can answer when it has a live connection or a valid push token (story 4's
    /// `PushService.isReachable`). The Mac's own socket does not count.
    private func approvalDeviceReachable() async -> Bool {
        if !connectedDeviceIDs().isEmpty { return true }
        guard let push else { return false }
        return await !push.reachableDeviceIDs().isEmpty
    }

    /// Devices with a connection past `Hello` (remote and local).
    private func readyDeviceIDs() async -> Set<String> {
        var ready: Set<String> = []
        for connection in connections.values where await connection.isReady {
            ready.insert(connection.deviceID)
        }
        return ready
    }

    private func pushApproval(_ sessionID: WireID, _ requestID: WireID) async {
        await push?.notify(.approval, sessionID: sessionID, requestID: requestID, connectedDevices: connectedDeviceIDs())
    }

    private func deviceName(_ deviceID: String) async -> String? {
        // The Mac's own socket is the host machine: devices read "Approved on {host}" with the name Welcome gives.
        if deviceID == ConnectionKind.local.deviceID {
            return configuration.hostName ?? Host.current().localizedName ?? "Mac"
        }
        return await remoteConfiguration?.pairing?.devices().first { $0.deviceID == deviceID }?.name
    }

    /// Ids of the paired devices with a live TSP connection.
    func connectedDeviceIDs() -> Set<String> {
        Set(connections.values.compactMap { connection -> String? in
            if case .remote(let deviceID, _, _) = connection.kind { return deviceID }
            return nil
        })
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
        eventsTask?.cancel()
        eventsTask = nil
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

    private func acceptRemote(_ connection: HostTLSConnection) async {
        guard let remote = remoteConfiguration else {
            connection.close()
            return
        }
        let kind: ConnectionKind
        switch connection.admission {
        case .pinned:
            // Re-checked on this actor: a revocation that ran after the handshake has already closed the device's
            // connections, so this one must not join the table.
            guard remote.pairedDevices.contains(connection.peerPin) else {
                connection.close()
                return
            }
            kind = .remote(deviceID: connection.peerID, devicePin: connection.peerPin, liveness: remote.liveness)
        case .pairing:
            guard remote.pairing != nil else {
                connection.close()
                return
            }
            kind = .pairing(devicePin: connection.peerPin, liveness: remote.liveness)
        }
        await accept(connection, kind: kind, hostID: remote.identity.id)
    }

    /// Revokes a paired device: deletes its record, unpins it (its next handshake fails) and closes its live
    /// connections at once (AD-9). Returns false when no such device is paired.
    @discardableResult
    public func revokeDevice(_ deviceID: String) async throws(PairingError) -> Bool {
        guard let pairing = remoteConfiguration?.pairing else { return false }
        // The store unpins before it rewrites the file, so the live connections close even when the write fails.
        let result: Result<PairedDevice?, PairingError>
        do {
            result = .success(try await pairing.revoke(deviceID))
        } catch {
            result = .failure(error)
        }
        let open = connections.filter { $0.value.kind.isRemoteDevice(deviceID) }
        for (id, connection) in open {
            connections[id] = nil
            await connection.close()
        }
        return try result.get() != nil
    }

    /// The local socket's `host.*` requests that pairing answers; `nil` for the others (story 1.6).
    private func hostRequest(_ message: TSPMessage) async -> TSPMessage? {
        switch message {
        case .hostPairingIssue(let request):
            guard let remote = remoteConfiguration, let pairing = remote.pairing, let port = remotePort else {
                return Self.pairingUnavailable(request.requestID)
            }
            let invitation = await pairing.issue(addresses: remote.advertisedAddresses(), port: port,
                                                   hostName: configuration.hostName)
            return .hostPairingIssued(HostPairingIssued(requestID: request.requestID, uri: invitation.uri,
                                                        expiresAt: invitation.expiresAt * 1000))
        case .hostPairingCancel(let request):
            guard let pairing = remoteConfiguration?.pairing else { return Self.pairingUnavailable(request.requestID) }
            await pairing.cancel()
            return .hostOK(request)
        case .hostDeviceList(let request):
            guard let pairing = remoteConfiguration?.pairing else { return Self.pairingUnavailable(request.requestID) }
            return .hostDevices(HostDevices(requestID: request.requestID, devices: await pairing.deviceInfos()))
        case .hostDeviceRevoke(let request):
            guard remoteConfiguration?.pairing != nil else { return Self.pairingUnavailable(request.requestID) }
            do {
                try await revokeDevice(request.deviceID)
            } catch {
                return .error(ProtocolError(code: TetherError.internalError.wireCode, message: error.message,
                                            fatal: true, ref: request.requestID.string))
            }
            return .hostOK(HostRequest(requestID: request.requestID))
        case .hostSessionFocus(let request):
            guard await registry.session(request.sessionID) != nil else {
                return .error(ProtocolError(.sessionNotFound, message: "no live session with this id",
                                            ref: request.requestID.string))
            }
            await approvals?.setFocused(request.focused, sessionID: request.sessionID)
            return .hostOK(HostRequest(requestID: request.requestID))
        case .hostKeyImport(let request):
            guard let push else {
                return .error(ProtocolError(code: TetherError.internalError.wireCode, message: "push is not running",
                                            fatal: false, ref: request.requestID.string))
            }
            do {
                try await push.importKey(request)
            } catch {
                // A Keychain failure is the host's problem, not a bad key.
                let code: TetherError = if case .keyStore = error { .internalError } else { .pushKeyInvalid }
                return .error(ProtocolError(code: code.wireCode, message: error.message, fatal: false,
                                            ref: request.requestID.string))
            }
            return .hostOK(HostRequest(requestID: request.requestID))
        case .hostPushStatusGet(let request):
            guard let push else {
                return .hostPushStatus(HostPushStatus(requestID: request.requestID, state: .notConfigured))
            }
            let status = await push.status()
            return .hostPushStatus(HostPushStatus(requestID: request.requestID, state: status.state,
                                                  keyID: status.keyID, teamID: status.teamID))
        default:
            return nil
        }
    }

    private static func pairingUnavailable(_ requestID: WireID) -> TSPMessage {
        .error(ProtocolError(code: TetherError.internalError.wireCode, message: "pairing is not running",
                             fatal: true, ref: requestID.string))
    }

    private func pairComplete(_ request: PairComplete, devicePin: Data) async -> Result<PairAccepted, PairingError> {
        guard let pairing = remoteConfiguration?.pairing else { return .failure(.noLiveCode) }
        do {
            let device = try await pairing.complete(request, devicePin: devicePin)
            return .success(PairAccepted(hostID: pairing.hostID, deviceID: device.deviceID,
                                         pairedAt: SessionMeta.unixMillis(device.pairedAt)))
        } catch {
            return .failure(error)
        }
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
            onSessionsChanged: { [weak self] in await self?.sessionsChanged() },
            hooks: ConnectionHooks(
                hostRequest: { [weak self] message in await self?.hostRequest(message) },
                pairComplete: { [weak self] request, pin in
                    await self?.pairComplete(request, devicePin: pin) ?? .failure(.noLiveCode)
                },
                eventReplay: { [weak self] ack in
                    await self?.eventReplay(ack) ?? AgentEventLog.Replay(next: 0, events: nil)
                },
                pushRegister: { [weak self] deviceID, registration in
                    await self?.pushRegister(deviceID, registration)
                },
                approvalAnswer: { [weak self] deviceID, answer in
                    guard let broker = await self?.approvals else {
                        return ProtocolError(.approvalNotPending, message: "no approval is pending",
                                             ref: answer.requestID.string)
                    }
                    return await broker.answer(answer, from: deviceID)
                },
                pendingApprovals: { [weak self] deviceID in
                    await self?.approvals?.pendingRequests(for: deviceID) ?? []
                },
                deviceSeen: { [weak self] deviceID in
                    await self?.remoteConfiguration?.pairing?.markSeen(deviceID)
                },
                hostAddresses: { [weak self] in
                    await self?.remoteConfiguration?.advertisedAddresses() ?? []
                }))
        connections[id] = connection
        await connection.start()
    }

    private func pushRegister(_ deviceID: String, _ registration: PushRegister) async {
        await push?.register(deviceID: deviceID, registration)
    }

    private func remove(_ id: UInt64) async {
        let wasLocal = connections[id]?.kind == .local
        connections[id] = nil
        // The Mac reports window focus over its socket; when its last link drops (quit, crash) nothing can say
        // "unfocused" any more, so no session stays local-only for good (AD-10).
        if wasLocal, !connections.values.contains(where: { $0.kind == .local }) {
            await approvals?.clearFocus()
        }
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

#if canImport(Network)
/// The host's remote listener: Network.framework on Apple platforms (Bonjour included).
typealias HostTLSListener = TLSListener
typealias HostTLSConnection = TLSConnection
#else
/// The host's remote listener: SwiftNIO + NIOSSL where Network.framework does not exist (the Linux host, E05).
typealias HostTLSListener = NIOTLSListener
typealias HostTLSConnection = NIOTLSConnection
#endif
