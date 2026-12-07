#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Network
import Testing
import TetherClient
import TetherCore
import TetherTransport

/// A loopback TCP port that accepts and never speaks TLS: an address that answers nothing (no off-machine traffic).
/// `closedAt` records when the dialler gave up on the accepted connection (EOF).
final class SilentListener: @unchecked Sendable {
    let fd: Int32
    let port: UInt16
    private let lock = NSLock()
    private var closed: Date?

    init() throws {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(socketFD, 4) == 0 else { throw POSIXError(.EADDRINUSE) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFD, $0, &length) }
        }
        fd = socketFD
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [weak self] in
            let client = accept(socketFD, nil, nil)
            guard client >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while read(client, &buffer, buffer.count) > 0 {}
            self?.markClosed()
            close(client)
        }
    }

    private func markClosed() {
        lock.withLock { closed = Date() }
    }

    var closedAt: Date? { lock.withLock { closed } }

    func stop() { close(fd) }
}

@Suite(.serialized) struct AddressRaceTests {
    @Test(.timeLimit(.minutes(1)))
    func theLiveAddressWinsAndTheSilentAttemptIsCancelledAtOnce() async throws {
        let host = try TLSIdentity.generate(commonName: "race-host")
        let device = try TLSIdentity.generate(commonName: "race-device")
        let listener = try TLSListener(identity: host, peers: PinnedPeers(), pairingOpen: { true },
                                       configuration: .init(port: 0, loopbackOnly: true, advertise: false))
        let livePort = try await listener.start()
        defer { listener.stop() }
        let silent = try SilentListener()
        defer { silent.stop() }

        let endpoints: [NWEndpoint] = [
            .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: silent.port)!),
            .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: livePort)!),
        ]
        let start = Date()
        let connection = try await AddressRace.connect(endpoints: endpoints, identity: device, hostPin: host.spkiHash,
                                                       stagger: .milliseconds(250), timeout: .seconds(10))
        defer { connection.close() }
        let won = Date().timeIntervalSince(start)
        #expect(won >= 0.2 && won < 2, "the second address starts 250 ms later and wins (\(won) s)")
        #expect(connection.peerPin == host.spkiHash)

        // The silent attempt was cancelled when the race was decided, not left to its 10 s timeout.
        for _ in 0..<40 where silent.closedAt == nil { try await Task.sleep(for: .milliseconds(50)) }
        let closed = try #require(silent.closedAt, "the losing attempt is still open")
        #expect(closed.timeIntervalSince(start) < 3)
    }

    @Test func aWrongPinNeverWins() async throws {
        let host = try TLSIdentity.generate(commonName: "race-host")
        let device = try TLSIdentity.generate(commonName: "race-device")
        let listener = try TLSListener(identity: host, peers: PinnedPeers(), pairingOpen: { true },
                                       configuration: .init(port: 0, loopbackOnly: true, advertise: false))
        let port = try await listener.start()
        defer { listener.stop() }
        await #expect(throws: TLSTransportError.self) {
            _ = try await AddressRace.connect(addresses: ["127.0.0.1"], port: port, identity: device,
                                              hostPin: Data(repeating: 7, count: 32), timeout: .seconds(5))
        }
    }
}

@Suite struct HostDiscoveryTests {
    @Test func onlyServicesNamingAPairedHostAreKept() {
        let paired = NWEndpoint.service(name: "Studio", type: "_tether._tcp", domain: "local.", interface: nil)
        let stranger = NWEndpoint.service(name: "Neighbour", type: "_tether._tcp", domain: "local.", interface: nil)
        let anonymous = NWEndpoint.service(name: "Old", type: "_tether._tcp", domain: "local.", interface: nil)
        let second = NWEndpoint.service(name: "Studio (2)", type: "_tether._tcp", domain: "local.", interface: nil)
        let found = HostDiscovery.pairedServices([
            (endpoint: stranger, txt: ["id": "someoneelse"]),
            (endpoint: anonymous, txt: [:]),
            (endpoint: paired, txt: ["id": "h1"]),
            (endpoint: second, txt: ["id": "h1"]),
            (endpoint: paired, txt: ["id": "h1"]),
        ], paired: ["h1", "h2"])
        #expect(found == ["h1": [paired, second]], "every service of a paired host is dialled, once each")
    }
}
