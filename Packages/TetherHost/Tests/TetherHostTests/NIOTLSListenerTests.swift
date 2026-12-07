#if canImport(Network)
import Foundation
import Testing
import TetherCore
@testable import TetherHost
import TetherTransport

/// The Linux host's NIO listener against the real iOS/macOS client (Network.framework `TLSClient`): the interop the
/// iPhone depends on when it dials a Linux host (E05).
@Suite(.serialized) struct NIOTLSListenerTests {
    let host: TLSIdentity
    let device: TLSIdentity

    init() throws {
        host = try TLSIdentity.generate(commonName: "host")
        device = try TLSIdentity.generate(commonName: "device")
    }

    private func listener(peers: PinnedPeers, pairingOpen: @escaping @Sendable () -> Bool = { false },
                          timeout: Duration = .seconds(10)) throws -> NIOTLSListener {
        try NIOTLSListener(identity: host, peers: peers, pairingOpen: pairingOpen,
                           configuration: .init(port: 0, loopbackOnly: true, advertise: false,
                                                handshakeTimeout: timeout))
    }

    /// The next connection the listener yields, or `nil` within `timeout`.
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

    /// What one bounded read saw.
    enum ReadOutcome: Equatable {
        case bytes(Data)
        case ended
        case timedOut
    }

    /// One `read()` of `stream`, given up after `timeout`: the stream is then closed so the read returns, and a test
    /// fails instead of hanging.
    private func read(_ stream: any TSPByteStream, within timeout: Duration = .seconds(3)) async -> ReadOutcome {
        await withTaskGroup(of: ReadOutcome?.self) { group in
            group.addTask { (await stream.read()).map(ReadOutcome.bytes) ?? .ended }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return nil
                }
                stream.close()
                return .timedOut
            }
            var outcomes: [ReadOutcome] = []
            for await outcome in group {
                if let outcome {
                    outcomes.append(outcome)
                    group.cancelAll()
                }
            }
            return outcomes.contains(.timedOut) ? .timedOut : outcomes.first ?? .ended
        }
    }

    @Test func aPinnedDeviceIsAdmittedAndBytesFlowBothWays() async throws {
        let listener = try listener(peers: PinnedPeers([device.spkiHash]))
        defer { listener.stop() }
        let port = try await listener.start()
        let client = try await TLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                 hostPin: host.spkiHash)
        defer { client.close() }
        let server = try #require(await accepted(listener))
        defer { server.close() }
        #expect(server.admission == .pinned)
        // The pin NIO computes from the presented certificate is the one the device's id derives from.
        #expect(server.peerPin == device.spkiHash)
        #expect(server.peerID == device.id)

        try await client.write(Data("hello host".utf8))
        #expect(await read(server) == .bytes(Data("hello host".utf8)))
        try await server.write(Data("hello device".utf8))
        #expect(await read(client) == .bytes(Data("hello device".utf8)))
    }

    @Test func aLargeTransferArrivesWhole() async throws {
        let listener = try listener(peers: PinnedPeers([device.spkiHash]))
        defer { listener.stop() }
        let port = try await listener.start()
        let client = try await TLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                 hostPin: host.spkiHash)
        defer { client.close() }
        let server = try #require(await accepted(listener))
        defer { server.close() }
        // Past the bridge's high-water mark, so reading pauses and resumes at least once.
        let payload = Data((0 ..< 6 * 1024 * 1024).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        async let sent: Void = client.write(payload)
        var received = Data()
        while received.count < payload.count, case .bytes(let chunk) = await read(server) {
            received.append(chunk)
        }
        try await sent
        #expect(received == payload)
    }

    @Test func anUnknownDeviceNeverGetsInWithoutAPairingCode() async throws {
        let listener = try listener(peers: PinnedPeers())
        defer { listener.stop() }
        let port = try await listener.start()
        // TLS 1.3: the client is ready before the host checks its certificate (pitfall 1); the refusal shows as the
        // end of the stream, never a byte.
        if let client = try? await TLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                     hostPin: host.spkiHash) {
            #expect(await read(client) == .ended)
            client.close()
        }
        #expect(await accepted(listener, timeout: .milliseconds(500)) == nil)
        #expect(listener.rejectedCount >= 1)
    }

    @Test func anUnknownDeviceIsAdmittedForPairingWhileACodeIsLive() async throws {
        let listener = try listener(peers: PinnedPeers(), pairingOpen: { true })
        defer { listener.stop() }
        let port = try await listener.start()
        let client = try await TLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                 hostPin: host.spkiHash)
        defer { client.close() }
        let server = try #require(await accepted(listener))
        defer { server.close() }
        #expect(server.admission == .pairing)
        #expect(server.peerPin == device.spkiHash)
    }

    @Test func theClientRefusesAHostWhosePinItDoesNotExpect() async throws {
        let listener = try listener(peers: PinnedPeers([device.spkiHash]))
        defer { listener.stop() }
        let port = try await listener.start()
        let other = try TLSIdentity.generate(commonName: "other")
        await #expect(throws: TLSTransportError.self) {
            _ = try await TLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                            hostPin: other.spkiHash, timeout: .seconds(3))
        }
        #expect(await accepted(listener, timeout: .milliseconds(500)) == nil)
    }

    @Test func aRevocationAfterTheHandshakeEndsTheStream() async throws {
        let peers = PinnedPeers([device.spkiHash])
        let listener = try listener(peers: peers)
        defer { listener.stop() }
        let port = try await listener.start()
        let client = try await TLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                 hostPin: host.spkiHash)
        defer { client.close() }
        let server = try #require(await accepted(listener))
        peers.remove(device.spkiHash)
        // The host closes a revoked device's connections (TSPServer.revokeDevice); here, the next handshake fails.
        server.close()
        #expect(await read(client) == .ended)
        if let again = try? await TLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                    hostPin: host.spkiHash, timeout: .seconds(3)) {
            #expect(await read(again) == .ended)
            again.close()
        }
        #expect(await accepted(listener, timeout: .milliseconds(500)) == nil)
    }

    @Test func aSilentPeerIsDroppedAtTheHandshakeTimeout() async throws {
        let listener = try listener(peers: PinnedPeers([device.spkiHash]), timeout: .milliseconds(300))
        defer { listener.stop() }
        let port = try await listener.start()
        // A raw TCP connection that never speaks TLS.
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(connected == 0)
        try await Task.sleep(for: .milliseconds(800))
        #expect(listener.rejectedCount == 1)
    }
}
#endif
