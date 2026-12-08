#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Synchronization
import Testing
import TetherCore
import TetherTransport
@testable import TetherHost

/// A server with pairing on a loopback ephemeral port, plus a local Unix-socket client past `Hello` (the Mac UI).
func withPairingServer<T>(host: TLSIdentity, clock: TestClock = TestClock(),
                          addresses: @escaping @Sendable () -> [String] = { ["127.0.0.1"] },
                          _ body: (TSPServer, PairingStore, HostStorage, UInt16, RawClient) async throws -> T)
    async throws -> T {
    try await withServer { server, _, storage in
        let pairing = PairingStore(storage: storage, hostID: host.id, hostSPKI: host.spkiHash, now: { clock.now })
        try await pairing.load()
        let port = try await server.startRemote(
            RemoteListenerConfiguration(identity: host, pairing: pairing, port: 0, advertise: false,
                                        loopbackOnly: true, addresses: addresses))
        let local = try RawClient(server.socketPath)
        defer { local.close() }
        _ = try await local.hello()
        return try await body(server, pairing, storage, port, local)
    }
}

@Suite(.serialized) struct PairingTests {
    let host: TLSIdentity
    let otherHost: TLSIdentity

    init() throws {
        host = try TLSIdentity.loadOrCreate(store: InMemoryKeyStore(), account: "host", commonName: "tether-host")
        otherHost = try TLSIdentity.generate(commonName: "tether-other-host")
    }

    // MARK: - Helpers

    /// `host.pairing_issue` over the local socket, decoded.
    func issue(_ local: RawClient) async throws -> (PairingInvitation, HostPairingIssued) {
        local.send(.hostPairingIssue(HostRequest(requestID: WireID.makeV7())))
        let answers = try await local.receive { if case .hostPairingIssued = $0 { true } else { false } }
        guard case .hostPairingIssued(let issued) = answers.last else { throw TimedOut(description: "no QR") }
        return (try PairingInvitation(uri: issued.uri), issued)
    }

    func request(_ local: RawClient, _ message: TSPMessage) async throws -> TSPMessage? {
        local.send(message)
        return try await local.receive { message in
            switch message {
            case .hostOK, .hostDevices, .error: true
            default: false
            }
        }.last
    }

    func devices(_ local: RawClient) async throws -> [PairedDeviceInfo] {
        guard case .hostDevices(let devices) = try await request(local, .hostDeviceList(HostRequest(requestID: WireID.makeV7())))
        else { throw TimedOut(description: "no host.devices") }
        return devices.devices
    }

    func pairComplete(_ invitation: PairingInvitation, device: TLSIdentity, name: String = "Test iPhone",
                      otp: Data? = nil, hostSPKI: Data? = nil, deviceSPKI: Data? = nil) throws -> PairComplete {
        let nonce = PairingProof.randomBytes()
        let proof = try PairingProof.compute(otp: otp ?? invitation.otp, hostSPKI: hostSPKI ?? invitation.hostSPKI,
                                             deviceSPKI: deviceSPKI ?? device.spkiHash, nonce: nonce)
        return PairComplete(deviceName: name, nonce: Base64URLBytes(nonce), proof: Base64URLBytes(proof))
    }

    /// Sends `PairComplete` on a fresh pairing connection and returns the answer; the connection is closed after it.
    func pair(port: UInt16, device: TLSIdentity, _ request: PairComplete) async throws -> TSPMessage? {
        let client = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
        defer { client.close() }
        try await client.send(.pairComplete(request))
        let answer = try await client.receive(timeout: .seconds(5))
        #expect(try await client.receive(timeout: .seconds(5)) == nil, "the host closes after its answer")
        return answer
    }

    func expectPairFailed(_ answer: TSPMessage?, _ error: PairingError) {
        guard case .error(let failure) = answer else {
            Issue.record("expected pair.failed, got \(String(describing: answer))")
            return
        }
        #expect(failure.code == "pair.failed")
        #expect(failure.fatal)
        #expect(failure.message == error.message)
    }

    /// The handshake of an unknown device fails host-side: no TSP connection, no answer to anything.
    func expectDropped(_ device: TLSIdentity, server: TSPServer, port: UInt16) async throws {
        let before = await server.remote?.rejectedCount ?? 0
        do {
            let client = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { client.close() }
            try? await client.hello()
            #expect(try await client.receive(timeout: .seconds(5)) == nil, "dropped in the handshake")
        } catch let error as TLSTransportError {
            _ = error // refused before `.ready`: also a drop
        }
        #expect(await server.openConnections().filter { $0.kind != .local }.isEmpty)
        // The listener counts the refusal just after it cancels the connection the client saw die.
        try await waitUntil("the host counts the refused peer") { (await server.remote?.rejectedCount ?? 0) > before }
    }

    /// Every byte under `root`.
    func allFileBytes(_ root: URL) throws -> [(String, Data)] {
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        var out: [(String, Data)] = []
        while let url = enumerator?.nextObject() as? URL {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            out.append((url.lastPathComponent, try Data(contentsOf: url)))
        }
        return out
    }

    // MARK: - End to end

    // Drives the host through the Network.framework client: Apple platforms only.
    @Test func aFreshDevicePairsThenConnectsAndRevocationCutsIt() async throws {
        let clock = TestClock()
        try await withPairingServer(host: host, clock: clock) { server, pairing, storage, port, local in
            let (invitation, issued) = try await issue(local)
            #expect(invitation.hostID == host.id)
            #expect(invitation.hostSPKI == host.spkiHash)
            #expect(invitation.addresses == ["127.0.0.1"])
            #expect(invitation.port == port)
            #expect(invitation.otp.count == 16)
            #expect(invitation.expiresAt == Int64(clock.now.timeIntervalSince1970) + 300)
            #expect(issued.expiresAt == invitation.expiresAt * 1000)
            #expect(invitation.hostName == "Test Mac", "the QR names the host (optional `name`)")

            let device = try TLSIdentity.generate(commonName: "tether-device")
            let answer = try await pair(port: port, device: device, try pairComplete(invitation, device: device))
            guard case .pairAccepted(let accepted) = answer else {
                Issue.record("no PairAccepted: \(String(describing: answer))")
                return
            }
            #expect(accepted.deviceID == device.id)
            #expect(accepted.hostID == host.id)

            // devices.json: SPKI, name, paired_at; 0600.
            let file = try readJSONObject(storage.devicesURL)
            let records = try #require(file["devices"] as? [[String: Any]])
            #expect(records.count == 1)
            #expect(records.first?["device_id"] as? String == device.id)
            #expect(records.first?["spki"] as? String == Base64URL.encode(device.spkiHash))
            #expect(records.first?["name"] as? String == "Test iPhone")
            #expect((records.first?["paired_at"] as? String)?.hasPrefix("2025-12-01T00:00:00.000") == true)
            #expect(posixMode(storage.devicesURL) == 0o600)
            #expect(try await devices(local) == [PairedDeviceInfo(deviceID: device.id, name: "Test iPhone",
                                                                  pairedAt: accepted.pairedAt)])

            // The paired device now completes Hello/Welcome, even while another code is live.
            _ = try await issue(local)
            let live = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { live.close() }
            try await live.hello()
            guard case .welcome(let welcome) = try await live.receive() else {
                Issue.record("no Welcome for the paired device")
                return
            }
            #expect(welcome.hostID == host.id)
            #expect(welcome.hostName == "Test Mac")
            // host.devices now says when the device was last seen (Hello/Welcome).
            let seen = try await devices(local)
            #expect(seen.first?.lastSeenAt == SessionMeta.unixMillis(clock.now))
            local.send(.hostPairingCancel(HostRequest(requestID: WireID.makeV7())))
            _ = try await local.receive { if case .hostOK = $0 { true } else { false } }

            // Revoke from the Mac: record gone, live connection closed, next handshake refused.
            let revoked = try await request(local, .hostDeviceRevoke(HostDeviceRevoke(requestID: WireID.makeV7(),
                                                                                       deviceID: device.id)))
            guard case .hostOK = revoked else {
                Issue.record("revoke not acknowledged: \(String(describing: revoked))")
                return
            }
            #expect(try await live.receive { _ in false }.allSatisfy { if case .ping = $0 { true } else { false } },
                    "the live connection ends (EOF)")
            #expect(try await devices(local).isEmpty)
            #expect(await pairing.devices().isEmpty)
            #expect(!(try String(contentsOf: storage.devicesURL, encoding: .utf8)).contains(device.id))
            try await expectDropped(device, server: server, port: port)

            // AC7: the codes appear in no file under the storage root.
            for (name, bytes) in try allFileBytes(storage.root) {
                for otp in [invitation.otp] {
                    #expect(bytes.range(of: otp) == nil, "raw OTP in \(name)")
                    #expect(bytes.range(of: Data(Base64URL.encode(otp).utf8)) == nil, "b64u OTP in \(name)")
                }
                #expect(bytes.range(of: Data(issued.uri.utf8)) == nil, "pairing URI in \(name)")
            }
        }
    }

    // MARK: - Refusals

    @Test func withNoLiveCodeAnUnknownDeviceIsDroppedInTheHandshake() async throws {
        try await withPairingServer(host: host) { server, _, storage, port, local in
            let device = try TLSIdentity.generate(commonName: "tether-device")
            try await expectDropped(device, server: server, port: port)

            // Esc / Cancel invalidates the code at once.
            _ = try await issue(local)
            guard case .hostOK = try await request(local, .hostPairingCancel(HostRequest(requestID: WireID.makeV7())))
            else {
                Issue.record("cancel not acknowledged")
                return
            }
            try await expectDropped(device, server: server, port: port)
            #expect(!FileManager.default.fileExists(atPath: storage.devicesURL.path(percentEncoded: false)))
        }
    }

    // Drives the host through the Network.framework client: Apple platforms only.
    @Test func anExpiredCodeIsRefusedAndDevicesJSONIsUnchanged() async throws {
        let clock = TestClock()
        try await withPairingServer(host: host, clock: clock) { server, _, storage, port, local in
            let (invitation, _) = try await issue(local)
            let device = try TLSIdentity.generate(commonName: "tether-device")
            // Admitted while the code is live; the code expires before the proof arrives.
            let client = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { client.close() }
            try await waitUntil("pairing connection open") { await server.openConnections().count == 2 }
            clock.advance(301)
            try await client.send(.pairComplete(try pairComplete(invitation, device: device)))
            expectPairFailed(try await client.receive(timeout: .seconds(5)), .expired)
            #expect(!FileManager.default.fileExists(atPath: storage.devicesURL.path(percentEncoded: false)))
            // And the window is shut for the next device.
            try await expectDropped(try TLSIdentity.generate(), server: server, port: port)
        }
    }

    // Drives the host through the Network.framework client: Apple platforms only.
    @Test func aCodeServesOneAttemptOnly() async throws {
        try await withPairingServer(host: host) { server, pairing, storage, port, local in
            let (invitation, _) = try await issue(local)
            let first = try TLSIdentity.generate(commonName: "first")
            let second = try TLSIdentity.generate(commonName: "second")
            // Both admitted while the code is live; the first proof consumes it.
            let late = try await TLSRawClient(port: port, identity: second, hostPin: host.spkiHash)
            defer { late.close() }
            try await waitUntil("second device admitted") { await server.openConnections().count == 2 }
            let answer = try await pair(port: port, device: first, try pairComplete(invitation, device: first))
            guard case .pairAccepted = answer else {
                Issue.record("first pairing failed: \(String(describing: answer))")
                return
            }
            let before = try Data(contentsOf: storage.devicesURL)
            try await late.send(.pairComplete(try pairComplete(invitation, device: second)))
            expectPairFailed(try await late.receive(timeout: .seconds(5)), .alreadyUsed)
            #expect(try Data(contentsOf: storage.devicesURL) == before)
            #expect(await pairing.devices().map(\.deviceID) == [first.id])
            try await expectDropped(try TLSIdentity.generate(), server: server, port: port)
        }
    }

    @Test func wrongTamperedOrMisboundProofsAreRefused() async throws {
        try await withPairingServer(host: host) { server, pairing, storage, port, local in
            let device = try TLSIdentity.generate(commonName: "tether-device")
            let bystander = try TLSIdentity.generate(commonName: "bystander")
            let cases: [(String, (PairingInvitation) throws -> PairComplete)] = [
                ("wrong code", { try pairComplete($0, device: device, otp: Data(repeating: 7, count: 16)) }),
                ("tampered proof", { invitation in
                    var request = try pairComplete(invitation, device: device)
                    request.proof.data[5] ^= 0x80
                    return request
                }),
                ("bound to another host", { try pairComplete($0, device: device, hostSPKI: otherHost.spkiHash) }),
                ("bound to another device", { try pairComplete($0, device: device, deviceSPKI: bystander.spkiHash) }),
                ("short nonce", { invitation in
                    var request = try pairComplete(invitation, device: device)
                    request.nonce = Base64URLBytes(Data(count: 8))
                    return request
                }),
            ]
            for (label, make) in cases {
                let (invitation, _) = try await issue(local)
                let answer = try await pair(port: port, device: device, try make(invitation))
                guard case .error(let failure) = answer, failure.code == "pair.failed" else {
                    Issue.record("\(label): expected pair.failed, got \(String(describing: answer))")
                    continue
                }
                #expect(failure.message == PairingError.invalidProof.message, "\(label)")
                // One failed attempt does not burn the code (pairing-v1.md §5).
                #expect(pairing.window.isOpen(), "\(label)")
            }
            #expect(!FileManager.default.fileExists(atPath: storage.devicesURL.path(percentEncoded: false)))
        }
    }

    @Test func aCodeSurvivesFourFailedAttemptsAndTheFifthConsumesIt() async throws {
        try await withPairingServer(host: host) { _, pairing, _, port, local in
            let device = try TLSIdentity.generate(commonName: "tether-device")
            // Four wrong proofs, then the right one: the code still pairs.
            var (invitation, _) = try await issue(local)
            for attempt in 1...(PairingWindow.maxFailedAttempts - 1) {
                let answer = try await pair(port: port, device: device,
                                            try pairComplete(invitation, device: device, otp: Data(repeating: 7, count: 16)))
                guard case .error(let failure) = answer else {
                    Issue.record("attempt \(attempt): expected pair.failed, got \(String(describing: answer))")
                    return
                }
                #expect(failure.message == PairingError.invalidProof.message)
                #expect(pairing.window.isOpen(), "attempt \(attempt) left the code live")
            }
            let accepted = try await pair(port: port, device: device, try pairComplete(invitation, device: device))
            guard case .pairAccepted = accepted else {
                Issue.record("the right proof after four failures was refused: \(String(describing: accepted))")
                return
            }
            #expect(!pairing.window.isOpen(), "a successful pairing consumes the code")

            // Five wrong proofs consume a fresh code: the right proof then gets alreadyUsed.
            let other = try TLSIdentity.generate(commonName: "second-device")
            (invitation, _) = try await issue(local)
            for _ in 1...PairingWindow.maxFailedAttempts {
                _ = try await pair(port: port, device: other,
                                   try pairComplete(invitation, device: other, otp: Data(repeating: 9, count: 16)))
            }
            #expect(!pairing.window.isOpen(), "the fifth failure consumes the code")
            #expect(throws: PairingError.alreadyUsed) {
                try pairing.window.attempt { _ in true }
            }
            #expect(try await devices(local).map(\.deviceID) == [PeerID.of(spkiHash: device.spkiHash)])
        }
    }

    // Drives the host through the Network.framework client: Apple platforms only.
    @Test func aPairingConnectionAcceptsOnlyPairComplete() async throws {
        try await withPairingServer(host: host) { _, pairing, _, port, local in
            _ = try await issue(local)
            let device = try TLSIdentity.generate(commonName: "tether-device")
            let client = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { client.close() }
            try await client.hello()
            guard case .error(let error) = try await client.receive(timeout: .seconds(5)) else {
                Issue.record("Hello on a pairing connection was not refused")
                return
            }
            #expect(error.code == "auth.unauthorized")
            #expect(error.fatal)
            #expect(await pairing.devices().isEmpty)
        }
    }

    // Drives the host through the Network.framework client: Apple platforms only.
    @Test func pairCompleteOnAPairedConnectionIsUnauthorized() async throws {
        try await withPairingServer(host: host) { _, _, _, port, local in
            let (invitation, _) = try await issue(local)
            let device = try TLSIdentity.generate(commonName: "tether-device")
            guard case .pairAccepted = try await pair(port: port, device: device,
                                                      try pairComplete(invitation, device: device)) else {
                Issue.record("pairing failed")
                return
            }
            let client = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { client.close() }
            try await client.hello()
            guard case .welcome = try await client.receive() else {
                Issue.record("no Welcome")
                return
            }
            try await client.send(.pairComplete(try pairComplete(invitation, device: device)))
            let answers = try await client.receive { if case .error = $0 { true } else { false } }
            guard case .error(let error) = answers.last else {
                Issue.record("PairComplete was not refused")
                return
            }
            #expect(error.code == "auth.unauthorized")
        }
    }

    /// The device still pinned by the host forgot it and scans a new QR: `PairComplete` as the first frame of its
    /// (normal) connection re-pairs it, renamed, push registration kept, still one record.
    @Test func aPinnedDeviceThatForgotTheHostPairsAgain() async throws {
        try await withPairingServer(host: host) { server, pairing, _, port, local in
            let (first, _) = try await issue(local)
            let device = try TLSIdentity.generate(commonName: "tether-device")
            guard case .pairAccepted = try await pair(port: port, device: device,
                                                      try pairComplete(first, device: device)) else {
                Issue.record("first pairing failed")
                return
            }
            let push = PushRegistration(token: "abcd", environment: .sandbox, bundleID: "fr.lauriat.tether.ios",
                                        registeredAt: Date(timeIntervalSince1970: 1_700_000_000))
            #expect(try await pairing.registerPush(deviceID: device.id, push))

            // A used code is refused on the re-pair path too, and changes nothing.
            expectPairFailed(try await pair(port: port, device: device,
                                            try pairComplete(first, device: device, name: "Renamed")), .alreadyUsed)

            let (second, _) = try await issue(local)
            let answer = try await pair(port: port, device: device,
                                        try pairComplete(second, device: device, name: "Renamed"))
            guard case .pairAccepted(let accepted) = answer else {
                Issue.record("no PairAccepted on re-pair: \(String(describing: answer))")
                return
            }
            #expect(accepted.deviceID == device.id)
            let records = await pairing.devices()
            #expect(records.count == 1)
            #expect(records.first?.name == "Renamed")
            #expect(records.first?.push == push)
            let listed = try await devices(local)
            #expect(listed.map(\.name) == ["Renamed"], "host.device_list (tetherd devices) shows one renamed entry")
            #expect(listed.first?.pairedAt == accepted.pairedAt)

            // The code was consumed: with no live code, another device is dropped in the handshake.
            try await expectDropped(try TLSIdentity.generate(commonName: "tether-other-device"), server: server,
                                    port: port)
        }
    }

    @Test func pairingRequestsWithoutAPairingStoreAreRefused() async throws {
        try await withServer { server, _, _ in
            let local = try RawClient(server.socketPath)
            defer { local.close() }
            _ = try await local.hello()
            local.send(.hostPairingIssue(HostRequest(requestID: WireID.makeV7())))
            guard case .error(let error) = try await local.receive() else {
                Issue.record("no error")
                return
            }
            #expect(error.code == "internal")
        }
    }

    // MARK: - Store

    @Test func theStoreLoadsAndPinsDevicesAndRefusesACorruptFile() async throws {
        try await withTempRoot { root in
            let storage = HostStorage(root: root)
            try storage.prepare()
            let spki = Data(repeating: 9, count: 32)
            let json = """
            {"devices":[{"device_id":"\(PeerID.of(spkiHash: spki))","spki":"\(Base64URL.encode(spki))",
            "name":"iPad","paired_at":"2026-12-01T09:30:00.123Z","push":{"token":"future"}}]}
            """
            try Data(json.utf8).write(to: storage.devicesURL)
            let store = PairingStore(storage: storage, hostID: host.id, hostSPKI: host.spkiHash)
            try await store.load()
            #expect(store.peers.contains(spki))
            #expect(await store.devices().map(\.name) == ["iPad"])

            try Data("not json".utf8).write(to: storage.devicesURL)
            let broken = PairingStore(storage: storage, hostID: host.id, hostSPKI: host.spkiHash)
            await #expect(throws: PairingError.storage(errno: EINVAL)) { try await broken.load() }
            #expect(broken.peers.all.isEmpty)
        }
    }

    @Test func aLoopbackOnlyHostAdvertisesOnlyLoopbackInItsQR() async throws {
        // The machine has LAN and Tailscale addresses, but the listener only serves 127.0.0.1.
        try await withPairingServer(host: host, addresses: { ["192.168.1.20", "100.64.0.1"] }) { _, _, _, _, local in
            let (invitation, _) = try await issue(local)
            #expect(invitation.addresses == ["127.0.0.1"])
        }
        let identity = host
        let wide = RemoteListenerConfiguration(identity: identity, pairing: PairingStore(
            storage: HostStorage(root: FileManager.default.temporaryDirectory), hostID: identity.id,
            hostSPKI: identity.spkiHash), loopbackOnly: false, addresses: { ["192.168.1.20", "100.64.0.1"] })
        #expect(wide.advertisedAddresses() == ["192.168.1.20", "100.64.0.1"])
    }

    @Test func deviceNamesAreCleaned() {
        #expect(PairingStore.cleanName("  Vincent's iPhone\n") == "Vincent's iPhone")
        #expect(PairingStore.cleanName("a\u{0007}b") == "ab")
        #expect(PairingStore.cleanName("   ") == "Device")
        #expect(PairingStore.cleanName(String(repeating: "x", count: 200)).count == PairingStore.maxNameLength)
    }

    @Test func addressesListLANBeforeTailscale() {
        let addresses: [UInt32] = [0x6440_0001, 0x7F00_0001, 0xC0A8_0114, 0xA9FE_0001, 0xC0A8_0114, 0x0A00_0005]
        #expect(HostAddresses.ordered(addresses) == ["192.168.1.20", "10.0.0.5", "100.64.0.1"])
        #expect(HostAddresses.isTailscale(0x647F_FFFF))
        #expect(!HostAddresses.isTailscale(0x6480_0000))
        #expect(HostAddresses.current().allSatisfy { !$0.hasPrefix("127.") })
    }

    /// A Mac on the iPhone's shared connection: its IPv4 is the 464XLAT 192.0.0.2, useless to the phone; the stable
    /// global IPv6 is what reaches it (2026-12-04, Tailscale off on the phone).
    @Test func addressesSkipTheTranslatorAndKeepStableIPv6() {
        func v6(_ text: String, flags: Int32) -> HostAddresses.IPv6Address {
            var address = in6_addr()
            _ = inet_pton(AF_INET6, text, &address)
            return HostAddresses.IPv6Address(bytes: withUnsafeBytes(of: address) { Array($0) }, flags: flags)
        }
        let ipv4: [UInt32] = [0xC000_0002, 0x6440_0001]  // 192.0.0.2, 100.64.0.1
        let ipv6 = [
            v6("fe80::1:2:3:4", flags: 0x400),    // link-local
            v6("2001:db8:1:2::a", flags: 0x440),  // secured, autoconf: stable
            v6("2001:db8:1:2::b", flags: 0xC0),   // temporary
            v6("2001:db8:1:2::c", flags: 0x1000), // CLAT46
            v6("2001:db8:1:2::d", flags: 0x10),   // deprecated
            v6("2001:db8:1:2::a", flags: 0x440),  // duplicate
            v6("fd7a:115c:a1e0::1", flags: 0),    // Tailscale
            v6("fd00::1", flags: 0),              // ULA, not Tailscale
        ]
        #expect(HostAddresses.ordered(ipv4: ipv4, ipv6: ipv6) == [
            "2001:db8:1:2::a", "100.64.0.1", "fd7a:115c:a1e0::1"])
    }

    @Test func addressesAreCapped() {
        let ipv4 = (1 ... 20).map { 0x0A00_0000 | UInt32($0) }
        let ordered = HostAddresses.ordered(ipv4: ipv4 + [0x6440_0001], ipv6: [])
        #expect(ordered.count == HostAddresses.maxCount)
        #expect(ordered.last == "100.64.0.1")
    }

    /// VM bridges and VPNs can carry many LAN IPv4 addresses; the stable IPv6 (the hotspot path) still gets a slot.
    @Test func manyLANIPv4AddressesKeepOneIPv6Slot() {
        var address = in6_addr()
        _ = inet_pton(AF_INET6, "2001:db8:1:2::a", &address)
        let global = HostAddresses.IPv6Address(bytes: withUnsafeBytes(of: address) { Array($0) }, flags: 0)
        let ipv4 = (1 ... 8).map { 0x0A00_0000 | UInt32($0) } + [0x6440_0001]
        let ordered = HostAddresses.ordered(ipv4: ipv4, ipv6: [global])
        #expect(ordered.count == HostAddresses.maxCount)
        #expect(ordered.contains("2001:db8:1:2::a"))
        #expect(ordered.last == "100.64.0.1")
    }
}
