#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
#if canImport(TetherClient)
import TetherClient
#endif
import TetherCore
import TetherTransport
@testable import TetherHost

/// A short socket path under `/tmp`: a temporary root is too deep for `sun_path`.
func shortSocketPath() -> String {
    "/tmp/tth-\(UUID().uuidString.prefix(8).lowercased()).sock"
}

/// A server on a fresh root and a short socket, with argv run as is (no login shell in tests). The server is
/// stopped (socket removed) and the registry shut down (children reaped) after `body`, even when it throws.
@discardableResult
func withServer<T>(settings: HostSettings? = nil, killGrace: Duration = SessionRegistry.defaultKillGrace,
                   allowedUID: uid_t = getuid(), bulkWindow: Int = TSPServerConfiguration.defaultBulkWindow,
                   _ body: (TSPServer, SessionRegistry, HostStorage) async throws -> T) async throws -> T {
    try await withTempRoot { root in
        try await withServer(root: root, settings: settings, killGrace: killGrace, allowedUID: allowedUID,
                             bulkWindow: bulkWindow, body)
    }
}

@discardableResult
func withServer<T>(root: URL, settings: HostSettings? = nil, killGrace: Duration = SessionRegistry.defaultKillGrace,
                   allowedUID: uid_t = getuid(), bulkWindow: Int = TSPServerConfiguration.defaultBulkWindow,
                   _ body: (TSPServer, SessionRegistry, HostStorage) async throws -> T) async throws -> T {
    try await withRegistry(root: root, settings: settings, killGrace: killGrace) { registry, storage in
        let configuration = TSPServerConfiguration(socketPath: shortSocketPath(), hostID: "testhost",
                                                   hostVersion: "1.5.0-test", hostName: "Test Mac",
                                                   allowedUID: allowedUID,
                                                   launch: { $0 }, bulkWindow: bulkWindow)
        let server = TSPServer(registry: registry, configuration: configuration)
        try await server.start()
        do {
            let result = try await body(server, registry, storage)
            await server.stop()
            #expect(!FileManager.default.fileExists(atPath: server.socketPath), "socket removed on stop")
            return result
        } catch {
            await server.stop()
            throw error
        }
    }
}

// Records `HostConnection` events: the client is Apple-only.
#if canImport(Network)
/// Every event of a `HostConnection`, recorded in order.
actor EventLog {
    private(set) var events: [ClientEvent] = []
    private var drain: Task<Void, Never>?

    init(_ connection: HostConnection) {
        let stream = connection.events
        Task { await self.start(stream) }
    }

    private func start(_ stream: AsyncStream<ClientEvent>) {
        drain = Task {
            for await event in stream {
                self.append(event)
            }
        }
    }

    private func append(_ event: ClientEvent) {
        events.append(event)
    }

    var count: Int { events.count }

    /// Waits for the first event at or after `start` that `match` accepts; returns its index and value.
    @discardableResult
    func wait<T: Sendable>(_ what: String, after start: Int = 0, timeout: Duration = .seconds(15),
                           _ match: (ClientEvent) -> T?) async throws -> (index: Int, value: T) {
        let deadline = SuspendingClock.now + timeout
        var index = start
        while true {
            while index < events.count {
                if let value = match(events[index]) { return (index, value) }
                index += 1
            }
            guard SuspendingClock.now < deadline else { throw TimedOut(description: "timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The rendered byte stream of `session` from the first offset seen, restarted at each `SnapshotBegin`.
    /// Checks that every `Replay`/`Output` event continues the stream exactly.
    func rendered(_ session: WireID) -> (start: UInt64, bytes: Data) {
        var start: UInt64?
        var bytes = Data()
        for event in events {
            switch event {
            case .snapshotBegin(let begin) where begin.sessionID == session:
                start = begin.snapSeq
                bytes = Data()
            case .replay(let id, let seq, let data) where id == session, .output(let id, let seq, let data) where id == session:
                if start == nil { start = seq }
                #expect(seq == start! + UInt64(bytes.count), "rendered bytes are contiguous")
                bytes.append(data)
            default:
                break
            }
        }
        return (start ?? 0, bytes)
    }

    func text(_ session: WireID) -> String {
        String(decoding: rendered(session).bytes, as: UTF8.self)
    }

    func stop() {
        drain?.cancel()
    }
}

/// A connected `HostConnection` with its event log; disconnected after `body`.
func withClient<T>(_ server: TSPServer, _ body: (HostConnection, EventLog, Welcome) async throws -> T) async throws -> T {
    let client = HostConnection(appVersion: "1.5.0-test")
    let log = EventLog(client)
    let welcome = try await client.connect(socketPath: server.socketPath)
    do {
        let result = try await body(client, log, welcome)
        await client.disconnect()
        await log.stop()
        return result
    } catch {
        await client.disconnect()
        await log.stop()
        throw error
    }
}
#endif

/// A TSP client without `HostConnection`: raw frames, reads at the test's pace.
final class RawClient: @unchecked Sendable {
    let socket: UnixSocketConnection
    private var decoder = FrameDecoder()

    init(_ path: String) throws {
        socket = try UnixSocketConnection.connect(path: path)
    }

    func send(_ message: TSPMessage) {
        socket.send(try! message.encodedFrame())
    }

    func sendRaw(_ bytes: [UInt8]) {
        socket.send(Data(bytes))
    }

    /// The next message; `nil` at EOF.
    func receive() async throws -> TSPMessage? {
        while true {
            if let message = try decoder.next() { return message }
            guard let data = await socket.read() else { return nil }
            decoder.append(data)
        }
    }

    /// Messages until `stop` holds for one (included), or EOF.
    func receive(until stop: (TSPMessage) -> Bool) async throws -> [TSPMessage] {
        var out: [TSPMessage] = []
        while let message = try await receive() {
            out.append(message)
            if stop(message) { break }
        }
        return out
    }

    /// Sends `Hello` and returns `Welcome`.
    func hello(resume: [ResumeCursor] = []) async throws -> Welcome {
        send(.hello(Hello(protoMin: 1, protoMax: 1, deviceID: "local", appVersion: "raw", resume: resume)))
        guard case .welcome(let welcome) = try await receive() else {
            throw TimedOut(description: "no Welcome")
        }
        return welcome
    }

    func close() {
        socket.close()
    }
}

/// Deterministic RNG for the random detach loop.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The journal's bytes `from..<to`, once a flush has covered `to`.
func journalBytes(_ storage: HostStorage, _ id: WireID, from: UInt64, to: UInt64) async throws -> Data {
    try await waitUntil("journal flush up to \(to)") {
        let meta = try readMetaFile(storage, id)
        return meta.journalStartSeq <= from && meta.journalStartSeq + storage.journalSize(id) >= to
    }
    let meta = try readMetaFile(storage, id)
    let journal = try Data(contentsOf: storage.journalURL(id))
    let lower = Int(from - meta.journalStartSeq)
    let upper = Int(to - meta.journalStartSeq)
    return journal.subdata(in: lower..<upper)
}

func metricLines(_ storage: HostStorage) -> [[String: Any]] {
    guard let text = try? String(contentsOf: storage.metricsURL, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}
