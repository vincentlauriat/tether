#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
import TetherCore
import TetherTransport
@testable import TetherClient

struct TimedOut: Error {}

/// A scripted host on a real Unix socket, built from TetherTransport and TetherCore only.
final class FakeHost: @unchecked Sendable {
    let path = "/tmp/tth-\(UUID().uuidString.prefix(8).lowercased()).sock"
    let listener: UnixSocketListener
    private var iterator: AsyncStream<UnixSocketConnection>.Iterator
    private(set) var peer: UnixSocketConnection?
    private var decoder = FrameDecoder()

    init() throws {
        listener = try UnixSocketListener(path: path)
        iterator = listener.connections.makeAsyncIterator()
    }

    /// Accepts the next peer (a reconnect replaces the previous one).
    func accept() async throws {
        peer?.close()
        guard let next = await iterator.next() else { throw TimedOut() }
        peer = next
        decoder = FrameDecoder()
    }

    /// The next message, or `nil` at EOF.
    func receive() async throws -> TSPMessage? {
        guard let peer else { return nil }
        while true {
            if let message = try decoder.next() { return message }
            guard let data = await peer.read() else { return nil }
            decoder.append(data)
        }
    }

    func send(_ message: TSPMessage) async throws {
        try await peer?.write(message.encodedFrame())
    }

    func sendRaw(_ bytes: [UInt8]) async throws {
        try await peer?.write(Data(bytes))
    }

    func welcome(sessions: [SessionInfo] = []) -> TSPMessage {
        .welcome(Welcome(proto: 1, hostID: "fakehost", hostVersion: "9.9", sessions: sessions, evSeq: 0))
    }

    func stop() {
        peer?.close()
        listener.stop()
    }
}

/// Waits for the first event matching `match`.
func next<T: Sendable>(_ events: AsyncStream<ClientEvent>, timeout: Duration = .seconds(5),
                       _ match: @escaping @Sendable (ClientEvent) -> T?) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask {
            for await event in events {
                if let value = match(event) { return value }
            }
            return nil
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw TimedOut()
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() ?? nil else { throw TimedOut() }
        return value
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct HostConnectionTests {
    @Test func dialsTheTSPPortByDefault() async {
        let connection = HostConnection()
        #expect(connection.port == TetherConstants.tspPort)
        #expect(await connection.transportIdentity.port == 7341)
    }

    @Test func helloCarriesVersionsAndTheLocalDevice() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection(appVersion: "1.2.3")
        async let welcome = client.connect(socketPath: host.path)
        try await host.accept()
        guard case .hello(let hello) = try await host.receive() else {
            Issue.record("first frame is not Hello")
            return
        }
        #expect(hello.protoMin == 1 && hello.protoMax == 1)
        #expect(hello.deviceID == "local")
        #expect(hello.appVersion == "1.2.3")
        #expect(hello.resume.isEmpty)
        #expect(hello.evAck == nil)
        try await host.send(host.welcome())
        #expect(try await welcome.hostID == "fakehost")
        await client.disconnect()
    }

    @Test func approvalsArriveAsEventsAndAnswersGoOut() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection()
        let rid = WireID.makeV7()
        let sid = WireID.makeV7()
        let answer = ApprovalAnswer(requestID: rid, nonce: Base64URLBytes([1, 2]), decision: .approve, sessionID: sid)
        await #expect(throws: HostConnectionError.notConnected) { try await client.answerApproval(answer) }
        async let welcome = client.connect(socketPath: host.path)
        try await host.accept()
        _ = try await host.receive()
        try await host.send(host.welcome())
        _ = try await welcome
        let request = ApprovalRequest(requestID: rid, sessionID: sid, nonce: Base64URLBytes([1, 2]), tool: "Bash",
                                      summary: "ls", createdAt: 1, expiresAt: 2)
        try await host.send(.approvalRequest(request))
        #expect(try await next(client.events) { if case .approvalRequest(let r) = $0 { r } else { nil } } == request)
        try await client.answerApproval(answer)
        #expect(try await host.receive() == .approvalAnswer(answer))
        let resolved = ApprovalResolved(requestID: rid, sessionID: sid, outcome: .approved, at: 3, resolvedBy: "local")
        try await host.send(.approvalResolved(resolved))
        #expect(try await next(client.events) { if case .approvalResolved(let r) = $0 { r } else { nil } } == resolved)
        try await client.setSessionFocus(sid, focused: true)
        guard case .hostSessionFocus(let focus)? = try await host.receive() else {
            Issue.record("no host.session_focus")
            return
        }
        #expect(focus.sessionID == sid && focus.focused)
        await client.disconnect()
    }

    @Test func listDevicesAsksTheHostAndFailsOnError() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection()
        await #expect(throws: HostConnectionError.notConnected) { try await client.listDevices() }
        async let welcome = client.connect(socketPath: host.path)
        try await host.accept()
        _ = try await host.receive()
        try await host.send(host.welcome())
        _ = try await welcome

        async let listed = client.listDevices()
        guard case .hostDeviceList(let request)? = try await host.receive() else {
            Issue.record("no host.device_list")
            return
        }
        let phone = PairedDeviceInfo(deviceID: "phone", name: "iPhone", pairedAt: 1)
        try await host.send(.hostDevices(HostDevices(requestID: request.requestID, devices: [phone])))
        #expect(try await listed == [phone])

        let refused = Task { try await client.listDevices() }
        guard case .hostDeviceList(let second)? = try await host.receive() else {
            Issue.record("no second host.device_list")
            return
        }
        let error = ProtocolError(code: TetherError.internalError.wireCode, message: "pairing is not running",
                                  fatal: false, ref: second.requestID.string)
        try await host.send(.error(error))
        await #expect(throws: HostConnectionError.rejected(error)) { try await refused.value }
        await client.disconnect()
    }

    /// Delete waits for the host's verdict: `SessionUpdate{removed}` or `not_found` end it, a dropped connection or
    /// a silent host fails it (the iOS in-flight guard and failure alert rely on this).
    @Test func removeSessionWaitsForTheHost() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection()
        await #expect(throws: HostConnectionError.notConnected) { try await client.removeSession(WireID.makeV7()) }
        async let welcome = client.connect(socketPath: host.path)
        try await host.accept()
        _ = try await host.receive()
        try await host.send(host.welcome())
        _ = try await welcome

        // Removed: two concurrent calls on the same session both end on the one update.
        let id = WireID.makeV7()
        let first = Task { try await client.removeSession(id) }
        let second = Task { try await client.removeSession(id) }
        for _ in 0..<2 {
            guard case .sessionRemove(let remove)? = try await host.receive() else {
                Issue.record("no SessionRemove")
                return
            }
            #expect(remove.sessionID == id)
        }
        try await host.send(.sessionUpdate(SessionUpdate(sessionID: id, removed: true)))
        try await first.value
        try await second.value

        // Already gone: `session.not_found` with the session id as `ref` counts as done.
        let gone = WireID.makeV7()
        let raced = Task { try await client.removeSession(gone) }
        _ = try await host.receive()
        try await host.send(.error(ProtocolError(code: TetherError.sessionNotFound.wireCode,
                                                 message: "no live session with this id", fatal: false,
                                                 ref: gone.string)))
        try await raced.value

        // A host that never answers: timedOut.
        await #expect(throws: HostConnectionError.timedOut) {
            try await client.removeSession(WireID.makeV7(), timeout: .milliseconds(200))
        }
        _ = try await host.receive()

        // The connection ends first: connectionClosed.
        let dropped = Task { try await client.removeSession(WireID.makeV7()) }
        _ = try await host.receive()
        host.peer?.close()
        await #expect(throws: HostConnectionError.connectionClosed) { try await dropped.value }
        await client.disconnect()
    }

    @Test func pairingRequestsWaitForTheirAnswers() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection()
        await #expect(throws: HostConnectionError.notConnected) { try await client.issuePairingCode() }
        async let welcome = client.connect(socketPath: host.path)
        try await host.accept()
        _ = try await host.receive()
        try await host.send(host.welcome())
        _ = try await welcome

        async let issued = client.issuePairingCode()
        guard case .hostPairingIssue(let issue)? = try await host.receive() else {
            Issue.record("no host.pairing_issue")
            return
        }
        let answer = HostPairingIssued(requestID: issue.requestID, uri: "tether://pair?v=1", expiresAt: 42)
        try await host.send(.hostPairingIssued(answer))
        #expect(try await issued == answer)

        async let cancelled: Void = client.cancelPairingCode()
        guard case .hostPairingCancel(let cancel)? = try await host.receive() else {
            Issue.record("no host.pairing_cancel")
            return
        }
        try await host.send(.hostOK(cancel))
        try await cancelled

        async let revoked: Void = client.revokeDevice("phone")
        guard case .hostDeviceRevoke(let revoke)? = try await host.receive() else {
            Issue.record("no host.device_revoke")
            return
        }
        #expect(revoke.deviceID == "phone")
        try await host.send(.hostOK(HostRequest(requestID: revoke.requestID)))
        try await revoked

        let pending = Task { try await client.revokeDevice("tablet") }
        _ = try await host.receive()
        await client.disconnect()
        await #expect(throws: HostConnectionError.connectionClosed) { try await pending.value }
    }

    @Test func incompatibleHostRejectsTheConnect() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection()
        let path = host.path
        let welcome = Task { try await client.connect(socketPath: path) }
        try await host.accept()
        _ = try await host.receive()
        let refusal = ProtocolError(.incompatible, message: "no common version")
        try await host.send(.error(refusal))
        host.peer?.close()
        await #expect(throws: HostConnectionError.rejected(refusal)) { _ = try await welcome.value }
    }

    @Test func reconnectResumesCursorsAndResendsUnackedInput() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection()
        let session = WireID.makeV7()
        let events = client.events

        async let first = client.connect(socketPath: host.path)
        try await host.accept()
        _ = try await host.receive()
        try await host.send(host.welcome())
        _ = try await first

        try await client.attach(session, from: 0)
        #expect(try await host.receive() == .attach(Attach(sessionID: session, fromOutSeq: 0, inNext: 0)))
        try await host.send(.inputAck(InputAck(sessionID: session, inNext: 0)))
        try await host.send(.replay(DataFrame(sessionID: session, seq: 0, bytes: Data("hello".utf8))))
        _ = try await next(events) { if case .replay(_, 0, let bytes) = $0, bytes == Data("hello".utf8) { true } else { nil } }

        await client.send(input: Data("ab".utf8), to: session)
        #expect(try await host.receive() == .input(DataFrame(sessionID: session, seq: 0, bytes: Data("ab".utf8))))

        // An overlapping frame renders only its new suffix.
        try await host.send(.output(DataFrame(sessionID: session, seq: 3, bytes: Data("lo world".utf8))))
        let fresh = try await next(events) { if case .output(_, let seq, let bytes) = $0 { (seq, bytes) } else { nil } }
        #expect(fresh.0 == 5 && fresh.1 == Data(" world".utf8))
        #expect(await client.renderedOffset(session) == 11)

        await client.disconnect()
        while try await host.receive() != nil {}  // Acks in flight, then EOF.

        async let second = client.reconnect()
        try await host.accept()
        guard case .hello(let hello) = try await host.receive() else {
            Issue.record("first frame after reconnect is not Hello")
            return
        }
        #expect(hello.resume == [ResumeCursor(sessionID: session, outAck: 11, inNext: 0)])
        try await host.send(host.welcome())
        _ = try await second
        // The host had applied "a" only: the client resends from in_seq 1.
        try await host.send(.inputAck(InputAck(sessionID: session, inNext: 1)))
        #expect(try await host.receive() == .input(DataFrame(sessionID: session, seq: 1, bytes: Data("b".utf8))))
        #expect(await client.unackedInputCount(session) == 1)
        try await host.send(.inputAck(InputAck(sessionID: session, inNext: 2)))
        _ = try await next(events) { if case .inputAck(let ack) = $0, ack.inNext == 2 { true } else { nil } }
        #expect(await client.unackedInputCount(session) == 0)

        // New input continues the numbering.
        await client.send(input: Data("c".utf8), to: session)
        #expect(try await host.receive() == .input(DataFrame(sessionID: session, seq: 2, bytes: Data("c".utf8))))
        await client.disconnect()
    }

    /// The Inbox history (epic-multi-agent-cockpit story 3): a resume asks the host for the events after the last one
    /// seen; before any event it asks from 0.
    @Test func reconnectAsksForTheEventsAfterTheLastOneSeen() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection()
        let events = client.events
        #expect(await client.eventAck == 0)
        async let first = client.connect(socketPath: host.path)
        try await host.accept()
        _ = try await host.receive()
        try await host.send(host.welcome())
        _ = try await first
        let event = AgentEvent(eventID: WireID.makeV7(), sessionID: nil, agentKind: .claudeCode, kind: .other, at: 1)
        try await host.send(.event(EventMessage(evSeq: 41, event: event)))
        _ = try await next(events) { if case .event(let e) = $0, e.evSeq == 41 { true } else { nil } }
        #expect(await client.lastEventSeq == 41)
        #expect(await client.eventAck == 42)
        await client.disconnect()
        while try await host.receive() != nil {}

        async let second = client.reconnect()
        try await host.accept()
        guard case .hello(let hello) = try await host.receive() else {
            Issue.record("first frame after reconnect is not Hello")
            return
        }
        #expect(hello.evAck == 42)
        try await host.send(host.welcome())
        _ = try await second
        await client.disconnect()
    }

    @Test func malformedFrameClosesTheConnection() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection()
        let events = client.events
        async let welcome = client.connect(socketPath: host.path)
        try await host.accept()
        _ = try await host.receive()
        try await host.send(host.welcome())
        _ = try await welcome

        // length 1 < 2: frame.malformed.
        try await host.sendRaw([0, 0, 0, 1, 0])
        _ = try await next(events) { $0 == .disconnected ? true : nil }
        #expect(await client.isConnected == false)
        #expect(try await host.receive() == nil, "the client closed without sending anything")
    }

    @Test func outputPastTheRenderedOffsetClosesTheConnection() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection()
        let events = client.events
        let session = WireID.makeV7()
        async let welcome = client.connect(socketPath: host.path)
        try await host.accept()
        _ = try await host.receive()
        try await host.send(host.welcome())
        _ = try await welcome
        try await client.attach(session, from: 0)
        _ = try await host.receive()
        try await host.send(.output(DataFrame(sessionID: session, seq: 100, bytes: Data("x".utf8))))
        _ = try await next(events) { $0 == .disconnected ? true : nil }
        #expect(await client.gapCount == 1)
    }

    @Test func outputIsAckedPeriodically() async throws {
        let host = try FakeHost()
        defer { host.stop() }
        let client = HostConnection()
        let session = WireID.makeV7()
        async let welcome = client.connect(socketPath: host.path)
        try await host.accept()
        _ = try await host.receive()
        try await host.send(host.welcome())
        _ = try await welcome
        try await client.attach(session, from: 0)
        _ = try await host.receive()
        try await host.send(.replay(DataFrame(sessionID: session, seq: 0, bytes: Data("12345".utf8))))
        #expect(try await host.receive() == .ack(Ack(sessionID: session, outAck: 5)))
        await client.disconnect()
    }
}
