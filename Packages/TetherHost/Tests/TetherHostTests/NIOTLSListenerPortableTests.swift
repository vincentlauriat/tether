import Foundation
import Testing
import TetherCore
@testable import TetherHost
import TetherTransport

/// The Linux host's listener against the NIO test client: runs on every platform, so the production listener of a
/// Linux host is covered on Linux itself (the Network.framework interop is `NIOTLSListenerTests`, Apple-only).
@Suite(.serialized) struct NIOTLSListenerPortableTests {
    let host: TLSIdentity
    let device: TLSIdentity

    init() throws {
        host = try TLSIdentity.generate(commonName: "host")
        device = try TLSIdentity.generate(commonName: "device")
    }

    private func listener(peers: PinnedPeers, pairingOpen: @escaping @Sendable () -> Bool = { false })
        throws -> NIOTLSListener {
        try NIOTLSListener(identity: host, peers: peers, pairingOpen: pairingOpen,
                           configuration: .init(port: 0, loopbackOnly: true, advertise: false,
                                                handshakeTimeout: .seconds(5)))
    }

    private func accepted(_ listener: NIOTLSListener, timeout: Duration = .seconds(3)) async -> NIOTLSConnection? {
        await withTaskGroup(of: NIOTLSConnection?.self) { group in
            group.addTask {
                var iterator = listener.connections.makeAsyncIterator()
                return await iterator.next()
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    @Test func aPinnedDeviceIsAdmittedAndBytesFlowBothWays() async throws {
        let listener = try listener(peers: PinnedPeers([device.spkiHash]))
        defer { listener.stop() }
        let port = try await listener.start()
        let client = try await NIOTestTLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                        hostPin: host.spkiHash)
        defer { client.close() }
        let server = try #require(await accepted(listener))
        defer { server.close() }
        #expect(server.admission == .pinned)
        #expect(server.peerPin == device.spkiHash)

        try await client.write(Data("hello host".utf8))
        #expect(await server.read() == Data("hello host".utf8))
        try await server.write(Data("hello device".utf8))
        #expect(await client.read() == Data("hello device".utf8))
    }

    @Test func anUnknownDeviceIsRefusedWithoutAPairingCode() async throws {
        let listener = try listener(peers: PinnedPeers([]))
        defer { listener.stop() }
        let port = try await listener.start()
        let client = try? await NIOTestTLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                         hostPin: host.spkiHash)
        // TLS 1.3: the client may finish before the host refuses; nothing it sends is ever served.
        if let client {
            try? await client.write(Data("let me in".utf8))
            #expect(await client.read() == nil, "the host closes an unknown device")
        }
        #expect(await accepted(listener, timeout: .milliseconds(500)) == nil)
    }

    @Test func anUnknownDeviceIsAdmittedForPairingWhileACodeIsLive() async throws {
        let listener = try listener(peers: PinnedPeers([]), pairingOpen: { true })
        defer { listener.stop() }
        let port = try await listener.start()
        let client = try await NIOTestTLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                        hostPin: host.spkiHash)
        defer { client.close() }
        let server = try #require(await accepted(listener))
        defer { server.close() }
        #expect(server.admission == .pairing)
    }

    @Test func theClientRefusesAHostWhosePinItDoesNotExpect() async throws {
        let listener = try listener(peers: PinnedPeers([device.spkiHash]))
        defer { listener.stop() }
        let port = try await listener.start()
        let stranger = try TLSIdentity.generate(commonName: "stranger")
        await #expect(throws: (any Error).self) {
            _ = try await NIOTestTLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                   hostPin: stranger.spkiHash)
        }
        #expect(await accepted(listener, timeout: .milliseconds(500)) == nil)
    }
}
