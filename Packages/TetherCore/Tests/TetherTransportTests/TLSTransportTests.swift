#if canImport(Network)
import Foundation
import Network
import Testing
import TetherCore
@testable import TetherTransport

/// The next element of `stream`, or `nil` when none arrives within `timeout` or the stream ends.
func next<T: Sendable>(_ stream: AsyncStream<T>, timeout: Duration = .seconds(10)) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

/// A loopback-only listener on an ephemeral port, stopped after `body`.
func withListener<T>(host: TLSIdentity, peers: PinnedPeers, advertise: Bool = false, serviceName: String? = nil,
                     _ body: (TLSListener, UInt16) async throws -> T) async throws -> T {
    let listener = try TLSListener(identity: host, peers: peers,
                                   configuration: .init(port: 0, loopbackOnly: !advertise, serviceName: serviceName,
                                                        advertise: advertise))
    let port = try await listener.start()
    defer { listener.stop() }
    return try await body(listener, port)
}

@Suite struct PeerIDTests {
    @Test func base32MatchesRFC4648Vectors() {
        let vectors = ["": "", "f": "my", "fo": "mzxq", "foo": "mzxw6", "foob": "mzxw6yq", "fooba": "mzxw6ytb",
                       "foobar": "mzxw6ytboi"]
        for (input, expected) in vectors {
            #expect(PeerID.base32(Array(input.utf8)) == expected, "\(input)")
        }
    }

    @Test func idIsBase32OfTheFirst16BytesOfTheSPKIHash() throws {
        let identity = try TLSIdentity.generate()
        #expect(identity.id.count == 26)
        #expect(identity.id == PeerID.base32(identity.spkiHash.prefix(16)))
        #expect(identity.id.allSatisfy { "abcdefghijklmnopqrstuvwxyz234567".contains($0) })
    }
}

@Suite struct TLSIdentityTests {
    @Test func loadOrCreateStoresOnlyTheRawKeyAndIsStable() throws {
        let store = InMemoryKeyStore()
        let first = try TLSIdentity.loadOrCreate(store: store, account: "host")
        let second = try TLSIdentity.loadOrCreate(store: store, account: "host")
        #expect(store.accounts == ["host"])
        #expect(store.loadKey(account: "host")?.count == 97, "x963 P-256 private key: 04 || X || Y || D")
        #expect(first.id == second.id)
        #expect(first.spkiHash == second.spkiHash)
        #expect(first.certificateDER != second.certificateDER, "the certificate is re-minted, the pin is the SPKI")
        _ = try second.secIdentity()
    }

    @Test func aCorruptStoredKeyIsRefused() {
        let store = InMemoryKeyStore()
        store.saveKey(Data([1, 2, 3]), account: "host")
        #expect(throws: TLSIdentityError.invalidStoredKey) {
            try TLSIdentity.loadOrCreate(store: store, account: "host")
        }
    }

    @Test func certificatePinMatchesTheKeyPin() throws {
        let identity = try TLSIdentity.generate()
        let certificate = try #require(SecCertificateCreateWithData(nil, identity.certificateDER as CFData))
        #expect(SPKIPin.of(certificate: certificate) == identity.spkiHash)
    }
}

@Suite(.serialized) struct TLSLoopbackTests {
    let host: TLSIdentity
    let device: TLSIdentity
    let rogue: TLSIdentity

    init() throws {
        host = try TLSIdentity.generate(commonName: "tether-host")
        device = try TLSIdentity.generate(commonName: "tether-device")
        rogue = try TLSIdentity.generate(commonName: "tether-rogue")
    }

    /// `loopbackOnly` binds 127.0.0.1, not the wildcard address: `requiredInterfaceType = .loopback` alone left the
    /// socket on `*:port` (seen with lsof on tetherd --loopback-only).
    @Test func loopbackOnlyBindsTheLoopbackAddressNotTheWildcard() async throws {
        try await withListener(host: host, peers: PinnedPeers([])) { _, port in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            process.arguments = ["-nP", "-a", "-p", "\(getpid())", "-iTCP:\(port)", "-sTCP:LISTEN", "-F", "n"]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let names = String(decoding: data, as: UTF8.self).split(separator: "\n")
                .filter { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
            #expect(names == ["127.0.0.1:\(port)"])
        }
    }

    @Test func goodPinsHandshakeAndCarryBytesBothWays() async throws {
        try await withListener(host: host, peers: PinnedPeers([device.spkiHash])) { listener, port in
            let client = try await TLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                     hostPin: host.spkiHash)
            defer { client.close() }
            let server = try #require(await next(listener.connections))
            defer { server.close() }
            #expect(server.peerID == device.id)
            #expect(client.peerID == host.id)
            try await client.write(Data("ping".utf8))
            #expect(await server.read() == Data("ping".utf8))
            let big = Data(repeating: 0xAB, count: 300_000)
            try await server.write(big)
            var received = Data()
            while received.count < big.count, let chunk = await client.read() {
                received += chunk
            }
            #expect(received == big)
            client.close()
            #expect(await server.read() == nil, "EOF after the peer closes")
        }
    }

    @Test func aWrongHostPinFailsTheHandshake() async throws {
        try await withListener(host: host, peers: PinnedPeers([device.spkiHash])) { listener, port in
            await #expect(throws: TLSTransportError.self) {
                _ = try await TLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                hostPin: rogue.spkiHash, timeout: .seconds(5))
            }
            #expect(await next(listener.connections, timeout: .seconds(1)) == nil)
        }
    }

    @Test func anUnknownClientIsDroppedAndFailsOnItsFirstRead() async throws {
        try await withListener(host: host, peers: PinnedPeers([device.spkiHash])) { listener, port in
            try await expectRefused(rogue, listener: listener, port: port)
        }
    }

    @Test func aRevokedThenReusedIdentityIsRefused() async throws {
        let peers = PinnedPeers([device.spkiHash])
        try await withListener(host: host, peers: peers) { listener, port in
            let first = try await TLSClient.connect(host: "127.0.0.1", port: port, identity: device,
                                                    hostPin: host.spkiHash)
            let accepted = try #require(await next(listener.connections))
            first.close()
            accepted.close()
            peers.remove(device.spkiHash)
            try await expectRefused(device, listener: listener, port: port)
        }
    }

    /// TLS 1.3: the client may reach `.ready` before the host rejects it (spike pitfall 1). Either way the host
    /// yields no connection and the client's first read fails.
    private func expectRefused(_ identity: TLSIdentity, listener: TLSListener, port: UInt16) async throws {
        let before = listener.rejectedCount
        do {
            let client = try await TLSClient.connect(host: "127.0.0.1", port: port, identity: identity,
                                                     hostPin: host.spkiHash, timeout: .seconds(5))
            defer { client.close() }
            // Bounded: an accepted peer would leave this read pending forever.
            let read = await withTaskGroup(of: Data??.self) { group in
                group.addTask { .some(await client.read()) }
                group.addTask {
                    try? await Task.sleep(for: .seconds(3))
                    return .none
                }
                let first = await group.next() ?? .none
                client.close()
                group.cancelAll()
                return first
            }
            #expect(read == .some(nil), "the first read fails instead of carrying bytes or hanging")
        } catch {
            // Rejected before `.ready`: also fine.
        }
        #expect(await next(listener.connections, timeout: .seconds(1)) == nil)
        let deadline = ContinuousClock.now + .seconds(5)
        while listener.rejectedCount == before, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(listener.rejectedCount > before)
    }
}

@Suite struct BonjourTests {
    /// The listener registers `_tether._tcp` with mDNSResponder and a browser on this Mac sees it.
    @Test func theListenerAdvertisesTetherTCP() async throws {
        let host = try TLSIdentity.generate()
        let name = "tether-test-\(UUID().uuidString.prefix(8).lowercased())"
        try await withListener(host: host, peers: PinnedPeers(), advertise: true, serviceName: name) { listener, _ in
            let event = await next(listener.serviceEvents)
            #expect(event == .registered(name: name, type: TetherConstants.bonjourServiceType))

            let browser = NWBrowser(for: .bonjour(type: TetherConstants.bonjourServiceType, domain: nil),
                                    using: NWParameters())
            let (found, continuation) = AsyncStream.makeStream(of: String.self)
            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    if case .service(let serviceName, _, _, _) = result.endpoint, serviceName == name {
                        continuation.yield(serviceName)
                    }
                }
            }
            browser.start(queue: DispatchQueue(label: "bonjour-test"))
            defer { browser.cancel() }
            #expect(await next(found) == name)
        }
    }
}
#endif
