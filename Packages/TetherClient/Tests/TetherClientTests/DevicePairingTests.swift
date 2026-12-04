import Foundation
import Synchronization
import Testing
import TetherClient
import TetherCore
import TetherTransport

/// The device half of pairing against an in-process fake host built on `TLSListener` (TetherClient may not link
/// TetherHost; the real host is exercised in TetherHostTests/DevicePairingTests).
@Suite(.serialized) struct DevicePairingClientTests {
    /// A loopback mutual-TLS host that admits any certificate (a live pairing window), reads one `PairComplete`,
    /// checks the proof with `otp` and answers with `reply`.
    final class FakeHost: Sendable {
        let identity: TLSIdentity
        let listener: TLSListener
        let port: UInt16
        let otp = PairingProof.randomBytes()
        let received = Mutex<[PairComplete]>([])

        init(reply: @escaping @Sendable (PairComplete, Data, FakeHost) -> TSPMessage?) async throws {
            identity = try TLSIdentity.generate(commonName: "fake-host")
            listener = try TLSListener(identity: identity, peers: PinnedPeers(), pairingOpen: { true },
                                       configuration: .init(port: 0, loopbackOnly: true, advertise: false))
            port = try await listener.start()
            let listener = listener
            Task { [weak self] in
                for await connection in listener.connections {
                    guard let self else { return }
                    var decoder = FrameDecoder()
                    while let data = await connection.read() {
                        decoder.append(data)
                        guard case .pairComplete(let request)? = try? decoder.next() else { continue }
                        received.withLock { $0.append(request) }
                        if let answer = reply(request, connection.peerPin, self) {
                            try? await connection.write(try answer.encodedFrame())
                        }
                        break
                    }
                    connection.close()
                }
            }
        }

        var uri: String { uri(name: nil) }

        func uri(name: String?) -> String {
            PairingInvitation(hostID: identity.id, hostSPKI: identity.spkiHash, addresses: ["127.0.0.1"], port: port,
                              otp: otp, expiresAt: Int64(Date().timeIntervalSince1970) + 300, hostName: name).uri
        }

        func proofIsValid(_ request: PairComplete, devicePin: Data) -> Bool {
            PairingProof.isValid(request.proof.data, otp: otp, hostSPKI: identity.spkiHash, deviceSPKI: devicePin,
                                 nonce: request.nonce.data)
        }

        func stop() { listener.stop() }
    }

    static func refusal(_ message: String) -> TSPMessage {
        .error(ProtocolError(code: TetherError.pairingFailed.wireCode, message: message, fatal: true))
    }

    func makePairing() throws -> (DevicePairing, InMemorySecretStore, URL) {
        let secrets = InMemorySecretStore()
        let identity = try DeviceIdentity.loadOrCreate(store: secrets)
        let directory = FileManager.default.temporaryDirectory.appending(path: "tether-client-\(UUID().uuidString)")
        let pairing = DevicePairing(identity: identity, store: PairedHostStore(secrets: secrets, directory: directory),
                                    deviceName: "Test iPhone", stagger: .milliseconds(50), timeout: .seconds(5))
        return (pairing, secrets, directory)
    }

    @Test func aGoodProofIsAcceptedAndStored() async throws {
        let host = try await FakeHost { request, devicePin, host in
            guard host.proofIsValid(request, devicePin: devicePin) else { return Self.refusal("x") }
            return .pairAccepted(PairAccepted(hostID: host.identity.id, deviceID: PeerID.of(spkiHash: devicePin),
                                              pairedAt: 1_000))
        }
        defer { host.stop() }
        let (pairing, _, directory) = try makePairing()
        defer { try? FileManager.default.removeItem(at: directory) }
        let paired = try await pairing.pair(uri: host.uri)
        #expect(paired == PairedHost(hostID: host.identity.id, name: "Mac", addresses: ["127.0.0.1"],
                                     port: host.port, pairedAt: 1_000))
        #expect(host.received.withLock { $0.map(\.deviceName) } == ["Test iPhone"])
        #expect(try pairing.store.pin(for: host.identity.id) == host.identity.spkiHash)
    }

    @Test func theHostIsStoredUnderTheNameItsQRCarries() async throws {
        let host = try await FakeHost { _, devicePin, host in
            .pairAccepted(PairAccepted(hostID: host.identity.id, deviceID: PeerID.of(spkiHash: devicePin),
                                       pairedAt: 1_000))
        }
        defer { host.stop() }
        let (pairing, _, directory) = try makePairing()
        defer { try? FileManager.default.removeItem(at: directory) }
        let paired = try await pairing.pair(uri: host.uri(name: "Studio Mac"))
        #expect(paired.name == "Studio Mac")
        #expect(try pairing.store.hosts().map(\.name) == ["Studio Mac"])
        // A later Welcome renames it (the owner renamed his Mac).
        #expect(try pairing.store.rename(host.identity.id, to: "Office Mac"))
        #expect(try !pairing.store.rename(host.identity.id, to: "Office Mac"))
        #expect(try pairing.store.hosts().map(\.name) == ["Office Mac"])
    }

    /// `Welcome.host_addrs` refreshes the addresses stored at pairing: current ones first, earlier ones kept after.
    @Test func aWelcomeRefreshesTheStoredAddresses() async throws {
        let host = try await FakeHost { _, devicePin, host in
            .pairAccepted(PairAccepted(hostID: host.identity.id, deviceID: PeerID.of(spkiHash: devicePin),
                                       pairedAt: 1_000))
        }
        defer { host.stop() }
        let (pairing, _, directory) = try makePairing()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await pairing.pair(uri: host.uri(name: "Studio Mac"))
        let id = host.identity.id
        let stored = try #require(try pairing.store.hosts().first?.addresses)
        #expect(try pairing.store.refreshAddresses(id, current: ["2001:db8::a", "100.64.0.1", ""]))
        let refreshed = try #require(try pairing.store.hosts().first?.addresses)
        #expect(Array(refreshed.prefix(2)) == ["2001:db8::a", "100.64.0.1"])
        #expect(refreshed.dropFirst(2).elementsEqual(stored.filter { !["2001:db8::a", "100.64.0.1"].contains($0) }))
        #expect(try !pairing.store.refreshAddresses(id, current: ["2001:db8::a", "100.64.0.1"]))
        #expect(try !pairing.store.refreshAddresses(id, current: []))
        let many = (1 ... 20).map { "10.0.0.\($0)" }
        #expect(try pairing.store.refreshAddresses(id, current: many))
        #expect(try pairing.store.hosts().first?.addresses == Array(many.prefix(PairedHostStore.maxAddresses)))
    }

    @Test(arguments: [
        ("the pairing code expired", PairingFailure.expired),
        ("the pairing code was already used", .alreadyUsed),
        ("no pairing code is live", .noLiveCode),
        ("the pairing proof did not verify", .refused),
    ])
    func everyHostRefusalStoresNothing(message: String, failure: PairingFailure) async throws {
        let host = try await FakeHost { _, _, _ in Self.refusal(message) }
        defer { host.stop() }
        let (pairing, secrets, directory) = try makePairing()
        defer { try? FileManager.default.removeItem(at: directory) }
        await #expect(throws: failure) { try await pairing.pair(uri: host.uri) }
        #expect(secrets.accounts() == [DeviceIdentity.account])
        #expect(try pairing.store.hosts().isEmpty)
    }

    @Test func aPairAcceptedForAnotherDeviceIsNotStored() async throws {
        let host = try await FakeHost { _, _, host in
            .pairAccepted(PairAccepted(hostID: host.identity.id, deviceID: "someoneelse", pairedAt: 1))
        }
        defer { host.stop() }
        let (pairing, _, directory) = try makePairing()
        defer { try? FileManager.default.removeItem(at: directory) }
        await #expect(throws: PairingFailure.unexpectedAnswer) { try await pairing.pair(uri: host.uri) }
        #expect(try pairing.store.hosts().isEmpty)
    }

    @Test func aHostClosingWithoutAnswerMeansNoLiveCode() async throws {
        let host = try await FakeHost { _, _, _ in nil }
        defer { host.stop() }
        let (pairing, _, directory) = try makePairing()
        defer { try? FileManager.default.removeItem(at: directory) }
        await #expect(throws: PairingFailure.noLiveCode) { try await pairing.pair(uri: host.uri) }
    }

    @Test func aQRWhoseHostIDDoesNotMatchItsSPKIIsNotAPairingCode() throws {
        let host = try TLSIdentity.generate()
        let other = try TLSIdentity.generate()
        let uri = PairingInvitation(hostID: other.id, hostSPKI: host.spkiHash, addresses: ["127.0.0.1"], port: 7341,
                                    otp: PairingProof.randomBytes(), expiresAt: 4_000_000_000).uri
        #expect(throws: PairingFailure.notPairingCode) { try DevicePairing.invitation(from: uri) }
        #expect(throws: PairingFailure.unsupportedVersion) {
            try DevicePairing.invitation(from: uri.replacingOccurrences(of: "v=1", with: "v=2"))
        }
        #expect(try DevicePairing.invitation(from: "  " + uri.replacingOccurrences(of: other.id, with: host.id) + "\n")
            .hostID == host.id, "surrounding whitespace from a paste is ignored")
    }

    @Test func theRaceSkipsDeadAddressesAndFailsWhenAllAreDead() async throws {
        let host = try await FakeHost { _, _, _ in nil }
        defer { host.stop() }
        let device = try TLSIdentity.generate()
        // 127.0.0.2 is not bound by the loopback-only listener (refused), 127.0.0.1 is.
        let connection = try await AddressRace.connect(addresses: ["127.0.0.2", "127.0.0.1"], port: host.port,
                                                       identity: device, hostPin: host.identity.spkiHash,
                                                       stagger: .milliseconds(20), timeout: .seconds(3))
        #expect(connection.peerPin == host.identity.spkiHash)
        connection.close()
        await #expect(throws: TLSTransportError.self) {
            try await AddressRace.connect(addresses: ["127.0.0.2"], port: host.port, identity: device,
                                          hostPin: host.identity.spkiHash, stagger: .milliseconds(20),
                                          timeout: .seconds(3))
        }
        // The right address with the wrong pin: refused in the handshake.
        await #expect(throws: TLSTransportError.self) {
            try await AddressRace.connect(addresses: ["127.0.0.1"], port: host.port, identity: device,
                                          hostPin: Data(repeating: 7, count: 32), stagger: .milliseconds(20),
                                          timeout: .seconds(3))
        }
        #expect(host.received.withLock { $0.isEmpty })
    }
}

@Suite struct PairedHostStoreTests {
    func makeStore() -> (PairedHostStore, InMemorySecretStore, URL) {
        let secrets = InMemorySecretStore()
        let directory = FileManager.default.temporaryDirectory.appending(path: "tether-store-\(UUID().uuidString)")
        return (PairedHostStore(secrets: secrets, directory: directory), secrets, directory)
    }

    func host(_ id: String) -> PairedHost {
        PairedHost(hostID: id, name: "Mac \(id)", addresses: ["192.168.1.2", "100.64.0.2"], port: 7341, pairedAt: 5)
    }

    @Test func twoHostsKeepTheirOwnPinsAndRemovingOneLeavesTheOther() throws {
        let (store, secrets, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(host("a"), pin: Data(repeating: 1, count: 32))
        try store.save(host("b"), pin: Data(repeating: 2, count: 32))
        #expect(try store.hosts().map(\.hostID) == ["a", "b"])
        try store.remove("a")
        #expect(try store.hosts() == [host("b")])
        #expect(try store.pin(for: "a") == nil)
        #expect(try store.pin(for: "b") == Data(repeating: 2, count: 32))
        #expect(secrets.accounts() == ["b"])
        let cache = try String(contentsOf: store.cacheURL, encoding: .utf8)
        #expect(!cache.contains("\"a\""))
        #expect(!cache.contains(Data(repeating: 2, count: 32).base64EncodedString()), "no pin in the cache")
    }

    @Test func aRevokedMarkPersistsAndPairingAgainClearsIt() throws {
        let (store, _, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(host("a"), pin: Data(repeating: 1, count: 32))
        try store.setRevoked("a", true)
        #expect(try store.hosts().first?.revoked == true)
        try store.save(host("a"), pin: Data(repeating: 3, count: 32))
        #expect(try store.hosts().first?.revoked == false)
        #expect(try store.hosts().count == 1)
    }

    @Test func aHostIsListedOnlyWithBothHalves() throws {
        let (store, secrets, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(host("a"), pin: Data(repeating: 1, count: 32))
        secrets.deleteKey(account: "a")
        #expect(try store.hosts().isEmpty, "a cache entry without its pin is not a paired host")
    }

    @Test func aFailedCacheWriteLeavesNoPinBehind() throws {
        let secrets = InMemorySecretStore()
        // A regular file where the cache directory should be: every write fails.
        let blocker = FileManager.default.temporaryDirectory.appending(path: "tether-blocker-\(UUID().uuidString)")
        try Data().write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        let store = PairedHostStore(secrets: secrets, directory: blocker.appending(path: "sub"))
        #expect(throws: PairedHostStoreError.self) { try store.save(host("a"), pin: Data(repeating: 1, count: 32)) }
        #expect(secrets.accounts().isEmpty)
    }

    @Test func theDeviceIdentityIsCreatedOnceAndReloaded() throws {
        let secrets = InMemorySecretStore()
        let first = try DeviceIdentity.loadOrCreate(store: secrets)
        let second = try DeviceIdentity.loadOrCreate(store: secrets)
        #expect(first.id == second.id)
        #expect(first.id.count == 26)
        #expect(secrets.accounts() == [DeviceIdentity.account])
    }
}
