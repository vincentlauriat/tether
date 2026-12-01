import Foundation
import Network
import Security

// MARK: - TLS parameters (shared by host and client)

/// Builds NWParameters for TLS 1.3 mutual auth with SPKI pinning.
func makeTLSParameters(role: String, identity: SecIdentity, expectedPeerFingerprint: Data,
                       queue: DispatchQueue) -> NWParameters {
    let tls = NWProtocolTLS.Options()
    let sec = tls.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv13)
    sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv13)
    sec_protocol_options_set_local_identity(sec, sec_identity_create(identity)!)
    // Server: request + require a client cert. Client: require a server cert (default, made explicit).
    sec_protocol_options_set_peer_authentication_required(sec, true)
    sec_protocol_options_set_verify_block(sec, { _, secTrust, complete in
        // We deliberately do NOT call SecTrustEvaluate: the cert is self-signed; the pin IS the trust.
        let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
        guard let got = peerSPKIFingerprint(trust) else {
            print("  [\(role)] verify: could not extract peer SPKI -> REJECT")
            complete(false); return
        }
        let ok = got == expectedPeerFingerprint
        print("  [\(role)] verify: peer SPKI sha256=\(got.hex.prefix(16))… expected=\(expectedPeerFingerprint.hex.prefix(16))… -> \(ok ? "ACCEPT" : "REJECT")")
        complete(ok)
    }, queue)
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    return NWParameters(tls: tls, tcp: tcp)
}

// MARK: - Length-prefixed framing (UInt32 big-endian length + payload)

func sendFrame(_ conn: NWConnection, _ payload: Data) async throws {
    var len = UInt32(payload.count).bigEndian
    let frame = Data(bytes: &len, count: 4) + payload
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
        conn.send(content: frame, completion: .contentProcessed { err in
            if let err { c.resume(throwing: err) } else { c.resume() }
        })
    }
}

func receiveExactly(_ conn: NWConnection, _ n: Int) async throws -> Data {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
        conn.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, isComplete, err in
            if let err { c.resume(throwing: err) }
            else if let data, data.count == n { c.resume(returning: data) }
            else { c.resume(throwing: SpikeError("connection closed (complete=\(isComplete), got \(data?.count ?? 0)/\(n) bytes)")) }
        }
    }
}

func receiveFrame(_ conn: NWConnection) async throws -> Data {
    let h = try await receiveExactly(conn, 4)
    let n = Int(h.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
    return n == 0 ? Data() : try await receiveExactly(conn, n)
}

// MARK: - Helpers

final class OneShot<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Error>?
    init(_ c: CheckedContinuation<T, Error>) { cont = c }
    func resume(_ r: Result<T, Error>) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(with: r)
    }
}

func withTimeout<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await op() }
        g.addTask { try await Task.sleep(for: .seconds(seconds)); throw SpikeError("timeout after \(seconds)s") }
        let r = try await g.next()!
        g.cancelAll()
        return r
    }
}

func startListener(_ params: NWParameters, queue: DispatchQueue,
                   onConnection: @escaping @Sendable (NWConnection) -> Void) async throws -> (NWListener, UInt16) {
    let listener = try NWListener(using: params, on: .any)
    listener.newConnectionHandler = onConnection
    let port: UInt16 = try await withCheckedThrowingContinuation { c in
        let once = OneShot(c)
        listener.stateUpdateHandler = { st in
            switch st {
            case .ready: once.resume(.success(listener.port!.rawValue))
            case .failed(let e): once.resume(.failure(e))
            default: break
            }
        }
        listener.start(queue: queue)
    }
    return (listener, port)
}

func connect(_ conn: NWConnection, queue: DispatchQueue) async throws {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
        let once = OneShot(c)
        conn.stateUpdateHandler = { st in
            switch st {
            case .ready: once.resume(.success(()))
            case .failed(let e): once.resume(.failure(e))
            case .waiting(let e): once.resume(.failure(e)) // TLS rejection often surfaces as .waiting
            case .cancelled: once.resume(.failure(SpikeError("cancelled")))
            default: break
            }
        }
        conn.start(queue: queue)
    }
}

// MARK: - Scenario

struct Scenario {
    let label: String
    let strategy: IdentityStrategy
    let host: DeviceCredentials
    let client: DeviceCredentials
    let hostPinsClient: Data   // what the host believes the client's fingerprint is
    let clientPinsHost: Data   // what the client believes the host's fingerprint is
    let expectSuccess: Bool
}

func run(_ s: Scenario) async -> Bool {
    print("\n=== \(s.label) [identity: \(s.strategy.rawValue)] ===")
    let queue = DispatchQueue(label: "spike.\(s.label)")
    var listener: NWListener?
    var conn: NWConnection?
    defer { conn?.cancel(); listener?.cancel() }
    do {
        let hostID = try s.host.makeIdentity(s.strategy)
        let clientID = try s.client.makeIdentity(s.strategy)
        print("  identities built (host + client) via \(s.strategy.rawValue)")

        let hostParams = makeTLSParameters(role: "host  ", identity: hostID,
                                           expectedPeerFingerprint: s.hostPinsClient, queue: queue)
        let (l, port) = try await startListener(hostParams, queue: queue) { c in
            c.stateUpdateHandler = { st in
                if case .failed(let e) = st { print("  [host  ] connection failed: \(e)") }
            }
            c.start(queue: queue)
            Task {
                do {
                    for _ in 0..<3 {
                        let f = try await receiveFrame(c)
                        let msg = String(decoding: f, as: UTF8.self)
                        print("  [host  ] <- \(msg)")
                        try await sendFrame(c, Data("ack(\(msg)) from host".utf8))
                    }
                } catch { print("  [host  ] session error: \(error)") }
            }
        }
        listener = l
        print("  host listening on 127.0.0.1:\(port)")

        let clientParams = makeTLSParameters(role: "client", identity: clientID,
                                             expectedPeerFingerprint: s.clientPinsHost, queue: queue)
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: clientParams)
        conn = c
        try await withTimeout(5) { try await connect(c, queue: queue) }
        if let meta = c.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata {
            let v = sec_protocol_metadata_get_negotiated_tls_protocol_version(meta.securityProtocolMetadata)
            let cs = sec_protocol_metadata_get_negotiated_tls_ciphersuite(meta.securityProtocolMetadata)
            print("  client ready: TLS version=\(v == .TLSv13 ? "1.3" : "\(v.rawValue)") ciphersuite=0x\(String(cs.rawValue, radix: 16))")
        }
        try await withTimeout(5) {
            for i in 1...3 {
                let payload = Data("frame #\(i) from client".utf8)
                try await sendFrame(c, payload)
                let reply = try await receiveFrame(c)
                print("  [client] <- \(String(decoding: reply, as: UTF8.self))")
            }
            // a larger frame to prove multi-record framing
            let big = Data(repeating: 0xAB, count: 200_000)
            try await sendFrame(c, big)
        }
        // The host only echoes 3 frames; the big one is just sent to prove send path for >1 TLS record.
        let ok = s.expectSuccess
        print(ok ? "  RESULT: SUCCESS (mutual TLS 1.3 + pinned SPKI, frames exchanged)" :
                   "  RESULT: UNEXPECTED SUCCESS (should have been rejected)")
        return ok
    } catch {
        print("  connection/exchange failed: \(error)")
        let ok = !s.expectSuccess
        print(ok ? "  RESULT: REJECTED as expected" : "  RESULT: UNEXPECTED FAILURE")
        return ok
    }
}

// MARK: - Main

let host = try DeviceCredentials.generate(commonName: "tether-host")
let client = try DeviceCredentials.generate(commonName: "tether-client")
let rogue = try DeviceCredentials.generate(commonName: "tether-rogue")
print("host   cert \(host.certificateDER.count) B, SPKI sha256 = \(host.spkiFingerprint.hex)")
print("client cert \(client.certificateDER.count) B, SPKI sha256 = \(client.spkiFingerprint.hex)")
print("(fingerprints are exchanged in-process, simulating the QR pairing step)")

var allOK = true
for strategy in IdentityStrategy.allCases {
    let scenarios = [
        Scenario(label: "good pins", strategy: strategy, host: host, client: client,
                 hostPinsClient: client.spkiFingerprint, clientPinsHost: host.spkiFingerprint, expectSuccess: true),
        Scenario(label: "client has WRONG host pin", strategy: strategy, host: host, client: client,
                 hostPinsClient: client.spkiFingerprint, clientPinsHost: rogue.spkiFingerprint, expectSuccess: false),
        Scenario(label: "host has WRONG client pin", strategy: strategy, host: host, client: client,
                 hostPinsClient: rogue.spkiFingerprint, clientPinsHost: host.spkiFingerprint, expectSuccess: false),
    ]
    for s in scenarios { allOK = await run(s) && allOK }
}
print("\nOVERALL: \(allOK ? "ALL SCENARIOS BEHAVED AS EXPECTED" : "SOME SCENARIOS FAILED")")
exit(allOK ? 0 : 1)
