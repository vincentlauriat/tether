import Foundation
import Testing
import TetherCore
@testable import TetherHost

/// A peer that sends requests but never reads their answers cannot grow the host's control queue without bound:
/// the connection is closed once its unread control frames pass `ConnectionActor.maxQueuedControlBytes`.
@Suite struct ControlBacklogTests {
    /// Pings sent in one burst: their `Pong`s exceed the 1 MiB limit plus the socket buffers.
    static let flood = 80_000

    @Test func aPeerThatStopsReadingIsClosed() async throws {
        try await withServer { server, _, _ in
            let client = try RawClient(server.socketPath)
            defer { client.close() }
            _ = try await client.hello()
            #expect(await server.openConnections().count == 1)

            var frames = Data()
            for id in 0..<Self.flood {
                frames.append(try TSPMessage.ping(Ping(id: UInt64(id), sentAt: 0)).encodedFrame())
            }
            client.socket.send(frames)
            // The writer gets stuck on the full socket; the peer keeps asking. Once the writer has been stuck for the
            // stall grace, the next answer queued past 1 MiB closes the connection.
            var id = UInt64(Self.flood)
            try await waitUntil("the host closes the connection", timeout: .seconds(30)) {
                id += 1
                client.send(.ping(Ping(id: id, sentAt: 0)))
                try await Task.sleep(for: .milliseconds(100))
                return await server.openConnections().isEmpty
            }
            // Nothing else closes a local connection that sends only valid frames (no liveness on the Unix socket).
            let pong = try TSPMessage.pong(Pong(echoing: Ping(id: 0, sentAt: 0))).encodedFrame().count
            #expect(Self.flood * pong > ConnectionActor.maxQueuedControlBytes, "the flood's answers exceed the limit")
        }
    }

    @Test func aPeerThatReadsKeepsItsConnection() async throws {
        try await withServer { server, _, _ in
            let client = try RawClient(server.socketPath)
            defer { client.close() }
            _ = try await client.hello()
            var frames = Data()
            for id in 0..<Self.flood {
                frames.append(try TSPMessage.ping(Ping(id: UInt64(id), sentAt: 0)).encodedFrame())
            }
            client.socket.send(frames)
            var pongs = 0
            while pongs < Self.flood, let message = try await client.receive() {
                if case .pong = message { pongs += 1 }
            }
            #expect(pongs == Self.flood, "every Pong arrived")
            #expect(await server.openConnections().count == 1)
        }
    }

    /// A slow but reading peer is never cut: a `Hello` sent well after accept, a replay of more than 1 MiB of events,
    /// and pauses of 1.5 s between reads that stall the host's writes, while it keeps asking (`Ping`).
    @Test func aSlowReaderWithABigReplayKeepsItsConnection() async throws {
        try await withAgentHost { host in
            let pad = String(repeating: "x", count: 700)
            for _ in 0..<6_000 {
                await host.bridge.log.append(AgentEvent(eventID: WireID.makeV7(), sessionID: nil, agentKind: .claudeCode,
                                                        kind: .notification, at: 0, attrs: ["pad": .string(pad)]))
            }
            let client = try RawClient(host.server.socketPath)
            defer { client.close() }
            try await Task.sleep(for: .milliseconds(1_500))
            client.send(.hello(Hello(protoMin: 1, protoMax: 1, deviceID: "local", appVersion: "raw", evAck: 1)))
            var events = 0
            var frames = 0
            var bytes = 0
            while events < 5_999, let message = try await client.receive() {
                frames += 1
                if case .event(let event) = message {
                    events += 1
                    bytes += event.attrs?.description.utf8.count ?? 0
                }
                // A pause long enough to stall the host's write on full socket buffers, then a request: its answer is
                // queued while that write has been in flight for over a second.
                if frames.isMultiple(of: 1_000) {
                    try await Task.sleep(for: .milliseconds(1_500))
                    client.send(.ping(Ping(id: UInt64(frames), sentAt: 0)))
                }
            }
            #expect(events == 5_999, "the whole replay arrived")
            #expect(bytes > ConnectionActor.maxQueuedControlBytes, "the replay is past the limit")
            #expect(await host.server.openConnections().count == 1, "the slow reader is still connected")
        }
    }
}
