import Dispatch
import Foundation
import Network
import os
import Security
import Synchronization
import TetherCore

/// Errors of the mutual-TLS transport.
public enum TLSTransportError: Error, Sendable, Equatable {
    /// The TLS parameters could not be built from the identity.
    case identity(TLSIdentityError)
    /// The listener could not start (port in use, invalid port, …).
    case listener(String)
    /// The connection failed before `.ready`: refused, or the TLS handshake was rejected by either side.
    case handshake(String)
    /// The connection did not reach `.ready` in time.
    case timeout
}

/// The SPKI pins a side accepts, read by the TLS verify block at every handshake (so a removal applies to the very
/// next connection). The host's instance is its paired-device list; story 1.9 keeps it in step with pairing.
public final class PinnedPeers: Sendable {
    private let pins: Mutex<Set<Data>>

    public init<Pins: Sequence<Data>>(_ pins: Pins = [Data]()) {
        self.pins = Mutex(Set(pins))
    }

    public func contains(_ pin: Data) -> Bool {
        pins.withLock { $0.contains(pin) }
    }

    public func insert(_ pin: Data) {
        _ = pins.withLock { $0.insert(pin) }
    }

    /// Removes a pin (revocation): later handshakes presenting it fail.
    public func remove(_ pin: Data) {
        _ = pins.withLock { $0.remove(pin) }
    }

    public var all: Set<Data> {
        pins.withLock { $0 }
    }
}

/// TLS options shared by host and client (spike recipe §3): TLS 1.3 only, our identity, a required peer certificate,
/// and an SPKI pin check in place of chain evaluation (the certificates are self-signed; the pin is the trust).
/// Session tickets stay off: a resumed session might skip the verify block, and with it revocation.
public enum MutualTLS {
    public static func parameters(identity: TLSIdentity, queue: DispatchQueue,
                                  accept: @escaping @Sendable (Data) -> Bool) throws(TLSTransportError) -> NWParameters {
        let secIdentity: SecIdentity
        do {
            secIdentity = try identity.secIdentity()
        } catch {
            throw .identity(error)
        }
        guard let localIdentity = sec_identity_create(secIdentity) else {
            throw .identity(.security("sec_identity_create failed"))
        }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_local_identity(options, localIdentity)
        // Server: request and require a client certificate. Client: require the server's.
        sec_protocol_options_set_peer_authentication_required(options, true)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_verify_block(options, { _, trust, complete in
            // No SecTrustEvaluate: the leaf's SPKI pin is the whole trust decision. Always complete (pitfall 5).
            complete(peerPin(of: sec_trust_copy_ref(trust).takeRetainedValue()).map(accept) ?? false)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: tls, tcp: tcp)
    }

    /// The SPKI pin of the leaf certificate in `trust`.
    static func peerPin(of trust: SecTrust) -> Data? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            return nil
        }
        return SPKIPin.of(certificate: leaf)
    }

    /// The SPKI pin of the peer leaf certificate the established connection `connection` verified.
    static func peerPin(of connection: NWConnection) -> Data? {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return nil
        }
        let leaf = Box<SecCertificate>()
        _ = sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) { certificate in
            leaf.setIfEmpty(sec_certificate_copy_ref(certificate).takeRetainedValue())
        }
        return leaf.value.flatMap(SPKIPin.of(certificate:))
    }
}

/// How the host admitted a TLS peer.
public enum TLSAdmission: Sendable, Equatable {
    /// The peer's SPKI is pinned (a paired device; on the client side, the expected host).
    case pinned
    /// The peer's SPKI is unknown and was admitted only because a pairing code is live (story 1.9): the connection
    /// may carry `PairComplete` and nothing else.
    case pairing
}

/// One established mutual-TLS connection, as a TSP byte stream.
///
/// `@unchecked Sendable`: the only state is the immutable `NWConnection` (itself thread-safe) and a `Mutex`.
public final class TLSConnection: TSPByteStream, @unchecked Sendable {
    /// SPKI pin of the verified peer.
    public let peerPin: Data
    /// Why the host let this peer in.
    public let admission: TLSAdmission
    private let connection: NWConnection
    private let closed = Mutex(false)
    private let ending = Mutex(TLSEnd.open)

    /// Bytes read per `read()` call at most.
    public static let readChunk = 256 * 1024

    init(connection: NWConnection, peerPin: Data, admission: TLSAdmission = .pinned) {
        self.connection = connection
        self.peerPin = peerPin
        self.admission = admission
    }

    /// The peer's `device_id` or `host_id`.
    public var peerID: String { PeerID.of(spkiHash: peerPin) }

    /// How the stream ended, once `read()` has returned `nil`.
    public var end: TLSEnd { ending.withLock { $0 } }

    /// The address the connection reached (the race winner), when Network.framework reports it.
    public var remoteEndpoint: NWEndpoint? { connection.currentPath?.remoteEndpoint }

    public func read() async -> Data? {
        guard !closed.withLock({ $0 }) else { return nil }
        let connection = connection
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readChunk) { data, _, isComplete, error in
                // Bytes first; EOF or an error (including a peer's TLS alert, pitfall 1) ends the stream.
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    self.ending.withLock { end in
                        guard case .open = end else { return }
                        end = TLSEnd(error: error, isComplete: isComplete)
                    }
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    public func write(_ data: Data) async throws {
        guard !closed.withLock({ $0 }) else { throw TLSTransportError.handshake("connection closed") }
        let connection = connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// Queues `data` without waiting: `NWConnection` sends in call order, so frames never interleave or reorder.
    /// Dropped once closed; a send error surfaces as the end of `read()`.
    public func send(_ data: Data) {
        guard !closed.withLock({ $0 }) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    public func close() {
        let wasClosed = closed.withLock { closed in
            defer { closed = true }
            return closed
        }
        guard !wasClosed else { return }
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

/// How a `TLSConnection`'s stream ended.
public enum TLSEnd: Sendable, Equatable {
    /// Still open (or closed locally before any read ended).
    case open
    /// The peer closed cleanly, or the transport failed (reset, timeout, network gone): nothing says why.
    case closed
    /// The peer ended the session with a TLS alert. In TLS 1.3 this is how a host that no longer pins this device
    /// refuses it: its verify block rejects the client certificate after the client is already `.ready` (pitfall 1).
    case tlsAlert(Int32)

    init(error: NWError?, isComplete: Bool) {
        if case .tls(let status) = error {
            self = .tlsAlert(status)
        } else {
            self = .closed
        }
    }
}

/// A value set at most once, readable from any thread.
final class Box<Value>: @unchecked Sendable {
    // `@unchecked`: `stored` is only touched under `lock`.
    private let lock = NSLock()
    private var stored: Value?

    /// Stores `value` unless a value is already stored; true when it was stored.
    @discardableResult
    func setIfEmpty(_ value: Value) -> Bool {
        lock.withLock {
            guard stored == nil else { return false }
            stored = value
            return true
        }
    }

    var value: Value? { lock.withLock { stored } }
}

/// Waits for one `NWConnection` to reach `.ready`, once; every other outcome is a failure.
private final class ReadyWaiter: Sendable {
    private let continuation = Mutex<CheckedContinuation<Void, any Error>?>(nil)

    func install(_ continuation: CheckedContinuation<Void, any Error>) {
        self.continuation.withLock { $0 = continuation }
    }

    func finish(_ result: Result<Void, TLSTransportError>) {
        let waiting = continuation.withLock { current in
            defer { current = nil }
            return current
        }
        waiting?.resume(with: result.mapError { $0 as any Error })
    }
}

/// The client side: dials a host and pins its SPKI.
public enum TLSClient {
    /// Connects to `host:port`, presenting `identity` and accepting only a server whose SPKI pin is `hostPin`.
    ///
    /// In TLS 1.3 the client is ready before the host has checked the client certificate (spike pitfall 1): a host
    /// that rejects this identity makes the first `read()` return `nil`. Treat the host as reached only once
    /// `Hello`/`Welcome` has completed.
    public static func connect(host: String, port: UInt16, identity: TLSIdentity, hostPin: Data,
                               timeout: Duration = .seconds(10)) async throws(TLSTransportError) -> TLSConnection {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw .handshake("invalid port \(port)") }
        return try await connect(to: .hostPort(host: NWEndpoint.Host(host), port: nwPort), identity: identity,
                                 hostPin: hostPin, timeout: timeout)
    }

    /// Connects to `endpoint` (an address, or a Bonjour service the caller already matched to a paired host),
    /// pinning `hostPin` like `connect(host:port:)`. Cancelling the calling task cancels the attempt at once.
    public static func connect(to endpoint: NWEndpoint, identity: TLSIdentity, hostPin: Data,
                               timeout: Duration = .seconds(10)) async throws(TLSTransportError) -> TLSConnection {
        let queue = DispatchQueue(label: "fr.lauriat.tether.tls-client")
        let parameters = try MutualTLS.parameters(identity: identity, queue: queue) { $0 == hostPin }
        let connection = NWConnection(to: endpoint, using: parameters)
        let waiter = ReadyWaiter()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: waiter.finish(.success(()))
            // TLS errors land in `.waiting` as well as `.failed` (pitfall 2): fail at once on those, and on a
            // refusal over a usable path. A path that is not usable yet (the Local Network prompt still up, policy
            // denied, no route) keeps waiting until `timeout`: it may become usable.
            case .waiting(let error):
                if case .tls = error {
                    waiter.finish(.failure(.handshake("\(error)")))
                } else if connection.currentPath?.status == .satisfied {
                    waiter.finish(.failure(.handshake("\(error)")))
                }
            case .failed(let error): waiter.finish(.failure(.handshake("\(error)")))
            case .cancelled: waiter.finish(.failure(.handshake("cancelled")))
            default: break
            }
        }
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    waiter.install(continuation)
                    connection.start(queue: queue)
                    queue.asyncAfter(deadline: .now() + seconds) { waiter.finish(.failure(.timeout)) }
                }
            } onCancel: {
                connection.cancel()
            }
        } catch {
            connection.stateUpdateHandler = nil
            connection.cancel()
            throw (error as? TLSTransportError) ?? .handshake("\(error)")
        }
        connection.stateUpdateHandler = nil
        guard !Task.isCancelled else {
            connection.cancel()
            throw .handshake("cancelled")
        }
        return TLSConnection(connection: connection, peerPin: hostPin)
    }
}

/// The host side: a TCP listener that accepts only mutual-TLS 1.3 peers whose SPKI pin is in `peers`, optionally
/// advertised over Bonjour (AD-5).
///
/// A connection is yielded only once its handshake has completed host-side **and** the verified peer certificate,
/// read back from the TLS metadata, is still in `peers` (admission `.pinned`), or `pairingOpen()` still says a
/// pairing code is live (admission `.pairing`, story 1.9). Anything else is cancelled without a byte read (INV-3).
///
/// `@unchecked Sendable`: `listener` and the handlers' state are touched only on `queue`, a serial queue, or behind
/// a `Mutex`; everything else is immutable.
public final class TLSListener: @unchecked Sendable {
    public struct Configuration: Sendable {
        /// TCP port; 0 picks an ephemeral port (tests).
        public var port: UInt16
        /// Bind 127.0.0.1 only (tests, smoke runs); the host listens on all interfaces.
        public var loopbackOnly: Bool
        /// Bonjour service name; `nil` lets the system use the computer name. Ignored when `advertise` is false.
        public var serviceName: String?
        /// Advertise `_tether._tcp`.
        public var advertise: Bool
        /// A connection not established by then is cancelled.
        public var handshakeTimeout: Duration
        /// The Bonjour TXT record (`id=<host_id>`, tsp-v1 §1), so a client dials only the services of hosts it is
        /// paired with.
        public var txtRecord: [String: String]

        public init(port: UInt16 = TetherConstants.tspPort, loopbackOnly: Bool = false, serviceName: String? = nil,
                    advertise: Bool = true, handshakeTimeout: Duration = .seconds(10),
                    txtRecord: [String: String] = [:]) {
            self.port = port
            self.loopbackOnly = loopbackOnly
            self.serviceName = serviceName
            self.advertise = advertise
            self.handshakeTimeout = handshakeTimeout
            self.txtRecord = txtRecord
        }
    }

    /// A change of the Bonjour registration.
    public enum ServiceEvent: Sendable, Equatable {
        case registered(name: String, type: String)
        case removed(name: String, type: String)
    }

    public let configuration: Configuration
    /// Established, verified connections.
    public let connections: AsyncStream<TLSConnection>
    /// Bonjour registration changes.
    public let serviceEvents: AsyncStream<ServiceEvent>

    private let peers: PinnedPeers
    private let pairingOpen: @Sendable () -> Bool
    private let parameters: NWParameters
    private let queue = DispatchQueue(label: "fr.lauriat.tether.tls-listener")
    private let connectionsContinuation: AsyncStream<TLSConnection>.Continuation
    private let serviceContinuation: AsyncStream<ServiceEvent>.Continuation
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "transport")
    private let rejected = Mutex(0)
    private let boundPort = Mutex<UInt16?>(nil)
    // queue-only
    private var listener: NWListener?
    private var stopped = false

    /// - Parameter pairingOpen: read synchronously at every handshake (the verify block cannot await); while it returns
    ///   true an unknown certificate completes the handshake too, tagged `.pairing`. A pinned peer is always `.pinned`.
    public init(identity: TLSIdentity, peers: PinnedPeers, pairingOpen: @escaping @Sendable () -> Bool = { false },
                configuration: Configuration = Configuration()) throws(TLSTransportError) {
        self.configuration = configuration
        self.peers = peers
        self.pairingOpen = pairingOpen
        parameters = try MutualTLS.parameters(identity: identity, queue: queue) { peers.contains($0) || pairingOpen() }
        parameters.allowLocalEndpointReuse = true
        (connections, connectionsContinuation) = AsyncStream.makeStream(of: TLSConnection.self)
        (serviceEvents, serviceContinuation) = AsyncStream.makeStream(of: ServiceEvent.self)
    }

    /// Connections refused so far: failed handshakes, timeouts and peers no longer pinned after the handshake.
    public var rejectedCount: Int { rejected.withLock { $0 } }

    /// The bound port once started.
    public var port: UInt16? { boundPort.withLock { $0 } }

    /// Starts listening; returns the bound port once the listener is ready.
    public func start() async throws(TLSTransportError) -> UInt16 {
        let port = configuration.port == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: configuration.port)
        guard let port else { throw .listener("invalid port \(configuration.port)") }
        let listener: NWListener
        do {
            if configuration.loopbackOnly {
                // `requiredInterfaceType = .loopback` only filters the interface; the socket is still bound to the
                // wildcard address (`*:port`). Binding the local endpoint itself is what keeps it off the network.
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
                listener = try NWListener(using: parameters)
            } else {
                listener = try NWListener(using: parameters, on: port)
            }
        } catch {
            throw .listener("\(error)")
        }
        if configuration.advertise {
            listener.service = NWListener.Service(name: configuration.serviceName,
                                                  type: TetherConstants.bonjourServiceType,
                                                  txtRecord: NWTXTRecord(configuration.txtRecord))
        }
        let serviceContinuation = serviceContinuation
        listener.serviceRegistrationUpdateHandler = { change in
            switch change {
            case .add(let endpoint):
                if case .service(let name, let type, _, _) = endpoint {
                    serviceContinuation.yield(.registered(name: name, type: type))
                }
            case .remove(let endpoint):
                if case .service(let name, let type, _, _) = endpoint {
                    serviceContinuation.yield(.removed(name: name, type: type))
                }
            @unknown default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handshake(connection)
        }
        let waiter = ReadyWaiter()
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.boundPort.withLock { $0 = listener.port?.rawValue }
                waiter.finish(.success(()))
            case .failed(let error), .waiting(let error):
                waiter.finish(.failure(.listener("\(error)")))
            case .cancelled:
                waiter.finish(.failure(.listener("cancelled")))
            default:
                break
            }
        }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                waiter.install(continuation)
                queue.async { [self] in
                    guard !stopped else {
                        waiter.finish(.failure(.listener("stopped")))
                        return
                    }
                    self.listener = listener
                    listener.start(queue: queue)
                }
            }
        } catch {
            stop()
            throw (error as? TLSTransportError) ?? .listener("\(error)")
        }
        guard let bound = self.port else {
            stop()
            throw .listener("no bound port")
        }
        logger.info("TSP listening on TCP \(bound, privacy: .public) (mutual TLS 1.3)")
        return bound
    }

    /// Stops listening and advertising. Established connections are not closed.
    public func stop() {
        queue.sync {
            stopped = true
            listener?.stateUpdateHandler = nil
            listener?.newConnectionHandler = nil
            listener?.cancel()
            listener = nil
        }
        connectionsContinuation.finish()
        serviceContinuation.finish()
    }

    // MARK: - Handshake (on `queue`)

    private func handshake(_ connection: NWConnection) {
        let settled = Box<Bool>()
        let settle: @Sendable () -> Bool = { settled.setIfEmpty(true) }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard settle() else { return }
                connection.stateUpdateHandler = nil
                self?.established(connection)
            case .failed, .waiting, .cancelled:
                guard settle() else { return }
                self?.refuse(connection, reason: "handshake failed")
            default:
                break
            }
        }
        let timeout = configuration.handshakeTimeout
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard settle() else { return }
            self?.refuse(connection, reason: "handshake timed out")
        }
        connection.start(queue: queue)
    }

    private func established(_ connection: NWConnection) {
        // Fail closed: the verify block accepted this pin, but a revocation or the end of the pairing window may have
        // landed since.
        guard !stopped, let pin = MutualTLS.peerPin(of: connection) else {
            refuse(connection, reason: "peer not pinned after handshake")
            return
        }
        let admission: TLSAdmission
        if peers.contains(pin) {
            admission = .pinned
        } else if pairingOpen() {
            admission = .pairing
        } else {
            refuse(connection, reason: "peer not pinned after handshake")
            return
        }
        connectionsContinuation.yield(TLSConnection(connection: connection, peerPin: pin, admission: admission))
    }

    private func refuse(_ connection: NWConnection, reason: StaticString) {
        connection.stateUpdateHandler = nil
        connection.cancel()
        rejected.withLock { $0 += 1 }
        logger.notice("refused a TCP peer: \(reason, privacy: .public)")
    }
}
