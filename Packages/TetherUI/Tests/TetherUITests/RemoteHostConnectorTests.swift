import Foundation
import Synchronization
import Testing
import TetherClient
import TetherCore
import TetherTransport
@testable import TetherUI

/// A mutual-TLS host that counts handshakes and answers `Hello` with `Welcome` (or stays silent).
private final class MiniHost: Sendable {
    let identity: TLSIdentity
    let listener: TLSListener
    let port: UInt16
    private final class Log: Sendable {
        let accepted = Mutex(0)
        let held = Mutex<[TLSConnection]>([])
    }

    private let log = Log()
    private let serving: Task<Void, Never>

    init(device: TLSIdentity, answers: Bool) async throws {
        identity = try TLSIdentity.generate(commonName: "mini-host")
        listener = try TLSListener(identity: identity, peers: PinnedPeers([device.spkiHash]),
                                   configuration: .init(port: 0, loopbackOnly: true, advertise: false))
        port = try await listener.start()
        let connections = listener.connections
        let hostID = identity.id
        let log = log
        serving = Task {
            for await connection in connections {
                log.accepted.withLock { $0 += 1 }
                log.held.withLock { $0.append(connection) }
                guard answers else { continue }
                Task {
                    var decoder = FrameDecoder()
                    while let data = await connection.read() {
                        decoder.append(data)
                        guard case .hello? = try? decoder.next() else { continue }
                        let welcome = TSPMessage.welcome(Welcome(proto: 1, hostID: hostID, hostVersion: "1",
                                                                 sessions: [], evSeq: 0))
                        try? await connection.write(welcome.encodedFrame())
                    }
                }
            }
        }
    }

    var handshakes: Int { log.accepted.withLock { $0 } }

    func stop() {
        serving.cancel()
        listener.stop()
        log.held.withLock { $0.forEach { $0.close() } }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct RemoteHostConnectorTests {
    let device: TLSIdentity

    init() throws {
        device = try TLSIdentity.generate(commonName: "connector-device")
    }

    fileprivate func connector(for host: MiniHost) throws -> (RemoteHostConnector, PairedHost) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "tether-connector-\(UUID().uuidString)")
        let store = PairedHostStore(secrets: InMemorySecretStore(), directory: directory)
        let paired = PairedHost(hostID: host.identity.id, name: "Mac", addresses: ["127.0.0.1"], port: host.port,
                                pairedAt: 0)
        try store.save(paired, pin: host.identity.spkiHash)
        return (RemoteHostConnector(identity: device, pins: store, appVersion: "1"), paired)
    }

    /// Review HIGH 2: two foreground passes at once (Face ID sheet, pairing) used to dial twice and orphan one link.
    @Test func concurrentConnectsShareOneDial() async throws {
        let host = try await MiniHost(device: device, answers: true)
        defer { host.stop() }
        let (connector, paired) = try connector(for: host)
        async let first = connector.connect(paired)
        async let second = connector.connect(paired)
        let outcomes = await [first, second]
        #expect(outcomes == [.connected(sessions: 0), .connected(sessions: 0)])
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.handshakes == 1, "one connection per host (AD-5)")
    }

    /// The same `HostConnection` is redialled, so the next `Hello` resumes (TSP §8).
    @Test func aRedialReusesTheHostsConnection() async throws {
        let host = try await MiniHost(device: device, answers: true)
        defer { host.stop() }
        let (connector, paired) = try connector(for: host)
        #expect(await connector.connect(paired) == .connected(sessions: 0))
        let first = try #require(await connector.liveConnection(paired.hostID))
        await connector.disconnect(paired.hostID)
        #expect(await connector.liveConnection(paired.hostID) == nil)
        #expect(await connector.connect(paired) == .connected(sessions: 0))
        let second = try #require(await connector.liveConnection(paired.hostID))
        #expect(first === second)
    }

    /// Review MED: a dial that completes after the app went to the background is closed, not kept (AD-5).
    @Test func aDialInFlightWhenBackgroundedIsDiscarded() async throws {
        let host = try await MiniHost(device: device, answers: false)
        defer { host.stop() }
        let (connector, paired) = try connector(for: host)
        let dial = Task { await connector.connect(paired) }
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        await connector.disconnectAll()
        #expect(await dial.value == .offline)
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(await connector.liveConnection(paired.hostID) == nil)
    }
}
