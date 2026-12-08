import Foundation
import Network
#if canImport(os)
import os
#endif
import TetherCore
import TetherTransport

/// What a `HostConnection` reports, in arrival order.
public enum ClientEvent: Sendable, Equatable {
    case welcome(Welcome)
    case sessionList([SessionInfo])
    case sessionUpdate(SessionUpdate)
    case sessionCreated(SessionCreated)
    /// `Replay` bytes not rendered before, starting at `seq`. Empty for the end-of-resume marker (or a frame that
    /// held only bytes already rendered).
    case replay(sessionID: WireID, seq: UInt64, bytes: Data)
    /// Live `Output` bytes not rendered before, starting at `seq`.
    case output(sessionID: WireID, seq: UInt64, bytes: Data)
    /// The client resets its terminal to `cols`×`rows`; chunks follow.
    case snapshotBegin(SnapshotBegin)
    case snapshotChunk(sessionID: WireID, bytes: Data)
    case snapshotEnd(SnapshotEnd)
    case inputAck(InputAck)
    case pong(Pong)
    /// A host-wide agent `Event` (including `approval_raised` / `approval_resolved`, E03 story 3).
    case event(EventMessage)
    /// A pending Approval with its real content (live, or re-sent after `Welcome`; key it by `request_id`).
    case approvalRequest(ApprovalRequest)
    /// The final state of an Approval, broadcast to every client.
    case approvalResolved(ApprovalResolved)
    case error(ProtocolError)
    /// The connection closed (peer close, local `disconnect()`, or a frame that did not decode).
    case disconnected
}

/// Errors of `HostConnection`.
public enum HostConnectionError: Error, Sendable, Equatable {
    case notConnected
    case alreadyConnected
    /// The connection closed before the answer arrived.
    case connectionClosed
    /// The host answered with this error.
    case rejected(ProtocolError)
    case transport(UnixSocketError)
    /// Remote: no stored address completed a mutual-TLS handshake with the pinned host (offline, or another host).
    case unreachable
    /// Remote: the pinned host refused this device's certificate (its TLS alert after the TLS 1.3 handshake, or an
    /// `auth.unauthorized` answer): the device was removed on the Mac (pairing-v1 §7). A connection that merely
    /// closes before `Welcome` (Mac asleep, tetherd restarting, network switch) is `connectionClosed`, not this.
    case refusedByHost
    /// No `Welcome` arrived within the handshake deadline.
    case timedOut
    /// Remote: `Welcome.host_id` is not the pinned host's id.
    case wrongHost
}

/// A byte stream `HostConnection` can queue frames on without waiting (Unix socket or mutual TLS).
protocol FrameChannel: TSPByteStream {
    func send(_ data: Data)
    /// The peer refused this client's identity (a TLS alert), once `read()` has ended.
    var refusedByPeer: Bool { get }
    /// What kind of address the connection reached.
    var addressKind: AddressKind { get }
}

extension UnixSocketConnection: FrameChannel {
    var refusedByPeer: Bool { false }
    var addressKind: AddressKind { .loopback }
}

extension TLSConnection: FrameChannel {
    var refusedByPeer: Bool {
        if case .tlsAlert = end { return true }
        return false
    }

    var addressKind: AddressKind { remoteEndpoint.map(AddressKind.init(endpoint:)) ?? .lan }
}

/// The client's connection to a host (AD-3): the local Unix socket (the Mac app) or mutual TLS 1.3 to a paired host
/// (the iPhone, `connect(to:pin:identity:)`).
///
/// - Output: per session it tracks `renderedOffset` (exclusive) and drops bytes below it, so a resend or a frame
///   still in flight from an earlier attachment is never rendered twice; a frame starting above it is a protocol
///   error and closes the connection.
/// - Input: numbered per session from 0 (`in_seq`), kept until an `InputAck` covers it; after an `Attach` or a
///   `Hello.resume` the first `InputAck` triggers a resend of what is still unacked (TSP §8).
/// - `Ack{out_ack}` goes out every 250 ms, or as soon as 256 KiB have been rendered since the last one.
public actor HostConnection {
    /// Port the client dials on the host (TCP transport, story 1.8).
    public nonisolated let port: UInt16
    /// `Hello.device_id` on the Unix socket (always the local device). A remote connection sends its identity's id.
    public nonisolated let deviceID: String
    public nonisolated let appVersion: String
    /// Everything received, in order. Never finishes: one stream across reconnects.
    public nonisolated let events: AsyncStream<ClientEvent>

    public static let ackInterval: Duration = .milliseconds(250)
    public static let ackBytes: UInt64 = 256 * 1024

    /// AD-5 liveness: a `Ping` every `ping`; a link that has received nothing for `dead` is closed (a half-open TCP
    /// connection after a network change or a Mac gone to sleep never reports an error by itself).
    public struct Liveness: Sendable {
        public var ping: Duration
        public var dead: Duration
        /// Longest wait for `Welcome` after `Hello`.
        public var handshake: Duration

        public init(ping: Duration = .seconds(10), dead: Duration = .seconds(25), handshake: Duration = .seconds(10)) {
            self.ping = ping
            self.dead = dead
            self.handshake = handshake
        }

        public static let standard = Liveness()
    }

    public nonisolated let liveness: Liveness

    private nonisolated let eventsContinuation: AsyncStream<ClientEvent>.Continuation
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "client")

    private var socket: (any FrameChannel)?
    private var endpoint: Endpoint?
    /// The `host_id` the next `Welcome` must carry (remote connections), else `nil`.
    private var expectedHostID: String?
    private var generation: UInt64 = 0
    private var tasks: [Task<Void, Never>] = []
    private var handshake: Handshake = .idle
    private var createWaiters: [WireID: CheckedContinuation<SessionInfo, any Error>] = [:]
    /// Local `host.*` requests waiting for their answer (`host.devices`, `host.pairing_issued`, `host.ok`).
    private var hostWaiters: [WireID: CheckedContinuation<TSPMessage, any Error>] = [:]
    /// `SessionRemove` calls waiting for the host's verdict, per session (each call has its own token).
    private var removeWaiters: [WireID: [UInt64: CheckedContinuation<Void, any Error>]] = [:]
    private var nextRemoveToken: UInt64 = 0
    private var streams: [WireID: StreamState] = [:]

    /// The last `Welcome` received.
    public private(set) var welcome: Welcome?
    /// Frames that started past the rendered offset (protocol errors); tests expect 0.
    public private(set) var gapCount = 0
    /// The kind of address the current (or last) connection reached (OKR-2 metrics: LAN or Tailscale).
    public private(set) var addressKind: AddressKind?
    /// The last `Event.ev_seq` received on any connection of this object (`nil` before the first).
    public private(set) var lastEventSeq: UInt64?
    /// When the current connection last received a byte.
    private var lastReceived: ContinuousClock.Instant = .now

    private enum Endpoint {
        case unix(String)
        case remote(PairedHost, pin: Data, identity: TLSIdentity, services: [NWEndpoint])
    }

    private enum Handshake {
        case idle
        case waiting(CheckedContinuation<Welcome, any Error>?)
        case done
        case failed(HostConnectionError)
    }

    private struct StreamState {
        var attached = false
        /// Exclusive: the first byte not rendered yet.
        var outNext: UInt64 = 0
        var ackedOut: UInt64 = 0
        /// The next `in_seq` to assign.
        var inSeq: UInt64 = 0
        /// Sent input not yet covered by an `InputAck`, in order.
        var unacked: [DataFrame] = []
        var resendOnAck = false

        var lowestUnacked: UInt64 { unacked.first?.seq ?? inSeq }
    }

    public init(port: UInt16 = TetherConstants.tspPort, deviceID: String = "local", appVersion: String = "0.1.0",
                liveness: Liveness = .standard) {
        self.port = port
        self.deviceID = deviceID
        self.appVersion = appVersion
        self.liveness = liveness
        (events, eventsContinuation) = AsyncStream.makeStream(of: ClientEvent.self)
    }

    /// Transport identity the connection will present.
    public var transportIdentity: TransportIdentity {
        TransportIdentity(port: port)
    }

    public var isConnected: Bool { socket != nil }

    /// True once `connect` has succeeded at least once: `reconnect()` knows where to go.
    public var hasEndpoint: Bool { endpoint != nil }

    /// `Hello.ev_ack` for the next remote connection (TSP §8, agent-events §5): 0 at first, so the host replays its
    /// event ring (the Inbox's 24 h approval history), then the event after the last one seen, so a resume replays only
    /// what was missed.
    public var eventAck: UInt64 { lastEventSeq.map { $0 + 1 } ?? 0 }

    // MARK: - Connection

    /// Dials the Unix socket, sends `Hello` (with `resume` cursors and `evAck`) and waits for `Welcome`.
    ///
    /// - Parameter evAck: `Hello.ev_ack` (exclusive): the host replays its `Event`s from there when its ring still
    ///   holds them, else sends a fresh `SessionList` (`docs/contracts/agent-events-v1.md` §5). The Mac app sends it
    ///   to rebuild the approval history (epic-multi-agent-cockpit story 2).
    @discardableResult
    public func connect(socketPath: String, resume: [ResumeCursor] = [],
                        evAck: UInt64? = nil) async throws(HostConnectionError) -> Welcome {
        guard socket == nil else { throw .alreadyConnected }
        let socket: UnixSocketConnection
        do {
            socket = try UnixSocketConnection.connect(path: socketPath)
        } catch {
            throw .transport(error)
        }
        endpoint = .unix(socketPath)
        expectedHostID = nil
        return try await start(socket, deviceID: deviceID, resume: resume, evAck: evAck)
    }

    /// Dials a paired host over mutual TLS 1.3 (AD-5, AD-9): races its stored addresses (then `services`, the
    /// Bonjour services `HostDiscovery` matched to this host) pinning `pin`, presents
    /// `identity`, sends `Hello` with `identity.id` and accepts only a `Welcome` whose `host_id` is `host.hostID`.
    ///
    /// - Throws: `unreachable` when no address completes the handshake; `refusedByHost` when the host ends the
    ///   connection (or answers `auth.unauthorized`) before `Welcome`, which is how a revoked device learns it;
    ///   `wrongHost` on another `host_id`.
    @discardableResult
    public func connect(to host: PairedHost, pin: Data, identity: TLSIdentity, resume: [ResumeCursor] = [],
                        services: [NWEndpoint] = [], stagger: Duration = AddressRace.stagger,
                        timeout: Duration = .seconds(10),
                        evAck: UInt64? = nil) async throws(HostConnectionError) -> Welcome {
        guard socket == nil else { throw .alreadyConnected }
        let connection: TLSConnection
        do {
            connection = try await AddressRace.connect(addresses: host.addresses, port: host.port, services: services,
                                                       identity: identity, hostPin: pin, stagger: stagger,
                                                       timeout: timeout)
        } catch {
            throw .unreachable
        }
        endpoint = .remote(host, pin: pin, identity: identity, services: services)
        expectedHostID = host.hostID
        do {
            return try await start(connection, deviceID: identity.id, resume: resume, evAck: evAck)
        } catch .rejected(let error) where error.code == TetherError.unauthorized.wireCode {
            throw .refusedByHost
        }
    }

    private func start(_ socket: any FrameChannel, deviceID: String, resume: [ResumeCursor],
                       evAck: UInt64? = nil) async throws(HostConnectionError) -> Welcome {
        self.socket = socket
        generation += 1
        let generation = generation
        handshake = .waiting(nil)
        addressKind = socket.addressKind
        lastReceived = .now
        tasks.append(Task { await self.readLoop(socket, generation: generation) })
        let deadline = liveness.handshake
        tasks.append(Task {
            try? await Task.sleep(for: deadline)
            self.handshakeDeadline(generation: generation)
        })
        for cursor in resume {
            streams[cursor.sessionID, default: StreamState()].resendOnAck = true
        }
        send(.hello(Hello(protoMin: VersionNegotiation.current, protoMax: VersionNegotiation.current,
                          deviceID: deviceID, appVersion: appVersion, resume: resume, evAck: evAck)))
        let welcome: Welcome
        do {
            welcome = try await waitForWelcome()
        } catch let error as HostConnectionError {
            throw error
        } catch {
            throw .connectionClosed
        }
        tasks.append(Task { await self.ackLoop(generation: generation) })
        tasks.append(Task { await self.livenessLoop(generation: generation) })
        return welcome
    }

    /// No `Welcome` within `liveness.handshake`: the attempt fails and the connection closes.
    private func handshakeDeadline(generation: UInt64) {
        guard generation == self.generation, case .waiting = handshake else { return }
        logger.error("closing: no Welcome before the handshake deadline")
        finishHandshake(.failure(.timedOut))
        connectionEnded(generation: generation)
    }

    /// The cursors `Hello.resume` carries: every attached session's rendered offset and lowest unacked `in_seq`.
    private var resumeCursors: [ResumeCursor] {
        streams.filter(\.value.attached).map { id, stream in
            ResumeCursor(sessionID: id, outAck: stream.outNext, inNext: stream.lowestUnacked)
        }.sorted { $0.sessionID.string < $1.sessionID.string }
    }

    /// Reconnects to the last endpoint, resuming every session that was attached (TSP §8): `Hello.resume` stands for
    /// their `Attach`, unacked input is resent after the host's `InputAck`. `host`/`services` replace the stored
    /// addresses and Bonjour services (fresh browse results on each attempt).
    @discardableResult
    public func reconnect(host newHost: PairedHost? = nil,
                          services newServices: [NWEndpoint]? = nil) async throws(HostConnectionError) -> Welcome {
        guard let endpoint else { throw .notConnected }
        let resume = resumeCursors
        switch endpoint {
        case .unix(let socketPath):
            return try await connect(socketPath: socketPath, resume: resume, evAck: eventAck)
        case .remote(let host, let pin, let identity, let services):
            return try await connect(to: newHost ?? host, pin: pin, identity: identity, resume: resume,
                                     services: newServices ?? services, evAck: eventAck)
        }
    }

    /// Seeds a session's cursors from a cached screen (an app relaunch): bytes below `outNext` count as rendered and
    /// new input is numbered from `inSeq` (the host's `InputAck` corrects it upward). Ignored once the session is
    /// known on this connection.
    public func restore(_ sessionID: WireID, outNext: UInt64, inSeq: UInt64 = 0) {
        guard streams[sessionID] == nil else { return }
        var stream = StreamState()
        stream.outNext = outNext
        stream.ackedOut = outNext
        stream.inSeq = inSeq
        streams[sessionID] = stream
    }

    /// True while `sessionID` is attached on this connection (or rides `Hello.resume` on the next one).
    public func isAttached(_ sessionID: WireID) -> Bool {
        streams[sessionID]?.attached ?? false
    }

    /// The next `in_seq` this client will assign for `sessionID`.
    public func nextInputSeq(_ sessionID: WireID) -> UInt64 {
        streams[sessionID]?.inSeq ?? 0
    }

    /// Closes the connection. Session state (offsets, unacked input, attachments) is kept for `reconnect()`.
    public func disconnect() {
        connectionEnded(generation: generation)
    }

    private func waitForWelcome() async throws -> Welcome {
        switch handshake {
        case .done:
            if let welcome { return welcome }
            throw HostConnectionError.connectionClosed
        case .failed(let error):
            throw error
        case .idle, .waiting:
            return try await withCheckedThrowingContinuation { continuation in
                handshake = .waiting(continuation)
            }
        }
    }

    private func finishHandshake(_ result: Result<Welcome, HostConnectionError>) {
        let waiter: CheckedContinuation<Welcome, any Error>?
        if case .waiting(let pending) = handshake { waiter = pending } else { waiter = nil }
        switch result {
        case .success(let welcome):
            self.welcome = welcome
            handshake = .done
            waiter?.resume(returning: welcome)
        case .failure(let error):
            handshake = .failed(error)
            waiter?.resume(throwing: error)
        }
    }

    private func readLoop(_ socket: any FrameChannel, generation: UInt64) async {
        var decoder = FrameDecoder()
        reading: while let data = await socket.read() {
            guard self.generation == generation else { return }
            lastReceived = .now
            decoder.append(data)
            while true {
                let message: TSPMessage?
                do {
                    message = try decoder.next()
                } catch {
                    // Every decoder error is terminal (TSP §2): close, no Error frame needed.
                    logger.error("closing: undecodable frame from the host (\(error.wireCode, privacy: .public))")
                    break reading
                }
                guard let message else { break }
                guard self.generation == generation else { return }
                handle(message)
                guard self.generation == generation, self.socket != nil else { return }
            }
        }
        connectionEnded(generation: generation)
    }

    private func connectionEnded(generation: UInt64) {
        guard generation == self.generation, let socket else { return }
        let refused = socket.refusedByPeer
        socket.close()
        self.socket = nil
        for task in tasks { task.cancel() }
        tasks.removeAll()
        if case .waiting = handshake {
            finishHandshake(.failure(refused ? .refusedByHost : .connectionClosed))
        }
        let waiters = createWaiters.values
        createWaiters.removeAll()
        for waiter in waiters { waiter.resume(throwing: HostConnectionError.connectionClosed) }
        let hostWaiters = hostWaiters.values
        self.hostWaiters.removeAll()
        for waiter in hostWaiters { waiter.resume(throwing: HostConnectionError.connectionClosed) }
        let removeWaiters = removeWaiters.values.flatMap(\.values)
        self.removeWaiters.removeAll()
        for waiter in removeWaiters { waiter.resume(throwing: HostConnectionError.connectionClosed) }
        eventsContinuation.yield(.disconnected)
    }

    // MARK: - Requests

    /// `SessionCreate`; returns the new session (`SessionCreated`).
    public func createSession(argv: [String], cwd: String? = nil, cols: UInt16 = 80, rows: UInt16 = 24,
                              name: String? = nil) async throws(HostConnectionError) -> SessionInfo {
        guard socket != nil else { throw .notConnected }
        let requestID = WireID.makeV7()
        send(.sessionCreate(SessionCreate(requestID: requestID, argv: argv, cols: cols, rows: rows, cwd: cwd,
                                          name: name)))
        do {
            return try await withCheckedThrowingContinuation { continuation in
                createWaiters[requestID] = continuation
            }
        } catch let error as HostConnectionError {
            throw error
        } catch {
            throw .connectionClosed
        }
    }

    /// `host.device_list` (local socket only): the paired devices.
    public func listDevices() async throws(HostConnectionError) -> [PairedDeviceInfo] {
        let answer = try await hostRequest { .hostDeviceList(HostRequest(requestID: $0)) }
        guard case .hostDevices(let devices) = answer else { throw .connectionClosed }
        return devices.devices
    }

    /// `host.pairing_issue` (local socket only): a fresh pairing code. The URI holds the one-time code: render it,
    /// never log it.
    public func issuePairingCode() async throws(HostConnectionError) -> HostPairingIssued {
        let answer = try await hostRequest { .hostPairingIssue(HostRequest(requestID: $0)) }
        guard case .hostPairingIssued(let issued) = answer else { throw .connectionClosed }
        return issued
    }

    /// `host.pairing_cancel` (local socket only): the live code stops working at once.
    public func cancelPairingCode() async throws(HostConnectionError) {
        _ = try await hostRequest { .hostPairingCancel(HostRequest(requestID: $0)) }
    }

    /// `host.device_revoke` (local socket only): deletes the pairing and closes the device's connections.
    public func revokeDevice(_ deviceID: String) async throws(HostConnectionError) {
        _ = try await hostRequest { .hostDeviceRevoke(HostDeviceRevoke(requestID: $0, deviceID: deviceID)) }
    }

    /// `host.key_import` (local socket only): hands the owner's APNs `.p8` key to the host, which keeps it only in
    /// its Keychain. `rejected(push.key_invalid)` when the ids or the key are not valid; nothing is stored then.
    public func importAPNsKey(keyID: String, teamID: String, privateKeyPEM: String,
                              timeout: Duration = .seconds(15)) async throws(HostConnectionError) {
        _ = try await hostRequest(timeout: timeout) {
            .hostKeyImport(HostKeyImport(requestID: $0, keyID: keyID, teamID: teamID, privateKeyPEM: privateKeyPEM))
        }
    }

    /// `host.push_status_get` (local socket only): whether the host can send iPhone alerts.
    public func pushStatus(timeout: Duration = .seconds(10)) async throws(HostConnectionError) -> HostPushStatus {
        let answer = try await hostRequest(timeout: timeout) { .hostPushStatusGet(HostRequest(requestID: $0)) }
        guard case .hostPushStatus(let status) = answer else { throw .connectionClosed }
        return status
    }

    /// `PushRegister` (paired remote device only): this device's APNs token. The host answers nothing; an invalid
    /// field is ignored there (push-payload.md §6).
    public func registerPush(token: String, environment: PushEnvironment, bundleID: String)
        throws(HostConnectionError) {
        guard socket != nil else { throw .notConnected }
        send(.pushRegister(PushRegister(token: token, environment: environment, bundleID: bundleID)))
    }

    /// Sends a local `host.*` request and waits for the answer that carries its `request_id`, or for an `Error`
    /// whose `ref` names it. With a `timeout`, a host that never answers (an older tetherd ignores unknown
    /// `host.*` requests) ends the wait with `timedOut`.
    private func hostRequest(timeout: Duration? = nil,
                             _ make: (WireID) -> TSPMessage) async throws(HostConnectionError) -> TSPMessage {
        guard socket != nil else { throw .notConnected }
        let requestID = WireID.makeV7()
        send(make(requestID))
        if let timeout {
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.expireHostRequest(requestID)
            }
        }
        do {
            return try await withCheckedThrowingContinuation { continuation in
                hostWaiters[requestID] = continuation
            }
        } catch let error as HostConnectionError {
            throw error
        } catch {
            throw .connectionClosed
        }
    }

    private func expireHostRequest(_ requestID: WireID) {
        hostWaiters.removeValue(forKey: requestID)?.resume(throwing: HostConnectionError.timedOut)
    }

    /// `SessionKill`.
    public func kill(_ sessionID: WireID) throws(HostConnectionError) {
        guard socket != nil else { throw .notConnected }
        send(.sessionKill(SessionKill(sessionID: sessionID)))
    }

    /// `SessionRemove`: the host ends the session if it runs, deletes it and publishes `SessionUpdate{removed}`.
    /// Returns once the host says the session is gone: `SessionUpdate{removed}`, or `Error(session.not_found)`
    /// (another device or window removed it first). Throws `connectionClosed` when the connection ends first and
    /// `timedOut` after `timeout` (the host waits up to its kill grace for a running session to exit). Send it only
    /// to a host whose `Welcome` lists `HostFeature.sessionRemove` (older hosts ignore it).
    public func removeSession(_ sessionID: WireID,
                              timeout: Duration = .seconds(20)) async throws(HostConnectionError) {
        guard socket != nil else { throw .notConnected }
        nextRemoveToken += 1
        let token = nextRemoveToken
        send(.sessionRemove(SessionRemove(sessionID: sessionID)))
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.expireRemove(sessionID, token: token)
        }
        do {
            try await withCheckedThrowingContinuation { continuation in
                removeWaiters[sessionID, default: [:]][token] = continuation
            }
        } catch let error as HostConnectionError {
            throw error
        } catch {
            throw .connectionClosed
        }
    }

    private func expireRemove(_ sessionID: WireID, token: UInt64) {
        guard let waiter = removeWaiters[sessionID]?.removeValue(forKey: token) else { return }
        if removeWaiters[sessionID]?.isEmpty == true { removeWaiters[sessionID] = nil }
        waiter.resume(throwing: HostConnectionError.timedOut)
    }

    /// Ends every `removeSession` wait on `sessionID`: the session is gone.
    private func finishRemoves(_ sessionID: WireID) {
        guard let waiters = removeWaiters.removeValue(forKey: sessionID) else { return }
        for waiter in waiters.values { waiter.resume() }
    }

    /// `SessionRestart`: returns the new session (`SessionCreated`); the old one is removed. Throws `.rejected` with
    /// `session.launch_failed` when the command could not run again. Send it only to a host whose `Welcome` lists
    /// `HostFeature.sessionRestart` (older hosts ignore it, and this call would wait for the connection to close).
    public func restartSession(_ sessionID: WireID, cols: UInt16 = 80,
                               rows: UInt16 = 24) async throws(HostConnectionError) -> SessionInfo {
        guard socket != nil else { throw .notConnected }
        let requestID = WireID.makeV7()
        send(.sessionRestart(SessionRestart(requestID: requestID, sessionID: sessionID, cols: cols, rows: rows)))
        do {
            return try await withCheckedThrowingContinuation { continuation in
                createWaiters[requestID] = continuation
            }
        } catch let error as HostConnectionError {
            throw error
        } catch {
            throw .connectionClosed
        }
    }

    /// `FolderList`: the sub-folders of a host path (read as `SessionCreate.cwd`; `nil` is home). Throws `.rejected`
    /// with `folder.unreadable` for a missing or unreadable path, `.timedOut` after 15 s. Send it only to a host whose
    /// `Welcome` lists `HostFeature.folderList`.
    public func listFolders(_ path: String? = nil) async throws(HostConnectionError) -> FolderListing {
        let answer = try await hostRequest(timeout: .seconds(15)) { .folderList(FolderList(requestID: $0, path: path)) }
        guard case .folderListing(let listing) = answer else { throw .connectionClosed }
        return listing
    }

    /// `Attach` from `from` (default: the rendered offset). Unacked input is resent after the host's `InputAck`.
    public func attach(_ sessionID: WireID, from: UInt64? = nil) throws(HostConnectionError) {
        guard socket != nil else { throw .notConnected }
        var stream = streams[sessionID] ?? StreamState()
        if let from {
            stream.outNext = from
            stream.ackedOut = min(stream.ackedOut, from)
        }
        stream.attached = true
        stream.resendOnAck = true
        streams[sessionID] = stream
        send(.attach(Attach(sessionID: sessionID, fromOutSeq: stream.outNext, inNext: stream.lowestUnacked)))
    }

    /// `Detach`. Frames already in flight are still rendered (deduplicated by offset).
    public func detach(_ sessionID: WireID) throws(HostConnectionError) {
        // Off the next `Hello.resume` even while disconnected.
        streams[sessionID, default: StreamState()].attached = false
        guard socket != nil else { throw .notConnected }
        send(.detach(Detach(sessionID: sessionID)))
    }

    /// Types `bytes`: numbered from the session's next `in_seq` and kept until acked. Sent now when connected,
    /// otherwise on the next attach or reconnect.
    public func send(input bytes: Data, to sessionID: WireID) {
        guard !bytes.isEmpty else { return }
        var stream = streams[sessionID] ?? StreamState()
        guard let frames = try? DataChunker.frames(sessionID: sessionID, startSeq: stream.inSeq, bytes: bytes) else {
            logger.fault("in_seq overflow")
            return
        }
        stream.inSeq += UInt64(bytes.count)
        stream.unacked += frames
        streams[sessionID] = stream
        for frame in frames {
            send(.input(frame))
        }
    }

    /// `Resize`.
    public func resize(_ sessionID: WireID, cols: UInt16, rows: UInt16) throws(HostConnectionError) {
        guard socket != nil else { throw .notConnected }
        send(.resize(Resize(sessionID: sessionID, cols: cols, rows: rows)))
    }

    /// `Ping`; the host's `Pong` arrives as an event.
    public func ping(id: UInt64) throws(HostConnectionError) {
        guard socket != nil else { throw .notConnected }
        send(.ping(Ping(id: id, sentAt: Self.nowMillis())))
    }

    /// Sends the owner's answer to an Approval (`ApprovalCard.tap`). Throws `notConnected` when there is no
    /// connection, so the card can show "Couldn't reach {host}" with Retry; the host's verdict arrives as
    /// `ApprovalResolved` or `Error(approval.not_pending)`.
    public func answerApproval(_ answer: ApprovalAnswer) throws(HostConnectionError) {
        guard socket != nil else { throw .notConnected }
        send(.approvalAnswer(answer))
    }

    /// `host.session_focus` (local socket, the Mac app): while a session's window is focused, its permission
    /// requests stay on the Mac's own prompt (AD-10).
    public func setSessionFocus(_ sessionID: WireID, focused: Bool) throws(HostConnectionError) {
        guard socket != nil else { throw .notConnected }
        send(.hostSessionFocus(HostSessionFocus(requestID: WireID.makeV7(), sessionID: sessionID, focused: focused)))
    }

    /// Exclusive offset of the session's rendered output.
    public func renderedOffset(_ sessionID: WireID) -> UInt64 {
        streams[sessionID]?.outNext ?? 0
    }

    /// Input sent and not acked yet, in bytes.
    public func unackedInputCount(_ sessionID: WireID) -> Int {
        streams[sessionID]?.unacked.reduce(0) { $0 + $1.bytes.count } ?? 0
    }

    // MARK: - Receiving

    private func handle(_ message: TSPMessage) {
        switch message {
        case .welcome(let welcome):
            if let expectedHostID, welcome.hostID != expectedHostID {
                // Not the pinned host: nothing of it reaches the app.
                logger.error("closing: Welcome from an unexpected host_id")
                finishHandshake(.failure(.wrongHost))
                connectionEnded(generation: generation)
                return
            }
            finishHandshake(.success(welcome))
            eventsContinuation.yield(.welcome(welcome))
        case .error(let error):
            if case .waiting = handshake {
                finishHandshake(.failure(.rejected(error)))
            }
            if let ref = error.ref, let id = WireID(string: ref), let waiter = createWaiters.removeValue(forKey: id) {
                waiter.resume(throwing: HostConnectionError.rejected(error))
            }
            if let ref = error.ref, let id = WireID(string: ref), let waiter = hostWaiters.removeValue(forKey: id) {
                waiter.resume(throwing: HostConnectionError.rejected(error))
            }
            // `SessionRemove`'s `not_found` carries the session id: already gone, which is what Delete wanted.
            if error.code == TetherError.sessionNotFound.wireCode, let ref = error.ref, let id = WireID(string: ref) {
                finishRemoves(id)
            }
            eventsContinuation.yield(.error(error))
        case .sessionList(let list):
            eventsContinuation.yield(.sessionList(list.sessions))
        case .sessionUpdate(let update):
            if update.removed == true { finishRemoves(update.sessionID) }
            eventsContinuation.yield(.sessionUpdate(update))
        case .sessionCreated(let created):
            createWaiters.removeValue(forKey: created.requestID)?.resume(returning: created.session)
            eventsContinuation.yield(.sessionCreated(created))
        case .replay(let frame):
            render(frame, replay: true)
        case .output(let frame):
            render(frame, replay: false)
        case .snapshotBegin(let begin):
            var stream = streams[begin.sessionID] ?? StreamState()
            stream.outNext = begin.snapSeq
            streams[begin.sessionID] = stream
            eventsContinuation.yield(.snapshotBegin(begin))
        case .snapshotChunk(let frame):
            eventsContinuation.yield(.snapshotChunk(sessionID: frame.sessionID, bytes: frame.bytes))
        case .snapshotEnd(let end):
            eventsContinuation.yield(.snapshotEnd(end))
        case .inputAck(let ack):
            handleInputAck(ack)
            eventsContinuation.yield(.inputAck(ack))
        case .ping(let ping):
            send(.pong(Pong(echoing: ping)))
        case .pong(let pong):
            eventsContinuation.yield(.pong(pong))
        case .event(let event):
            lastEventSeq = max(lastEventSeq ?? 0, event.evSeq)
            eventsContinuation.yield(.event(event))
        case .approvalRequest(let request):
            eventsContinuation.yield(.approvalRequest(request))
        case .approvalResolved(let resolved):
            eventsContinuation.yield(.approvalResolved(resolved))
        case .hostDevices(let devices):
            hostWaiters.removeValue(forKey: devices.requestID)?.resume(returning: message)
        case .hostPairingIssued(let issued):
            hostWaiters.removeValue(forKey: issued.requestID)?.resume(returning: message)
        case .hostOK(let request):
            hostWaiters.removeValue(forKey: request.requestID)?.resume(returning: message)
        case .hostPushStatus(let status):
            hostWaiters.removeValue(forKey: status.requestID)?.resume(returning: message)
        case .folderListing(let listing):
            hostWaiters.removeValue(forKey: listing.requestID)?.resume(returning: message)
        default:
            logger.debug("ignored \(message.type.name, privacy: .public)")
        }
    }

    private func render(_ frame: DataFrame, replay: Bool) {
        var stream = streams[frame.sessionID] ?? StreamState()
        guard frame.seq <= stream.outNext else {
            gapCount += 1
            logger.error("closing: output starts past the rendered offset")
            connectionEnded(generation: generation)
            return
        }
        let end = frame.seq + UInt64(frame.bytes.count)
        var fresh = Data()
        if end > stream.outNext {
            fresh = Data(frame.bytes.dropFirst(Int(stream.outNext - frame.seq)))
        }
        let seq = stream.outNext
        stream.outNext = max(stream.outNext, end)
        streams[frame.sessionID] = stream
        if replay {
            eventsContinuation.yield(.replay(sessionID: frame.sessionID, seq: seq, bytes: fresh))
        } else if !fresh.isEmpty {
            eventsContinuation.yield(.output(sessionID: frame.sessionID, seq: seq, bytes: fresh))
        }
        if stream.outNext - stream.ackedOut >= Self.ackBytes {
            sendAck(frame.sessionID)
        }
    }

    private func handleInputAck(_ ack: InputAck) {
        var stream = streams[ack.sessionID] ?? StreamState()
        var kept: [DataFrame] = []
        for frame in stream.unacked {
            let end = frame.seq + UInt64(frame.bytes.count)
            guard end > ack.inNext else { continue }
            if frame.seq < ack.inNext {
                kept.append(DataFrame(sessionID: frame.sessionID, seq: ack.inNext,
                                      bytes: Data(frame.bytes.dropFirst(Int(ack.inNext - frame.seq)))))
            } else {
                kept.append(frame)
            }
        }
        stream.unacked = kept
        // The host's cursor wins (TSP §8): never number new input below it.
        stream.inSeq = max(stream.inSeq, ack.inNext)
        let resend = stream.resendOnAck
        stream.resendOnAck = false
        streams[ack.sessionID] = stream
        if resend {
            for frame in kept {
                send(.input(frame))
            }
        }
    }

    /// AD-5: pings while connected; closes a link that has been silent past `liveness.dead`.
    private func livenessLoop(generation: UInt64) async {
        var pingID: UInt64 = 0
        while !Task.isCancelled, generation == self.generation {
            try? await Task.sleep(for: min(liveness.ping, liveness.dead))
            guard !Task.isCancelled, generation == self.generation, socket != nil else { return }
            if ContinuousClock.now - lastReceived >= liveness.dead {
                logger.notice("closing: the host has been silent past the dead-peer timeout")
                connectionEnded(generation: generation)
                return
            }
            pingID += 1
            send(.ping(Ping(id: pingID, sentAt: Self.nowMillis())))
        }
    }

    private func ackLoop(generation: UInt64) async {
        while !Task.isCancelled, generation == self.generation {
            try? await Task.sleep(for: Self.ackInterval)
            guard !Task.isCancelled, generation == self.generation, socket != nil else { return }
            for (id, stream) in streams where stream.attached && stream.outNext > stream.ackedOut {
                sendAck(id)
            }
        }
    }

    private func sendAck(_ sessionID: WireID) {
        guard var stream = streams[sessionID] else { return }
        stream.ackedOut = stream.outNext
        streams[sessionID] = stream
        send(.ack(Ack(sessionID: sessionID, outAck: stream.outNext)))
    }

    /// Queues one frame on the socket, in call order. Dropped when disconnected.
    private func send(_ message: TSPMessage) {
        guard let socket else { return }
        do {
            socket.send(try message.encodedFrame())
        } catch {
            logger.fault("cannot encode \(message.type.name, privacy: .public)")
        }
    }

    private static func nowMillis() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }
}
