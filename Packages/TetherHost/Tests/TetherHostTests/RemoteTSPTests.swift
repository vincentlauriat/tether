import Foundation
import Testing
import TetherCore
import TetherTransport
@testable import TetherHost

/// A TSP client over mutual TLS: raw frames, reads at the test's pace.
final class TLSRawClient: @unchecked Sendable {
    #if canImport(Network)
    let connection: TLSConnection
    #else
    /// Linux: the NIO client, so these tests drive the Linux host's own listener.
    let connection: NIOTLSConnection
    #endif
    let identity: TLSIdentity
    private var decoder = FrameDecoder()

    init(port: UInt16, identity: TLSIdentity, hostPin: Data) async throws {
        #if canImport(Network)
        connection = try await TLSClient.connect(host: "127.0.0.1", port: port, identity: identity, hostPin: hostPin,
                                                 timeout: .seconds(5))
        #else
        connection = try await NIOTestTLSClient.connect(host: "127.0.0.1", port: port, identity: identity,
                                                        hostPin: hostPin, timeout: .seconds(5))
        #endif
        self.identity = identity
    }

    func send(_ message: TSPMessage) async throws {
        try await connection.write(try message.encodedFrame())
    }

    private enum ReadOutcome: Sendable {
        case data(Data)
        case endOfStream
        case timedOut
    }

    /// The next message; `nil` at EOF, or when nothing arrives within `timeout` (`TimedOut`).
    func receive(timeout: Duration = .seconds(10)) async throws -> TSPMessage? {
        while true {
            if let message = try decoder.next() { return message }
            let connection = connection
            let outcome = await withTaskGroup(of: ReadOutcome.self) { group in
                group.addTask {
                    if let data = await connection.read() { return .data(data) }
                    return .endOfStream
                }
                group.addTask {
                    // Awake time: a system sleep must not count as a missing frame.
                    try? await Task.sleep(for: timeout, clock: .suspending)
                    return .timedOut
                }
                let first = await group.next() ?? .endOfStream
                // `read()` ignores cancellation: closing the connection is what lets the group finish.
                if case .timedOut = first { connection.close() }
                group.cancelAll()
                return first
            }
            switch outcome {
            case .data(let data): decoder.append(data)
            case .endOfStream: return nil
            case .timedOut: throw TimedOut(description: "no frame within \(timeout)")
            }
        }
    }

    func receive(until stop: (TSPMessage) -> Bool) async throws -> [TSPMessage] {
        var out: [TSPMessage] = []
        while let message = try await receive() {
            out.append(message)
            if stop(message) { break }
        }
        return out
    }

    func hello(deviceID: String? = nil) async throws {
        try await send(.hello(Hello(protoMin: 1, protoMax: 1, deviceID: deviceID ?? identity.id, appVersion: "raw-tls",
                                    resume: [])))
    }

    func close() {
        connection.close()
    }
}

/// The server of `withServer` plus its remote endpoint on an ephemeral loopback port.
func withRemoteServer<T>(host: TLSIdentity, paired: PinnedPeers, liveness: Liveness = .default,
                         _ body: (TSPServer, SessionRegistry, UInt16) async throws -> T) async throws -> T {
    try await withServer { server, registry, _ in
        let port = try await server.startRemote(
            RemoteListenerConfiguration(identity: host, pairedDevices: paired, port: 0, advertise: false,
                                        loopbackOnly: true, liveness: liveness))
        return try await body(server, registry, port)
    }
}

/// How many host Pings a client has answered, and whether its connection has ended.
private actor PingAnswers {
    private(set) var count = 0
    private(set) var ended = false
    func answered() { count += 1 }
    func connectionEnded() { ended = true }
}

@Suite(.serialized) struct RemoteTSPTests {
    let host: TLSIdentity
    let device: TLSIdentity
    let rogue: TLSIdentity

    init() throws {
        host = try TLSIdentity.loadOrCreate(store: InMemoryKeyStore(), account: "host", commonName: "tether-host")
        device = try TLSIdentity.generate(commonName: "tether-device")
        rogue = try TLSIdentity.generate(commonName: "tether-rogue")
    }

    @Test func aPairedDeviceCompletesHelloAttachesAndTypes() async throws {
        try await withRemoteServer(host: host, paired: PinnedPeers([device.spkiHash])) { server, registry, port in
            let session = try await registry.create(argv: ["/bin/sh", "-c", "stty -echo; cat"])
            let client = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { client.close() }
            try await client.hello()
            guard case .welcome(let welcome) = try await client.receive() else {
                Issue.record("no Welcome")
                return
            }
            #expect(welcome.hostID == host.id)
            #expect(welcome.sessions.map(\.sessionID).contains(session.id))
            let open = await server.openConnections()
            #expect(open.map(\.deviceID) == [device.id], "the connection speaks for the SPKI-derived device id")

            try await client.send(.attach(Attach(sessionID: session.id, fromOutSeq: 0, inNext: 0)))
            try await client.send(.input(DataFrame(sessionID: session.id, seq: 0, bytes: Data("over-tls\n".utf8))))
            var output = Data()
            var inNext: UInt64 = 0
            _ = try await client.receive { message in
                switch message {
                case .output(let frame), .replay(let frame):
                    output += frame.bytes
                case .inputAck(let ack):
                    inNext = max(inNext, ack.inNext)
                default:
                    break
                }
                return inNext == 9 && String(decoding: output, as: UTF8.self).contains("over-tls")
            }
            #expect(inNext == 9)
            #expect(String(decoding: output, as: UTF8.self).contains("over-tls"))
        }
    }

    @Test func aWrongHostPinIsRejectedAndTheServerSeesNothing() async throws {
        try await withRemoteServer(host: host, paired: PinnedPeers([device.spkiHash])) { server, _, port in
            await #expect(throws: TLSTransportError.self) {
                _ = try await TLSRawClient(port: port, identity: device, hostPin: rogue.spkiHash)
            }
            #expect(await server.openConnections().isEmpty)
        }
    }

    @Test func anUnknownDeviceNeverReachesTSP() async throws {
        try await withRemoteServer(host: host, paired: PinnedPeers([device.spkiHash])) { server, _, port in
            try await expectDropped(rogue, server: server, port: port)
        }
    }

    @Test func aRevokedThenReusedIdentityIsRefused() async throws {
        let paired = PinnedPeers([device.spkiHash])
        try await withRemoteServer(host: host, paired: paired) { server, _, port in
            let first = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            try await first.hello()
            guard case .welcome = try await first.receive() else {
                Issue.record("no Welcome before revocation")
                return
            }
            first.close()
            try await waitUntil("first connection closed") { await server.openConnections().isEmpty }
            paired.remove(device.spkiHash)
            try await expectDropped(device, server: server, port: port)
        }
    }

    @Test func aHelloWhoseDeviceIDDoesNotMatchTheTLSIdentityIsFatal() async throws {
        try await withRemoteServer(host: host, paired: PinnedPeers([device.spkiHash])) { _, _, port in
            let client = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { client.close() }
            try await client.hello(deviceID: "local")
            guard case .error(let error) = try await client.receive() else {
                Issue.record("no Error")
                return
            }
            #expect(error.code == "auth.unauthorized")
            #expect(error.fatal)
            #expect(try await client.receive() == nil, "closed after the fatal error")
        }
    }

    @Test func hostMessagesGetLocalOnlyAndTheConnectionStaysOpen() async throws {
        try await withRemoteServer(host: host, paired: PinnedPeers([device.spkiHash])) { _, _, port in
            let client = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { client.close() }
            try await client.hello()
            guard case .welcome = try await client.receive() else {
                Issue.record("no Welcome")
                return
            }
            let request = WireID.makeV7()
            try await client.send(.hostDeviceList(HostRequest(requestID: request)))
            try await client.send(.hostDeviceRevoke(HostDeviceRevoke(requestID: request, deviceID: device.id)))
            for _ in 0..<2 {
                guard case .error(let error) = try await client.receive() else {
                    Issue.record("no Error")
                    return
                }
                #expect(error.code == "host.local_only")
                #expect(!error.fatal)
                #expect(error.ref == request.string)
            }
            try await client.send(.ping(Ping(id: 42, sentAt: 1)))
            let replies = try await client.receive { if case .pong = $0 { true } else { false } }
            guard case .pong(let pong) = replies.last else {
                Issue.record("no Pong after host.local_only")
                return
            }
            #expect(pong.id == 42)
        }
    }

    @Test func anUndecodableFrameClosesTheConnection() async throws {
        try await withRemoteServer(host: host, paired: PinnedPeers([device.spkiHash])) { server, _, port in
            let client = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { client.close() }
            // length 2, unknown-but-JSON type 0x0001 (Hello) with no payload: malformed Hello.
            try await client.connection.write(Data([0, 0, 0, 2, 0, 1]))
            let messages = try await client.receive { _ in false }
            guard case .error(let error) = messages.first else {
                Issue.record("no Error before close")
                return
            }
            #expect(error.fatal)
            try await waitUntil("connection removed") { await server.openConnections().isEmpty }
        }
    }

    @Test func aSilentPeerIsClosedAndAPingingPeerStaysOpen() async throws {
        let liveness = Liveness(timeout: .seconds(1), pingInterval: .milliseconds(300))
        try await withRemoteServer(host: host, paired: PinnedPeers([device.spkiHash]),
                                   liveness: liveness) { server, _, port in
            // The live peer answers Pings from the moment it is connected, so the host's watchdog never sees it idle
            // while the test sets up the silent one (a loaded machine can take longer than the 1 s timeout).
            let live = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { live.close() }
            try await live.hello()
            let answers = PingAnswers()
            let responder = Task {
                do {
                    while let message = try await live.receive(timeout: .seconds(5)) {
                        guard case .ping(let ping) = message else { continue }
                        try await live.send(.pong(Pong(echoing: ping)))
                        await answers.answered()
                    }
                } catch {}
                await answers.connectionEnded()
            }
            defer { responder.cancel() }
            let silent = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { silent.close() }
            try await silent.hello()
            try await waitUntil("both peers connected") { await server.openConnections().count == 2 }

            // The silent peer never reads or answers: the host closes it after the 1 s timeout.
            try await waitUntil("the silent peer is closed") { await server.openConnections().count == 1 }
            // The live peer outlives several timeouts' worth of Pings (every 300 ms) because it answers each one.
            try await waitUntil("five answered pings") { await answers.count >= 5 }
            #expect(await server.openConnections().count == 1, "only the live peer is left")
            #expect(!(await answers.ended), "the live peer is never closed")
        }
    }

    @Test func defaultLivenessIsAD5() {
        #expect(Liveness.default == Liveness(timeout: .seconds(25), pingInterval: .seconds(10)))
    }

    @Test func tspPortDefaultsTo7341AndHostJSONOverridesIt() throws {
        #expect(HostSettings().tspPort == 7341)
        let decoded = try JSONDecoder().decode(HostSettings.self, from: Data(#"{"tsp_port": 7400}"#.utf8))
        #expect(decoded.tspPort == 7400)
        #expect(try JSONDecoder().decode(HostSettings.self, from: Data("{}".utf8)).tspPort == 7341)
    }

    /// The handshake fails host-side: the client may be `.ready` (TLS 1.3, spike pitfall 1) but gets no Welcome,
    /// its first read fails, and the server never creates a connection for it.
    private func expectDropped(_ identity: TLSIdentity, server: TSPServer, port: UInt16) async throws {
        do {
            let client = try await TLSRawClient(port: port, identity: identity, hostPin: host.spkiHash)
            defer { client.close() }
            try? await client.hello()
            #expect(try await client.receive(timeout: .seconds(5)) == nil, "no Welcome, the first read fails")
        } catch let error as TLSTransportError {
            _ = error // refused before `.ready`: also a drop
        }
        #expect(await server.openConnections().isEmpty, "the TSP server never saw the peer")
        // The listener counts the refusal just after it cancels the connection the client saw die.
        try await waitUntil("the host counts the refused peer") { (await server.remote?.rejectedCount ?? 0) > 0 }
    }
}
