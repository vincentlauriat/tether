import Foundation
import Synchronization
import Testing
import TetherClient
import TetherCore
import TetherTransport
@testable import TetherUI

/// A mutual-TLS host that answers every `Hello` with a `Welcome` listing `sessions`.
private final class WelcomingHost: Sendable {
    let identity: TLSIdentity
    let listener: TLSListener
    let port: UInt16
    private final class Held: Sendable { let connections = Mutex<[TLSConnection]>([]) }
    private let held = Held()
    private let serving: Task<Void, Never>

    init(device: TLSIdentity, sessions: [SessionInfo]) async throws {
        identity = try TLSIdentity.generate(commonName: "welcoming-host")
        listener = try TLSListener(identity: identity, peers: PinnedPeers([device.spkiHash]),
                                   configuration: .init(port: 0, loopbackOnly: true, advertise: false))
        port = try await listener.start()
        let connections = listener.connections
        let hostID = identity.id
        let held = held
        serving = Task {
            for await connection in connections {
                held.connections.withLock { $0.append(connection) }
                Task {
                    var decoder = FrameDecoder()
                    while let data = await connection.read() {
                        decoder.append(data)
                        guard case .hello? = try? decoder.next() else { continue }
                        let welcome = TSPMessage.welcome(Welcome(proto: 1, hostID: hostID, hostVersion: "1",
                                                                 sessions: sessions, evSeq: 0))
                        try? await connection.write(welcome.encodedFrame())
                    }
                }
            }
        }
    }

    func stop() {
        serving.cancel()
        listener.stop()
        held.connections.withLock { $0.forEach { $0.close() } }
    }
}

/// Tether Remote's path from a pasted link to a live host (epic-remote-mac-client story 1): the app is already in
/// the foreground with no host, a pairing stores one, and `hostPaired()` must leave it dialled, live and listing its
/// sessions in the sidebar — through the real `RemoteHostConnector` and a real TLS host.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)))
struct RemotePairingFlowTests {
    @Test func aHostPairedWhileInTheForegroundGoesLiveWithItsSessions() async throws {
        let device = try TLSIdentity.generate(commonName: "remote-device")
        let session = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0,
                                  createdAt: 1, name: "build", cwd: "/home/vincent/tether")
        let host = try await WelcomingHost(device: device, sessions: [session])
        defer { host.stop() }
        let directory = FileManager.default.temporaryDirectory.appending(path: "remote-flow-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PairedHostStore(secrets: InMemorySecretStore(), directory: directory)
        let hosts = PairedHostsModel(directory: store,
                                     connector: RemoteHostConnector(identity: device, pins: store, appVersion: "1"))

        // Launch with an empty store: the app is in the foreground, nothing to dial.
        hosts.reload()
        hosts.enterForeground()
        #expect(hosts.isEmpty)

        // What `DevicePairing` stores on success, then "Continue".
        let paired = PairedHost(hostID: host.identity.id, name: "azuredev", addresses: ["127.0.0.1"],
                                port: host.port, pairedAt: 1)
        try store.save(paired, pin: host.identity.spkiHash)
        await hosts.hostPaired()

        let link = try #require(hosts.link(paired.hostID))
        for _ in 0..<100 where !(link.isLive && !link.sessions.isEmpty) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(link.isLive, "the paired host is dialled and its Welcome received")
        let group = try #require(HostSidebar.groups(rows: hosts.rows, links: hosts.links).first)
        #expect(group.dot == .connected)
        #expect(group.tabs.map(\.title) == ["build"])
        #expect(group.tabs.first?.folder == "/home/vincent/tether")
    }
}
