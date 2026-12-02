import Foundation
import Network
import Testing
import TetherCore
import TetherTransport
@testable import TetherClient

/// The review of 00e2f1c..81075b2 (story 2.3, step 0): a closed link is not a revocation, every wait has a deadline,
/// and a cancelled caller ends its race.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ConnectionHardeningTests {
    let host: TLSIdentity
    let device: TLSIdentity

    init() throws {
        host = try TLSIdentity.generate(commonName: "hardening-host")
        device = try TLSIdentity.generate(commonName: "hardening-device")
    }

    func pairedHost(port: UInt16) -> PairedHost {
        PairedHost(hostID: host.id, name: "Mac", addresses: ["127.0.0.1"], port: port, pairedAt: 0)
    }

    func listener(pinning pins: [Data]) async throws -> (TLSListener, UInt16) {
        let listener = try TLSListener(identity: host, peers: PinnedPeers(pins),
                                       configuration: .init(port: 0, loopbackOnly: true, advertise: false))
        return (listener, try await listener.start())
    }

    @Test func aHostThatNoLongerPinsTheDeviceRefusesIt() async throws {
        let (listener, port) = try await listener(pinning: [])
        defer { listener.stop() }
        let connection = HostConnection(deviceID: device.id)
        await #expect(throws: HostConnectionError.refusedByHost) {
            try await connection.connect(to: pairedHost(port: port), pin: host.spkiHash, identity: device)
        }
    }

    /// Mac asleep, tetherd restarting, Wi-Fi to cellular: the link closes before `Welcome`, the host is not revoked.
    @Test func aConnectionClosedBeforeWelcomeIsNotARevocation() async throws {
        let (listener, port) = try await listener(pinning: [device.spkiHash])
        defer { listener.stop() }
        let closer = Task {
            for await accepted in listener.connections {
                accepted.close()
            }
        }
        defer { closer.cancel() }
        let connection = HostConnection(deviceID: device.id)
        await #expect(throws: HostConnectionError.connectionClosed) {
            try await connection.connect(to: pairedHost(port: port), pin: host.spkiHash, identity: device)
        }
    }

    @Test func aHostThatNeverAnswersHelloTimesOut() async throws {
        let (listener, port) = try await listener(pinning: [device.spkiHash])
        defer { listener.stop() }
        let held = Task { () -> [TLSConnection] in
            var kept: [TLSConnection] = []
            for await accepted in listener.connections { kept.append(accepted) }
            return kept
        }
        defer { held.cancel() }
        let connection = HostConnection(deviceID: device.id,
                                        liveness: .init(ping: .seconds(10), dead: .seconds(25),
                                                        handshake: .milliseconds(400)))
        let start = ContinuousClock.now
        await #expect(throws: HostConnectionError.timedOut) {
            try await connection.connect(to: pairedHost(port: port), pin: host.spkiHash, identity: device)
        }
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(await !connection.isConnected)
    }

    @Test func aCancelledCallerEndsItsRaceAtOnce() async throws {
        let silent = try SilentListener()
        defer { silent.stop() }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: silent.port)!)
        let device = device, host = host
        let race = Task {
            try await AddressRace.connect(endpoints: [endpoint], identity: device, hostPin: host.spkiHash,
                                          timeout: .seconds(20))
        }
        try await Task.sleep(for: .milliseconds(300))
        let start = Date()
        race.cancel()
        await #expect(throws: TLSTransportError.self) { _ = try await race.value }
        #expect(Date().timeIntervalSince(start) < 1, "the race ends when its caller is cancelled")
        for _ in 0..<40 where silent.closedAt == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(silent.closedAt != nil, "the attempt's socket was closed")
    }

    /// AD-5: a host that goes silent (half-open TCP after a network change, a Mac asleep) is dropped after `dead`.
    @Test func aSilentHostIsDroppedAndPingedMeanwhile() async throws {
        let fake = try FakeHost()
        defer { fake.stop() }
        let client = HostConnection(liveness: .init(ping: .milliseconds(150), dead: .milliseconds(600)))
        let events = client.events
        async let connected = client.connect(socketPath: fake.path)
        try await fake.accept()
        _ = try await fake.receive()
        try await fake.send(fake.welcome())
        _ = try await connected
        guard case .ping = try await fake.receive() else {
            Issue.record("the client did not ping")
            return
        }
        _ = try await next(events, timeout: .seconds(3)) { if case .disconnected = $0 { true } else { nil } }
        #expect(await !client.isConnected)
    }

    @Test func addressKindsFollowTailscaleRanges() {
        #expect(AddressKind(host: "100.101.102.103") == .tailscale)
        #expect(AddressKind(host: "100.128.0.1") == .lan, "outside 100.64/10")
        #expect(AddressKind(host: "192.168.1.20") == .lan)
        #expect(AddressKind(host: "127.0.0.1") == .loopback)
        #expect(AddressKind(host: "fd7a:115c:a1e0::1") == .tailscale)
        #expect(AddressKind(host: "studio.tail1234.ts.net") == .tailscale)
        #expect(AddressKind(host: "studio.local") == .lan)
    }
}
