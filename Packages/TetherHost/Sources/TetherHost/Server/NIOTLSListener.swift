import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import NIOTLS
import Synchronization
import TetherCore
import TetherTransport

#if canImport(os)
import os
#endif

/// The host's mutual-TLS listener on SwiftNIO + NIOSSL (BoringSSL): the Linux host's remote endpoint (E05), with the
/// same contract as Network.framework's `TLSListener` (spike recipe §3).
///
/// - TLS 1.3 only, our self-signed identity, a **required** client certificate.
/// - No chain evaluation: the custom verification callback admits a peer whose leaf SPKI pin is in `peers`, or any
///   leaf while `pairingOpen()` says a pairing code is live. The pin is the whole trust decision.
/// - A connection is yielded only once its handshake has completed **and** the pin, read again at that point, is
///   still pinned (`.pinned`) or a pairing window is still open (`.pairing`). Anything else is closed without a byte
///   read (INV-3).
/// - No Bonjour: a Linux host is dialled by address (Tailscale), so `advertise` is ignored.
///
/// Built on every platform, so the Mac tests drive it with the real Network.framework client; only the Linux tetherd
/// listens through it.
///
/// `@unchecked Sendable`: `channel` is touched only under `state`; everything else is immutable or a `Mutex`.
public final class NIOTLSListener: @unchecked Sendable {
    public typealias Configuration = TLSListenerConfiguration

    public let configuration: Configuration
    /// Established, verified connections.
    public let connections: AsyncStream<NIOTLSConnection>

    private let peers: PinnedPeers
    private let pairingOpen: @Sendable () -> Bool
    private let sslContext: NIOSSLContext
    private let group: any EventLoopGroup
    private let connectionsContinuation: AsyncStream<NIOTLSConnection>.Continuation
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "transport")
    private let rejected = Mutex(0)
    private let state = Mutex<ListenerState>(ListenerState())

    private struct ListenerState {
        var channel: (any Channel)?
        var port: UInt16?
        var stopped = false
    }

    /// - Parameter pairingOpen: read at every handshake; while it returns true an unknown certificate completes the
    ///   handshake too, tagged `.pairing`. A pinned peer is always `.pinned`.
    public init(identity: TLSIdentity, peers: PinnedPeers, pairingOpen: @escaping @Sendable () -> Bool = { false },
                configuration: Configuration = Configuration(),
                group: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton) throws(TLSTransportError) {
        self.configuration = configuration
        self.peers = peers
        self.pairingOpen = pairingOpen
        self.group = group
        do {
            let certificate = try NIOSSLCertificate(bytes: Array(identity.certificateDER), format: .der)
            let key = try NIOSSLPrivateKey(bytes: Array(identity.privateKey.pemRepresentation.utf8), format: .pem)
            var tls = TLSConfiguration.makeServerConfiguration(certificateChain: [.certificate(certificate)],
                                                               privateKey: .privateKey(key))
            tls.minimumTLSVersion = .tlsv13
            tls.maximumTLSVersion = .tlsv13
            // Request and require a client certificate; the custom callback below replaces chain evaluation.
            tls.certificateVerification = .noHostnameVerification
            sslContext = try NIOSSLContext(configuration: tls)
        } catch {
            throw .identity(.certificate("NIOSSL: \(error)"))
        }
        (connections, connectionsContinuation) = AsyncStream.makeStream(of: NIOTLSConnection.self)
    }

    /// Connections refused so far: failed handshakes, timeouts and peers no longer pinned after the handshake.
    public var rejectedCount: Int { rejected.withLock { $0 } }

    /// The bound port once started.
    public var port: UInt16? { state.withLock { $0.port } }

    /// Starts listening; returns the bound port.
    public func start() async throws(TLSTransportError) -> UInt16 {
        let host: String
        if configuration.loopbackOnly {
            host = "127.0.0.1"
        } else if let address = configuration.bindAddress {
            host = address
        } else {
            // Dual stack: IPv4 peers arrive as v4-mapped addresses.
            host = "::"
        }
        let channel: any Channel
        do {
            channel = try await ServerBootstrap(group: group)
                .serverChannelOption(.backlog, value: 256)
                .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
                // TCP level: `.socketOption(.tcp_nodelay)` sets SOL_SOCKET option 1, which is SO_DEBUG. Linux
                // refuses it without CAP_NET_ADMIN and NIO then drops every accepted connection unseen.
                .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
                .childChannelInitializer { [weak self] channel in
                    guard let self else { return channel.close() }
                    return channel.eventLoop.makeCompletedFuture { try self.setUp(channel) }
                }
                .bind(host: host, port: Int(configuration.port))
                .get()
        } catch {
            throw .listener("\(error)")
        }
        let bound = channel.localAddress?.port.map { UInt16($0) }
        let stopped = state.withLock { state in
            if !state.stopped {
                state.channel = channel
                state.port = bound
            }
            return state.stopped
        }
        guard !stopped, let bound else {
            channel.close(promise: nil)
            throw .listener(stopped ? "stopped" : "no bound port")
        }
        logger.info("TSP listening on TCP \(host, privacy: .public) port \(bound, privacy: .public) (mutual TLS 1.3)")
        return bound
    }

    /// Stops listening. Established connections are not closed.
    public func stop() {
        let channel = state.withLock { state in
            state.stopped = true
            defer { state.channel = nil }
            return state.channel
        }
        channel?.close(promise: nil)
        connectionsContinuation.finish()
    }

    // MARK: - Per connection (on the child channel's event loop)

    private func setUp(_ channel: any Channel) throws {
        let verified = PeerPinBox()
        let peers = peers
        let pairingOpen = pairingOpen
        // Resumption: NIOSSL has no switch to turn TLS 1.3 tickets off (the Apple listener turns them off). A resumed
        // handshake skips this callback, so `verified` stays nil and `established` refuses the connection: a revoked
        // device can never resume its way back in. Keep the pin coming from this callback only.
        let ssl = NIOSSLServerHandler(context: sslContext) { certificates, promise in
            // The leaf's pin decides; nothing else is checked (self-signed certificates, spike pitfall 4).
            guard let leaf = certificates.first, let der = try? leaf.toDERBytes(),
                  let pin = SPKIPin.of(certificateDER: der), peers.contains(pin) || pairingOpen() else {
                promise.succeed(.failed)
                return
            }
            verified.set(pin)
            promise.succeed(.certificateVerified)
        }
        let bridge = NIOTLSConnection.InboundBridge()
        let timeout = configuration.handshakeTimeout
        let gate = HandshakeGate(timeout: TimeAmount.nanoseconds(Int64(timeout.components.seconds) * 1_000_000_000
                                     + Int64(timeout.components.attoseconds / 1_000_000_000))) { [weak self] channel in
            self?.established(channel, pin: verified.value, bridge: bridge)
        } refused: { [weak self] channel, reason in
            self?.refuse(channel, reason: reason)
        }
        try channel.pipeline.syncOperations.addHandler(ssl)
        try channel.pipeline.syncOperations.addHandler(gate)
        try channel.pipeline.syncOperations.addHandler(bridge)
    }

    private func established(_ channel: any Channel, pin: Data?, bridge: NIOTLSConnection.InboundBridge) {
        // Fail closed: the callback accepted this pin, but a revocation or the end of the pairing window may have
        // landed since.
        guard !state.withLock({ $0.stopped }), let pin else {
            refuse(channel, reason: "peer not pinned after handshake")
            return
        }
        let admission: TLSAdmission
        if peers.contains(pin) {
            admission = .pinned
        } else if pairingOpen() {
            admission = .pairing
        } else {
            refuse(channel, reason: "peer not pinned after handshake")
            return
        }
        let connection = NIOTLSConnection(channel: channel, bridge: bridge, peerPin: pin, admission: admission)
        // `stop()` may finish the stream after the check above: nobody would ever close this one.
        if case .terminated = connectionsContinuation.yield(connection) {
            connection.close()
        }
    }

    private func refuse(_ channel: any Channel, reason: StaticString) {
        channel.close(promise: nil)
        rejected.withLock { $0 += 1 }
        logger.notice("refused a TCP peer: \(reason, privacy: .public)")
    }
}

/// The pin the verification callback accepted, read when the handshake completes.
private final class PeerPinBox: Sendable {
    private let pin = Mutex<Data?>(nil)

    func set(_ value: Data) {
        pin.withLock { $0 = value }
    }

    var value: Data? { pin.withLock { $0 } }
}

/// Holds a new connection until its TLS handshake completes (then hands it over once) or fails or times out (then
/// closes it). Sits right after the TLS handler, so no application byte reaches the bridge before the hand-over.
private final class HandshakeGate: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    // `@unchecked`: every member is touched on the channel's event loop only.
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private let timeout: TimeAmount
    private let completed: (any Channel) -> Void
    private let refused: (any Channel, StaticString) -> Void
    private var settled = false
    private var timer: Scheduled<Void>?

    init(timeout: TimeAmount, completed: @escaping (any Channel) -> Void,
         refused: @escaping (any Channel, StaticString) -> Void) {
        self.timeout = timeout
        self.completed = completed
        self.refused = refused
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        timer = context.eventLoop.scheduleTask(in: timeout) { [self] in
            guard !settled else { return }
            settled = true
            refused(channel, "handshake timed out")
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case TLSUserEvent.handshakeCompleted = event, !settled {
            settled = true
            timer?.cancel()
            completed(context.channel)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if !settled {
            settled = true
            timer?.cancel()
            refused(context.channel, "handshake failed")
            return
        }
        context.fireErrorCaught(error)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !settled {
            settled = true
            timer?.cancel()
            refused(context.channel, "handshake failed")
        }
        context.fireChannelInactive()
    }
}

/// One established mutual-TLS connection served by `NIOTLSListener`, as a TSP byte stream.
///
/// Reads are pulled: bytes the peer sends are buffered up to `highWater`, then the channel stops reading until
/// `read()` drains them, so a fast peer cannot grow the host's memory without bound.
public final class NIOTLSConnection: TSPByteStream, Sendable {
    /// SPKI pin of the verified peer.
    public let peerPin: Data
    /// Why the host let this peer in.
    public let admission: TLSAdmission
    private let channel: any Channel
    private let bridge: InboundBridge

    init(channel: any Channel, bridge: InboundBridge, peerPin: Data, admission: TLSAdmission) {
        self.channel = channel
        self.bridge = bridge
        self.peerPin = peerPin
        self.admission = admission
        bridge.attach(channel)
    }

    /// The peer's `device_id`.
    public var peerID: String { PeerID.of(spkiHash: peerPin) }

    /// The peer's address, as NIO reports it (logs only).
    public var remoteAddress: String? { channel.remoteAddress?.ipAddress }

    public func read() async -> Data? {
        await bridge.next()
    }

    public func write(_ data: Data) async throws {
        try await channel.writeAndFlush(ByteBuffer(bytes: data)).get()
    }

    /// Queues `data` without waiting: writes reach the event loop in call order, so frames never interleave.
    public func send(_ data: Data) {
        channel.writeAndFlush(ByteBuffer(bytes: data), promise: nil)
    }

    public func close() {
        channel.close(promise: nil)
        bridge.finish()
    }

    /// Bytes from the channel to `read()`.
    final class InboundBridge: ChannelInboundHandler, @unchecked Sendable {
        // `@unchecked`: `state` is a `Mutex`; `channel` is set once, before any read.
        typealias InboundIn = ByteBuffer

        /// Buffered bytes past which the channel stops reading.
        static let highWater = 4 * 1024 * 1024

        private struct State {
            var chunks: [Data] = []
            var buffered = 0
            var ended = false
            var waiter: CheckedContinuation<Data?, Never>?
            var paused = false
        }

        private let state = Mutex(State())
        private let attached = Mutex<(any Channel)?>(nil)

        func attach(_ channel: any Channel) {
            attached.withLock { $0 = channel }
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let buffer = unwrapInboundIn(data)
            let bytes = Data(buffer.readableBytesView)
            guard !bytes.isEmpty else { return }
            let (waiter, pause) = state.withLock { state -> (CheckedContinuation<Data?, Never>?, Bool) in
                if let waiter = state.waiter {
                    state.waiter = nil
                    return (waiter, false)
                }
                state.chunks.append(bytes)
                state.buffered += bytes.count
                if state.buffered > Self.highWater, !state.paused {
                    state.paused = true
                    return (nil, true)
                }
                return (nil, false)
            }
            if let waiter {
                waiter.resume(returning: bytes)
            } else if pause {
                context.channel.setOption(.autoRead, value: false).whenComplete { _ in }
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            finish()
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            // A TLS alert or reset ends the stream, as on the Network.framework side.
            finish()
            context.close(promise: nil)
        }

        func finish() {
            let waiter = state.withLock { state -> CheckedContinuation<Data?, Never>? in
                state.ended = true
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(returning: nil)
        }

        func next() async -> Data? {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                let (result, resume): (Data??, Bool) = state.withLock { state in
                    if !state.chunks.isEmpty {
                        let chunk = state.chunks.removeFirst()
                        state.buffered -= chunk.count
                        let resume = state.paused && state.buffered <= Self.highWater / 2
                        if resume { state.paused = false }
                        return (.some(chunk), resume)
                    }
                    if state.ended { return (.some(nil), false) }
                    state.waiter = continuation
                    return (nil, false)
                }
                if resume {
                    attached.withLock { $0 }?.setOption(.autoRead, value: true).whenComplete { _ in }
                }
                if let result {
                    continuation.resume(returning: result)
                }
            }
        }
    }
}
