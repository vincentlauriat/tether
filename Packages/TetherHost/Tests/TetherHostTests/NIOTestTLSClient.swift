import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import NIOTLS
import TetherCore
@testable import TetherHost
import TetherTransport

/// A mutual TLS 1.3 client on SwiftNIO-SSL, for the tests: it presents `identity` and accepts only a host whose SPKI
/// pin is `hostPin`, as the iPhone does. On Linux it stands in for the Network.framework `TLSClient`, so the TSP tests
/// run against the Linux host's own `NIOTLSListener`.
enum NIOTestTLSClient {
    struct Refused: Error, CustomStringConvertible {
        let description: String
    }

    static func connect(host: String, port: UInt16, identity: TLSIdentity, hostPin: Data,
                        timeout: Duration = .seconds(5)) async throws -> NIOTLSConnection {
        let certificate = try NIOSSLCertificate(bytes: Array(identity.certificateDER), format: .der)
        let key = try NIOSSLPrivateKey(bytes: Array(identity.privateKey.pemRepresentation.utf8), format: .pem)
        var tls = TLSConfiguration.makeClientConfiguration()
        tls.certificateChain = [.certificate(certificate)]
        tls.privateKey = .privateKey(key)
        tls.minimumTLSVersion = .tlsv13
        tls.maximumTLSVersion = .tlsv13
        // Self-signed host: the callback below checks the pin instead of a chain or a host name.
        tls.certificateVerification = .noHostnameVerification
        let context = try NIOSSLContext(configuration: tls)

        let bridge = NIOTLSConnection.InboundBridge()
        let group = MultiThreadedEventLoopGroup.singleton
        let handshake = group.next().makePromise(of: Void.self)
        let channel = try await ClientBootstrap(group: group)
            .connectTimeout(.seconds(Int64(timeout.components.seconds)))
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let ssl = try NIOSSLClientHandler(context: context, serverHostname: nil) { certificates, promise in
                        guard let leaf = certificates.first, let der = try? leaf.toDERBytes(),
                              SPKIPin.of(certificateDER: der) == hostPin else {
                            promise.succeed(.failed)
                            return
                        }
                        promise.succeed(.certificateVerified)
                    }
                    try channel.pipeline.syncOperations.addHandler(ssl)
                    try channel.pipeline.syncOperations.addHandler(HandshakeWaiter(promise: handshake))
                    try channel.pipeline.syncOperations.addHandler(bridge)
                }
            }
            .connect(host: host, port: Int(port))
            .get()
        let timer = channel.eventLoop.scheduleTask(in: .seconds(Int64(timeout.components.seconds))) {
            handshake.fail(Refused(description: "handshake timed out"))
        }
        do {
            try await handshake.futureResult.get()
            timer.cancel()
        } catch {
            timer.cancel()
            try? await channel.close()
            // Same error type as the Network.framework client, so the tests assert one contract.
            throw TLSTransportError.handshake("\(error)")
        }
        return NIOTLSConnection(channel: channel, bridge: bridge, peerPin: hostPin, admission: .pinned)
    }

    /// Settles `promise` once: success on a completed handshake, failure if it errors or the peer closes first.
    private final class HandshakeWaiter: ChannelInboundHandler, @unchecked Sendable {
        // `@unchecked`: touched on the channel's event loop only.
        typealias InboundIn = ByteBuffer
        typealias InboundOut = ByteBuffer
        private let promise: EventLoopPromise<Void>
        private var settled = false

        init(promise: EventLoopPromise<Void>) {
            self.promise = promise
        }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            if case TLSUserEvent.handshakeCompleted = event, !settled {
                settled = true
                promise.succeed(())
            }
            context.fireUserInboundEventTriggered(event)
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            if !settled {
                settled = true
                promise.fail(error)
            }
            context.fireErrorCaught(error)
        }

        func channelInactive(context: ChannelHandlerContext) {
            if !settled {
                settled = true
                promise.fail(Refused(description: "closed during the handshake"))
            }
            context.fireChannelInactive()
        }
    }
}
