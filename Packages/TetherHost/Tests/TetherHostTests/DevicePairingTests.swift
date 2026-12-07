#if canImport(Network)
import Foundation
import Testing
#if canImport(TetherClient)
import TetherClient
#endif
import TetherCore
import TetherTransport
@testable import TetherHost

/// The device half of pairing (E02 story 2.1) against the real host half (`PairingStore`, story 1.9): TetherClient's
/// `DevicePairing` and remote `HostConnection` drive a loopback host with pairing.
@Suite(.serialized) struct DevicePairingTests {
    let host: TLSIdentity
    let otherHost: TLSIdentity

    init() throws {
        host = try TLSIdentity.loadOrCreate(store: InMemoryKeyStore(), account: "host", commonName: "tether-host")
        otherHost = try TLSIdentity.generate(commonName: "tether-other-host")
    }

    /// A fresh device: its own identity and stores (in memory and a temp directory).
    struct Device {
        let identity: TLSIdentity
        let secrets: InMemorySecretStore
        let store: PairedHostStore
        let directory: URL

        init() throws {
            secrets = InMemorySecretStore()
            identity = try DeviceIdentity.loadOrCreate(store: secrets)
            directory = FileManager.default.temporaryDirectory.appending(path: "tether-device-\(UUID().uuidString)")
            store = PairedHostStore(secrets: secrets, directory: directory)
        }

        func pairing(now: @escaping @Sendable () -> Date) -> DevicePairing {
            DevicePairing(identity: identity, store: store, deviceName: "Test iPhone", now: now,
                          stagger: .milliseconds(50), timeout: .seconds(5))
        }

        /// Nothing stored: no host pin (the identity key is the only secret) and no cache file.
        func expectNothingStored() throws {
            #expect(secrets.accounts() == [DeviceIdentity.account])
            #expect(try store.hosts().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: store.cacheURL.path(percentEncoded: false)))
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func issue(_ local: RawClient) async throws -> String {
        local.send(.hostPairingIssue(HostRequest(requestID: WireID.makeV7())))
        let answers = try await local.receive { if case .hostPairingIssued = $0 { true } else { false } }
        guard case .hostPairingIssued(let issued) = answers.last else { throw TimedOut(description: "no QR") }
        return issued.uri
    }

    func devices(_ local: RawClient) async throws -> [PairedDeviceInfo] {
        local.send(.hostDeviceList(HostRequest(requestID: WireID.makeV7())))
        let answers = try await local.receive { if case .hostDevices = $0 { true } else { false } }
        guard case .hostDevices(let devices) = answers.last else { throw TimedOut(description: "no host.devices") }
        return devices.devices
    }

    func revoke(_ local: RawClient, _ deviceID: String) async throws {
        local.send(.hostDeviceRevoke(HostDeviceRevoke(requestID: WireID.makeV7(), deviceID: deviceID)))
        _ = try await local.receive { if case .hostOK = $0 { true } else { false } }
    }

    /// `uri` with some query parameters replaced (the QR is plain text; only the proof is bound to the code).
    func rewrite(_ uri: String, _ replacements: [String: String]) throws -> String {
        var components = try #require(URLComponents(string: uri))
        components.queryItems = components.queryItems?.map { item in
            replacements[item.name].map { URLQueryItem(name: item.name, value: $0) } ?? item
        }
        return try #require(components.string)
    }

    // MARK: - AC3: a scan pairs the device

    @Test func aGoodCodePairsStoresThePinAndTheDeviceReconnectsAsPaired() async throws {
        let clock = TestClock()
        let device = try Device()
        defer { device.cleanUp() }
        try await withPairingServer(host: host, clock: clock) { _, _, _, port, local in
            let uri = try await issue(local)
            let paired = try await device.pairing(now: { clock.now }).pair(uri: uri)

            #expect(paired.hostID == host.id)
            #expect(paired.name == "Test Mac", "named by the QR, not \"Mac\" for every host")
            #expect(paired.addresses == ["127.0.0.1"])
            #expect(paired.port == port)
            #expect(try device.store.hosts() == [paired])
            #expect(try device.store.pin(for: host.id) == host.spkiHash)
            #expect(try await devices(local).map(\.deviceID) == [device.identity.id], "listed in Settings → Devices")
            #expect(try await devices(local).first?.name == "Test iPhone")

            // AC5: relaunch: mutual TLS with the stored identity, Hello with its own device_id, Welcome from the pin.
            let connection = HostConnection(deviceID: "ignored-for-remote")
            let welcome = try await connection.connect(to: paired, pin: host.spkiHash, identity: device.identity,
                                                       stagger: .milliseconds(50), timeout: .seconds(5))
            #expect(welcome.hostID == host.id)
            await connection.disconnect()

            // AC10: neither the code nor the private key is in the cache.
            let invitation = try PairingInvitation(uri: uri)
            let cache = try Data(contentsOf: device.store.cacheURL)
            let key = device.identity.privateKey
            for secret in [invitation.otp, Data(Base64URL.encode(invitation.otp).utf8), key.rawRepresentation,
                           key.x963Representation, Data(key.rawRepresentation.base64EncodedString().utf8),
                           Data(uri.utf8)] {
                #expect(cache.range(of: secret) == nil)
            }
        }
    }

    // MARK: - AC4: failures change nothing

    @Test func anExpiredCodeIsRefusedLocallyAndByTheHost() async throws {
        let clock = TestClock()
        let device = try Device()
        defer { device.cleanUp() }
        try await withPairingServer(host: host, clock: clock) { _, _, _, _, local in
            let uri = try await issue(local)
            clock.advance(301)
            // The device's own clock already says expired: no connection at all.
            await #expect(throws: PairingFailure.expired) {
                try await device.pairing(now: { clock.now }).pair(uri: uri)
            }
            // A device clock behind the host's: the host no longer admits unknown certificates (its window closed
            // with the code), so the handshake is refused: no live code.
            let early = clock.now.addingTimeInterval(-3600)
            await #expect(throws: PairingFailure.noLiveCode) {
                try await device.pairing(now: { early }).pair(uri: uri)
            }
            try device.expectNothingStored()
            #expect(try await devices(local).isEmpty)
        }
    }

    @Test func aReusedCodeIsRefusedAndTheSecondDeviceStoresNothing() async throws {
        let clock = TestClock()
        let first = try Device()
        let second = try Device()
        defer { first.cleanUp(); second.cleanUp() }
        try await withPairingServer(host: host, clock: clock) { _, _, _, _, local in
            let uri = try await issue(local)
            _ = try await first.pairing(now: { clock.now }).pair(uri: uri)
            // The consumed code closed the host's pairing window: the second certificate is refused in the
            // handshake, before any proof is sent.
            await #expect(throws: PairingFailure.noLiveCode) {
                try await second.pairing(now: { clock.now }).pair(uri: uri)
            }
            try second.expectNothingStored()
            #expect(try await devices(local).map(\.deviceID) == [first.identity.id])
        }
    }

    @Test func aWrongCodeIsRefusedByTheHost() async throws {
        let clock = TestClock()
        let device = try Device()
        defer { device.cleanUp() }
        try await withPairingServer(host: host, clock: clock) { _, _, _, _, local in
            let uri = try rewrite(try await issue(local), ["otp": Base64URL.encode(PairingProof.randomBytes())])
            await #expect(throws: PairingFailure.refused) {
                try await device.pairing(now: { clock.now }).pair(uri: uri)
            }
            try device.expectNothingStored()
            #expect(try await devices(local).isEmpty)
        }
    }

    @Test func somethingElseThanAPairingCodeIsRefusedWithoutDialling() async throws {
        let device = try Device()
        defer { device.cleanUp() }
        for text in ["https://example.com", "tether://pair?v=1", "hello", ""] {
            await #expect(throws: PairingFailure.notPairingCode) {
                try await device.pairing(now: { Date() }).pair(uri: text)
            }
        }
        try device.expectNothingStored()
    }

    /// Risk-high extra check: a QR whose SPKI is not the certificate of the host that answers never sends a proof.
    /// Proven by the code staying unused: the same code then pairs normally (a successful `PairComplete` would consume it).
    @Test func aHostWhoseCertificateDiffersFromTheQRNeverReceivesAProof() async throws {
        let clock = TestClock()
        let device = try Device()
        defer { device.cleanUp() }
        try await withPairingServer(host: host, clock: clock) { _, _, _, _, local in
            let uri = try await issue(local)
            let forged = try rewrite(uri, ["host": otherHost.id, "spki": Base64URL.encode(otherHost.spkiHash)])
            await #expect(throws: PairingFailure.unreachable) {
                try await device.pairing(now: { clock.now }).pair(uri: forged)
            }
            try device.expectNothingStored()
            #expect(try await devices(local).isEmpty)

            let paired = try await device.pairing(now: { clock.now }).pair(uri: uri)
            #expect(paired.hostID == host.id, "the code was never consumed by the forged attempt")
        }
    }

    // MARK: - AC8 and AC5 edge cases

    @Test func aRevokedDeviceIsRefusedByTheHostWithOrWithoutALiveCode() async throws {
        let clock = TestClock()
        let device = try Device()
        defer { device.cleanUp() }
        try await withPairingServer(host: host, clock: clock) { _, _, _, _, local in
            let paired = try await device.pairing(now: { clock.now }).pair(uri: try await issue(local))
            try await revoke(local, device.identity.id)

            let connection = HostConnection()
            await #expect(throws: HostConnectionError.refusedByHost) {
                try await connection.connect(to: paired, pin: host.spkiHash, identity: device.identity,
                                             stagger: .milliseconds(50), timeout: .seconds(5))
            }
            // A live code admits the unknown certificate; its Hello gets auth.unauthorized: still revoked.
            _ = try await issue(local)
            let again = HostConnection()
            await #expect(throws: HostConnectionError.refusedByHost) {
                try await again.connect(to: paired, pin: host.spkiHash, identity: device.identity,
                                        stagger: .milliseconds(50), timeout: .seconds(5))
            }
        }
    }

    @Test func aWelcomeFromAnotherHostIDIsRefusedAndAnUnreachableHostIsOffline() async throws {
        let clock = TestClock()
        let device = try Device()
        defer { device.cleanUp() }
        try await withPairingServer(host: host, clock: clock) { _, _, _, port, local in
            var paired = try await device.pairing(now: { clock.now }).pair(uri: try await issue(local))
            paired.hostID = otherHost.id
            let connection = HostConnection()
            await #expect(throws: HostConnectionError.wrongHost) {
                try await connection.connect(to: paired, pin: host.spkiHash, identity: device.identity,
                                             stagger: .milliseconds(50), timeout: .seconds(5))
            }
            #expect(await !connection.isConnected)

            // Nothing listens on port 1: offline, never revoked.
            var offline = paired
            offline.hostID = host.id
            offline.port = port == 1 ? 2 : 1
            await #expect(throws: HostConnectionError.unreachable) {
                try await HostConnection().connect(to: offline, pin: host.spkiHash, identity: device.identity,
                                                   stagger: .milliseconds(50), timeout: .seconds(2))
            }
        }
    }
}
#endif
