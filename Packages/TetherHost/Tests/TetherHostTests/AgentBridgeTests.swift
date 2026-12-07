#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
#if canImport(OSLog)
import OSLog
#endif
import Testing
import TetherCore
import TetherTransport
@testable import TetherHost

/// E03 story 1: Claude Code hooks posted over real HTTP on an ephemeral loopback port become one agent state per
/// session, broadcast over TSP and logged to `events.jsonl`.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct AgentBridgeTests {}

private actor HandledRequests {
    private(set) var count = 0
    func record() { count += 1 }
}

// MARK: - AC 2 and AC 8: loopback listener, bearer token, no decision

extension AgentBridgeTests {
    @Suite struct ListenerTests {
        @Test func missingOrWrongTokenGets401() async throws {
            try await withAgentHost { host in
                let session = try await host.catSession()
                // The altered last character must differ from the real one: a fixed "0" is the real token 1 time in 16.
                let last = host.token.value.last == "0" ? "1" : "0"
                for token in [nil, "wrong", String(host.token.value.dropLast()) + last, host.token.value + "0"] {
                    let result = try await hookRequest(socket: host.socket, token: token, session: session.id.string,
                                                       body: RecordedPayloads.userPromptSubmit)
                    #expect(result.status == 401, "token \(token ?? "none")")
                    #expect(result.body.isEmpty)
                }
                // A token sent without the `Bearer ` scheme is not accepted either.
                let bare = try await hookRequest(socket: host.socket, token: nil, session: session.id.string,
                                                 body: RecordedPayloads.userPromptSubmit, authorization: host.token.value)
                #expect(bare.status == 401)
                #expect(await session.agentState == nil, "a rejected request changes nothing")
                #expect(host.eventLines().isEmpty)
            }
        }

        @Test func everyOtherFailureIs200WithAnEmptyBody() async throws {
            try await withAgentHost { host in
                let session = try await host.catSession()
                let cases: [(String, String, Data)] = [
                    (HookListener.eventPath, "POST", Data("not json".utf8)),
                    (HookListener.eventPath, "POST", Data("[1,2]".utf8)),
                    (HookListener.eventPath, "POST", Data("{\"no_hook_event_name\":1}".utf8)),
                    ("/v1/claude/unknown", "POST", RecordedPayloads.stop),
                    ("/", "POST", RecordedPayloads.stop),
                    (HookListener.eventPath, "GET", Data()),
                    (HookListener.eventPath, "PUT", RecordedPayloads.stop),
                ]
                for (path, method, body) in cases {
                    let result = try await hookRequest(socket: host.socket, path: path, method: method,
                                                       token: host.token.value, session: session.id.string, body: body)
                    #expect(result.status == 200, "\(method) \(path)")
                    #expect(result.body.isEmpty && result.contentLength == "0", "\(method) \(path)")
                }
                #expect(await session.agentState == nil)
                #expect(host.eventLines().isEmpty)
            }
        }

        @Test func oversizedBodyIsDrainedAndAnswered200() async throws {
            let token = HookToken.random()
            let listener = HookListener(socketPath: shortSocketPath(), token: token, maxBodyBytes: 64) { _ in
                Issue.record("an oversized body must not reach the handler")
                return nil
            }
            try await listener.start()
            let result = try await hookRequest(socket: listener.socketPath, token: token.value, session: nil,
                                               body: RecordedPayloads.postToolUse)
            #expect(result.status == 200 && result.body.isEmpty)
            await listener.stop()
        }

        @Test func permissionRequestGetsNoDecisionAtOnce() async throws {
            try await withAgentHost { host in
                let session = try await host.catSession()
                let start = SuspendingClock.now
                let result = try await host.post(RecordedPayloads.permissionRequest, session: session.id,
                                                 path: HookListener.permissionPath)
                let elapsed = SuspendingClock.now - start
                #expect(result.status == 200 && result.body.isEmpty && result.contentLength == "0")
                #expect(elapsed < .seconds(1), "answered at once, took \(elapsed)")
                #expect(await session.agentState == .waitingForApproval)
                // Unknown session on the permission route: no decision, nothing hosted changes.
                let other = try await host.post(RecordedPayloads.permissionRequest, session: WireID.makeV7(),
                                                path: HookListener.permissionPath)
                #expect(other.status == 200 && other.body.isEmpty)
                let missing = try await host.post(RecordedPayloads.permissionRequest, session: nil,
                                                  path: HookListener.permissionPath)
                #expect(missing.status == 200 && missing.body.isEmpty)
            }
        }

        @Test func chunkedAndKeepAliveFramingAreUnderstood() async throws {
            try await withAgentHost { host in
                let session = try await host.catSession()
                let body = String(decoding: RecordedPayloads.userPromptSubmit, as: UTF8.self)
                let half = body.utf8.count / 2
                let first = String(body.utf8.prefix(half))!
                let second = String(body.utf8.dropFirst(half))!
                let chunked = "POST \(HookListener.eventPath) HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(host.token.value)\r\nX-Tether-Session: \(session.id.string)\r\n"
                    + "Content-Type: application/json\r\nTransfer-Encoding: chunked\r\nExpect: 100-continue\r\n\r\n"
                    + String(first.utf8.count, radix: 16) + "\r\n" + first + "\r\n"
                    + String(second.utf8.count, radix: 16) + "\r\n" + second + "\r\n0\r\n\r\n"
                let stop = String(decoding: RecordedPayloads.stop, as: UTF8.self)
                let keepAlive = "POST \(HookListener.eventPath) HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(host.token.value)\r\nX-Tether-Session: \(session.id.string)\r\n"
                    + "Content-Length: \(stop.utf8.count)\r\nConnection: close\r\n\r\n" + stop
                let answer = try await rawHTTP(socket: host.socket, chunked + keepAlive)
                #expect(answer.components(separatedBy: "HTTP/1.1 200 OK").count == 3, "\(answer)")
                #expect(answer.contains("HTTP/1.1 100 Continue"))
                #expect(await session.agentState == .idle, "prompt then stop folded in order")
                #expect(host.eventLines().map { $0["kind"] as? String } == ["prompt_submitted", "turn_finished"])

                // Garbage framing closes the connection; it never gets a 4xx/5xx.
                let garbage = try await rawHTTP(socket: host.socket, "NOT HTTP AT ALL\r\n\r\n")
                #expect(!garbage.contains("HTTP/1.1 4") && !garbage.contains("HTTP/1.1 5"))
            }
        }

        @Test func aWrongTokenIsRefusedOnTheHeadWithoutReadingTheBody() async throws {
            try await withAgentHost { host in
                // A head that announces 8 MiB and sends none of it: the 401 comes at once and the connection closes.
                let head = "POST \(HookListener.eventPath) HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer wrong\r\n"
                    + "Content-Length: \(8 * 1024 * 1024)\r\nExpect: 100-continue\r\n\r\n"
                let start = SuspendingClock.now
                let answer = try await rawHTTP(socket: host.socket, head, timeout: 5)
                #expect(SuspendingClock.now - start < .seconds(2), "answered on the head, not after a body or a timeout")
                #expect(answer.hasPrefix("HTTP/1.1 401 Unauthorized\r\n"), "\(answer)")
                #expect(!answer.contains("100 Continue"), "no body is invited")
                #expect(answer.lowercased().contains("connection: close"))
                #expect(host.eventLines().isEmpty)
            }
        }

        @Test func theSocketIsPrivateAndOnlyItsUIDIsServed() async throws {
            let token = HookToken.random()
            let handled = HandledRequests()
            // Its own folder: /tmp is shared with the listeners of suites running in parallel.
            let folder = "/tmp/tth-\(UUID().uuidString.prefix(8).lowercased())"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(atPath: folder) }
            let listener = HookListener(socketPath: folder + "/h.sock", token: token) { _ in
                await handled.record()
                return nil
            }
            try await listener.start()
            #expect(posixMode(URL(filePath: listener.socketPath)) & 0o777 == 0o600)
            // Bound in a private staging directory, then renamed into place: none is left behind.
            let staging = try FileManager.default.contentsOfDirectory(atPath: folder)
                .filter { $0.hasPrefix(".h") && $0.count == 8 }
            #expect(staging.isEmpty, "\(staging)")
            _ = try await hookRequest(socket: listener.socketPath, token: token.value, session: nil,
                                      body: RecordedPayloads.userPromptSubmit)
            #expect(await handled.count == 1, "the owner's uid is served")
            await listener.stop()
            #expect(!FileManager.default.fileExists(atPath: listener.socketPath), "stop removes the socket")
            _ = try? await hookRequest(socket: listener.socketPath, token: token.value, session: nil,
                                       body: RecordedPayloads.userPromptSubmit)
            #expect(await handled.count == 1, "closed after stop")

            // Another uid is closed before a byte is read.
            let foreign = HookListener(socketPath: shortSocketPath(), allowedUID: getuid() + 1, token: token) { _ in
                await handled.record()
                return nil
            }
            try await foreign.start()
            let start = SuspendingClock.now
            let answer = try await rawHTTP(socket: foreign.socketPath, "POST \(HookListener.eventPath) HTTP/1.1\r\n"
                + "Host: localhost\r\nAuthorization: Bearer \(token.value)\r\nContent-Length: 2\r\n\r\n{}")
            #expect(answer.isEmpty, "a foreign uid only sees the close")
            #expect(SuspendingClock.now - start < .seconds(2), "closed at once, not left open")
            try await waitUntil("the refusal is counted") { foreign.refusedForUID == 1 }
            #expect(await handled.count == 1)
            await foreign.stop()
        }

        @Test func anotherFileAtThePathIsNeverReplaced() async throws {
            let path = shortSocketPath()
            try Data("mine".utf8).write(to: URL(filePath: path))
            defer { unlink(path) }
            let listener = HookListener(socketPath: path, token: HookToken.random()) { _ in nil }
            await #expect(throws: HookListenerError.notASocket(path)) { try await listener.start() }
            #expect(try String(contentsOfFile: path, encoding: .utf8) == "mine")
            let long = "/tmp/" + String(repeating: "x", count: 120)
            await #expect(throws: HookListenerError.pathTooLong(long)) {
                try await HookListener(socketPath: long, token: HookToken.random()) { _ in nil }.start()
            }
        }

        @Test func connectionsPastTheLimitAreClosedAtAccept() async throws {
            let token = HookToken.random()
            let listener = HookListener(socketPath: shortSocketPath(), token: token, maxConnections: 4) { _ in nil }
            try await listener.start()
            // Four idle connections fill the listener; the fifth is closed at once.
            var idle: [UnixSocketConnection] = []
            for _ in 0..<4 { idle.append(try UnixSocketConnection.connect(path: listener.socketPath)) }
            try await Task.sleep(for: .milliseconds(200))
            let start = SuspendingClock.now
            let refused = try await rawHTTP(socket: listener.socketPath, "POST \(HookListener.eventPath) HTTP/1.1\r\n"
                + "Host: localhost\r\nAuthorization: Bearer \(token.value)\r\nConnection: close\r\nContent-Length: 2\r\n\r\n{}")
            #expect(refused.isEmpty, "\(refused)")
            #expect(SuspendingClock.now - start < .seconds(2), "closed at once, not left open")
            #expect(listener.refusedForLimit >= 1)
            // Closing one frees a place.
            idle.removeFirst().close()
            try await waitUntil("a place frees up") {
                let answer = try await rawHTTP(socket: listener.socketPath, "POST \(HookListener.eventPath) HTTP/1.1\r\n"
                    + "Host: localhost\r\nAuthorization: Bearer \(token.value)\r\nConnection: close\r\n"
                    + "Content-Length: 2\r\n\r\n{}")
                return answer.hasPrefix("HTTP/1.1 200")
            }
            for connection in idle { connection.close() }
            await listener.stop()
            #expect(HookListener.defaultMaxConnections == 32)
        }
    }
}

// MARK: - AC 2 and AC 3: the token lives in the key store and reaches sessions

extension AgentBridgeTests {
    @Suite struct TokenTests {
        @Test func tokenIsCreatedOnceInTheKeyStore() throws {
            let store = InMemoryKeyStore()
            let first = try HookToken.loadOrCreate(store: store)
            let second = try HookToken.loadOrCreate(store: store)
            #expect(first.value == second.value)
            #expect(first.value.count == 64 && first.value.allSatisfy { $0.isHexDigit && !$0.isUppercase })
            #expect(store.accounts == [HookToken.account])
            #expect(store.loadKey(account: HookToken.account)?.count == 32, "256 bits")
            #expect(HookToken.random().value != first.value)
            #expect("\(first)" == "HookToken(redacted)" && String(reflecting: first) == "HookToken(redacted)")
            #expect(first.authorizes("Bearer \(first.value)"))
            #expect(!first.authorizes("bearer \(first.value)") && !first.authorizes(nil) && !first.authorizes("Bearer "))
            #expect(HookToken.keychainService == "fr.lauriat.tether.hook" && HookToken.environmentKey == "TETHER_HOOK_TOKEN")
        }

        @Test func sessionsCarryTheHookEnvironment() async throws {
            try await withAgentHost { host in
                let session = try await host.registry.create(
                    argv: ["/bin/sh", "-c", "echo \"tok=$TETHER_HOOK_TOKEN sid=$TETHER_SESSION_ID sock=$TETHER_HOOK_SOCKET\"; cat"])
                try await waitForOutput(session,
                                        containing: "tok=\(host.token.value) sid=\(session.id.string) sock=\(host.socket)")
            }
        }

        @Test func noTokenMeansNoTokenVariable() async throws {
            try await withRegistry { registry, _ in
                let session = try await registry.create(
                    argv: ["/bin/sh", "-c", "echo \"tok=[${TETHER_HOOK_TOKEN-unset}] sock=[${TETHER_HOOK_SOCKET-unset}]\"; cat"],
                    environment: [HookToken.environmentKey: "leaked", SessionRegistry.hookSocketEnvironmentKey: "/tmp/leaked"])
                try await waitForOutput(session, containing: "tok=[unset] sock=[unset]")
            }
        }
    }
}

// MARK: - AC 4 and AC 5: payloads become AgentEvents and fold into one state

extension AgentBridgeTests {
    @Suite struct FoldingTests {
        @Test func everyRecordedPayloadBecomesItsEvent() async throws {
            try await withAgentHost { host in
                let session = try await host.catSession()
                let script: [(Data, String, EventKind, AgentStateName, [String: JSONValue])] = [
                    (RecordedPayloads.sessionStart, HookListener.eventPath, .sessionStarted, .idle,
                     ["source": .string("startup")]),
                    (RecordedPayloads.userPromptSubmit, HookListener.eventPath, .promptSubmitted, .working,
                     ["permission_mode": .string("default")]),
                    (RecordedPayloads.postToolUse, HookListener.eventPath, .toolFinished, .working,
                     ["tool": .string("Write")]),
                    (RecordedPayloads.permissionRequest, HookListener.permissionPath, .permissionRequested,
                     .waitingForApproval, ["tool": .string("Bash")]),
                    (RecordedPayloads.notification("permission_prompt"), HookListener.eventPath, .permissionRequested,
                     .waitingForApproval, ["notification_type": .string("permission_prompt")]),
                    (RecordedPayloads.postToolUse, HookListener.eventPath, .toolFinished, .working, [:]),
                    (RecordedPayloads.subagentStop, HookListener.eventPath, .subagentFinished, .working,
                     ["agent_type": .string("Explore")]),
                    (RecordedPayloads.notification("elicitation_dialog"), HookListener.eventPath, .inputNeeded,
                     .waitingForInput, [:]),
                    (RecordedPayloads.userPromptSubmit, HookListener.eventPath, .promptSubmitted, .working, [:]),
                    (RecordedPayloads.notification("auth_success"), HookListener.eventPath, .notification, .working, [:]),
                    (RecordedPayloads.stop, HookListener.eventPath, .turnFinished, .idle, [:]),
                    (RecordedPayloads.notification("idle_prompt"), HookListener.eventPath, .idleReminder, .idle, [:]),
                    (RecordedPayloads.taskCreated, HookListener.eventPath, .other, .idle,
                     ["hook_event": .string("TaskCreated")]),
                    (RecordedPayloads.sessionEnd, HookListener.eventPath, .sessionEnded, .done,
                     ["reason": .string("other")]),
                ]
                var expectedKinds: [String] = []
                for (index, (body, path, kind, state, attrs)) in script.enumerated() {
                    let result = try await host.post(body, session: session.id, path: path)
                    #expect(result.status == 200 && result.body.isEmpty)
                    #expect(await session.agentState == state, "step \(index): \(kind.rawValue)")
                    expectedKinds.append(kind.rawValue)
                    let replay = await host.bridge.log.replay(from: UInt64(index))
                    let event = try #require(replay.events?.first)
                    #expect(event.evSeq == UInt64(index) && event.kind == kind && event.sessionID == session.id)
                    #expect(event.agentKind == .claudeCode)
                    #expect(event.attrs?["agent_session_id"] == .string(RecordedPayloads.claudeSessionID))
                    for (key, value) in attrs {
                        #expect(event.attrs?[key] == value, "step \(index) attr \(key)")
                    }
                }
                let lines = host.eventLines()
                #expect(lines.map { $0["kind"] as? String } == expectedKinds)
                #expect(lines.map { ($0["ev_seq"] as? NSNumber)?.intValue } == Array(0..<script.count))
                #expect(await session.info.agentKind == .claudeCode)
            }
        }

        @Test func vendorTextNeverLeavesTheAdapter() throws {
            let bodies = [RecordedPayloads.userPromptSubmit, RecordedPayloads.postToolUse, RecordedPayloads.permissionRequest,
                          RecordedPayloads.notification("permission_prompt"), RecordedPayloads.stop,
                          RecordedPayloads.subagentStop]
            for body in bodies {
                let event = try #require(ClaudeAdapter.event(from: body, route: .event, sessionID: nil, at: Date()))
                let encoded = String(decoding: try JSONEncoder().encode(EventMessage(evSeq: 0, event: event)), as: UTF8.self)
                #expect(!encoded.contains(toolInputSentinel))
                for key in ["tool_input", "tool_response", "prompt", "last_assistant_message", "message",
                            "transcript_path", "cwd"] {
                    #expect(event.attrs[key] == nil, "\(key) leaked")
                }
            }
            let long = Data("{\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"\(String(repeating: "é", count: 400))\"}".utf8)
            let event = try #require(ClaudeAdapter.event(from: long, route: .event, sessionID: nil, at: Date()))
            guard case .string(let tool) = event.attrs["tool"] else { Issue.record("no tool"); return }
            #expect(tool.utf8.count == 256)
        }

        @Test func unknownSessionsAreObservedNotHosted() async throws {
            try await withAgentHost { host in
                let session = try await host.catSession()
                for header in [nil, "", "not-a-uuid", WireID.makeV7().string] as [String?] {
                    let result = try await hookRequest(socket: host.socket, token: host.token.value, session: header,
                                                       body: RecordedPayloads.userPromptSubmit)
                    #expect(result.status == 200 && result.body.isEmpty)
                }
                #expect(await session.agentState == nil, "the hosted session is untouched")
                #expect(await session.info.agentKind == nil)
                #expect(host.eventLines().isEmpty, "observed agents are not logged")
                #expect(await host.bridge.log.replay(from: nil).next == 0, "no ev_seq assigned")
                let observed = await host.bridge.observedAgents()
                #expect(observed.count == 1)
                #expect(observed.first?.agentSessionID == RecordedPayloads.claudeSessionID)
                #expect(observed.first?.count == 4 && observed.first?.lastKind == .promptSubmitted)
            }
        }

        @Test func exitedSessionsAreNoLongerHosted() async throws {
            try await withAgentHost { host in
                let session = try await host.registry.create(argv: ["/bin/sh", "-c", "read _"])
                try await host.post(RecordedPayloads.userPromptSubmit, session: session.id)
                #expect(await session.agentState == .working)
                try await session.write(Data("\n".utf8))
                _ = await session.waitForExit()
                #expect(await session.agentState == .done, "PTY exit folds to done")
                #expect(await session.info.agentState == .done)
                try await host.post(RecordedPayloads.sessionStart, session: session.id)
                #expect(await session.agentState == .done, "done for good once the PTY exited")
                #expect(await host.bridge.observedAgents().count == 1)
                #expect(host.eventLines().count == 1)
            }
        }
    }
}

// MARK: - AC 6: clients see state changes within 1 s; log, ring and replay

extension AgentBridgeTests {
    @Suite struct BroadcastTests {
        @Test func aConnectedClientGetsSessionUpdateAndEventWithin1s() async throws {
            try await withAgentHost { host in
                let session = try await host.catSession()
                let client = try RawClient(host.server.socketPath)
                defer { client.close() }
                let welcome = try await client.hello()
                #expect(welcome.evSeq == 0)

                let start = SuspendingClock.now
                try await host.post(RecordedPayloads.userPromptSubmit, session: session.id)
                var update: SessionUpdate?
                var event: EventMessage?
                while update == nil || event == nil {
                    guard let message = try await client.receive() else { break }
                    switch message {
                    case .sessionUpdate(let delta) where delta.agentState != nil: update = delta
                    case .event(let received): event = received
                    default: break
                    }
                }
                let elapsed = SuspendingClock.now - start
                #expect(elapsed < .seconds(1), "OKR-7 host side: took \(elapsed)")
                #expect(update?.sessionID == session.id && update?.agentState == .working)
                #expect(update?.agentKind == .claudeCode)
                #expect(event?.evSeq == welcome.evSeq && event?.kind == .promptSubmitted && event?.sessionID == session.id)

                // A new client lists the session with its agent state.
                let second = try RawClient(host.server.socketPath)
                defer { second.close() }
                let secondWelcome = try await second.hello()
                #expect(secondWelcome.evSeq == 1)
                let listed = secondWelcome.sessions.first { $0.sessionID == session.id }
                #expect(listed?.agentState == .working && listed?.agentKind == .claudeCode)
            }
        }

        @Test func helloEvAckReplaysOrFallsBackToSessionList() async throws {
            try await withAgentHost { host in
                let session = try await host.catSession()
                for body in [RecordedPayloads.sessionStart, RecordedPayloads.userPromptSubmit, RecordedPayloads.stop] {
                    try await host.post(body, session: session.id)
                }
                // ev_ack 1: events 1 and 2, then live ones, no duplicates.
                let client = try RawClient(host.server.socketPath)
                defer { client.close() }
                client.send(.hello(Hello(protoMin: 1, protoMax: 1, deviceID: "local", appVersion: "raw", evAck: 1)))
                guard case .welcome(let welcome) = try await client.receive() else { throw TimedOut(description: "no Welcome") }
                #expect(welcome.evSeq == 3)
                var seqs: [UInt64] = []
                let replayed = try await client.receive { message in
                    if case .event(let event) = message { seqs.append(event.evSeq) }
                    return seqs.count == 2
                }
                #expect(seqs == [1, 2], "\(replayed.map(\.type.name))")
                try await host.post(RecordedPayloads.userPromptSubmit, session: session.id)
                _ = try await client.receive { message in
                    if case .event(let event) = message { seqs.append(event.evSeq) }
                    return seqs.count == 3
                }
                #expect(seqs == [1, 2, 3])

                // ev_ack beyond the head (another host's cursor): a fresh SessionList instead.
                let stale = try RawClient(host.server.socketPath)
                defer { stale.close() }
                stale.send(.hello(Hello(protoMin: 1, protoMax: 1, deviceID: "local", appVersion: "raw", evAck: 99)))
                guard case .welcome = try await stale.receive() else { throw TimedOut(description: "no Welcome") }
                guard case .sessionList(let list) = try await stale.receive() else {
                    Issue.record("expected a SessionList after Welcome")
                    return
                }
                #expect(list.sessions.contains { $0.sessionID == session.id })
            }
        }

        @Test func ringKeepsTheLastEventsAndReplaysFromThem() async throws {
            try await withTempRoot { root in
                let storage = HostStorage(root: root)
                try storage.prepare()
                let log = AgentEventLog(storage: storage, ringCapacity: 5)
                #expect(await log.replay(from: nil) == .init(next: 0, events: []))
                #expect(await log.replay(from: 0) == .init(next: 0, events: []))
                for index in 0..<8 {
                    await log.append(Self.event(index))
                }
                #expect(await log.replay(from: 2).events == nil, "older than the ring")
                #expect(await log.replay(from: 3).events?.map(\.evSeq) == [3, 4, 5, 6, 7])
                #expect(await log.replay(from: 6).events?.map(\.evSeq) == [6, 7])
                #expect(await log.replay(from: 8).events == [])
                #expect(await log.replay(from: 9).events == nil, "newer than the head")
                #expect(AgentEventLog.defaultRingCapacity == 10_000)
                await log.close()
            }
        }

        @Test func eventsJsonlRotatesAndSeqSurvivesARestart() async throws {
            try await withTempRoot { root in
                let storage = HostStorage(root: root)
                try storage.prepare()
                let log = AgentEventLog(storage: storage, rotateBytes: 1024)
                for index in 0..<40 {
                    await log.append(Self.event(index))
                }
                await log.close()
                let current = try Data(contentsOf: storage.eventsURL)
                let rotated = try Data(contentsOf: storage.rotatedEventsURL)
                #expect(current.count <= 1024 && rotated.count <= 1024 && !current.isEmpty)
                #expect(posixMode(storage.eventsURL) == 0o600)
                #expect(AgentEventLog.defaultRotateBytes == 16 * 1024 * 1024)
                let lastLine = try #require(String(decoding: current, as: UTF8.self).split(separator: "\n").last)
                let object = try #require(try JSONSerialization.jsonObject(with: Data(lastLine.utf8)) as? [String: Any])
                #expect((object["ev_seq"] as? NSNumber)?.intValue == 39)
                #expect(object["kind"] as? String == "tool_finished" && object["event_id"] is String)

                let restarted = AgentEventLog(storage: storage)
                #expect(await restarted.replay(from: nil).next == 40, "ev_seq continues after a restart")
                #expect(await restarted.append(Self.event(40)).evSeq == 40)
                await restarted.close()
            }
        }

        static func event(_ index: Int) -> AgentEvent {
            AgentEvent(eventID: WireID.makeV7(), sessionID: WireID.makeV7(), agentKind: .claudeCode, kind: .toolFinished,
                       at: Int64(index), attrs: ["tool": .string("Bash")])
        }
    }
}

// MARK: - AC 7: hook-silent sessions

extension AgentBridgeTests {
    @Suite struct HookSilentTests {
        static let quick = HostSettings(hookSilentSeconds: 0.3)

        @Test func aWorkingSessionWithoutEventsIsMarkedThenCleared() async throws {
            try await withAgentHost(settings: Self.quick) { host in
                let session = try await host.catSession()
                let client = try RawClient(host.server.socketPath)
                defer { client.close() }
                _ = try await client.hello()
                try await host.post(RecordedPayloads.userPromptSubmit, session: session.id)
                try await waitUntil("hook-silent", timeout: .seconds(5)) { await session.isHookSilent }
                #expect(await session.info.hookSilent == true)
                let marked = try await client.receive { message in
                    if case .sessionUpdate(let update) = message { return update.hookSilent == true }
                    return false
                }
                #expect(!marked.isEmpty)

                try await host.post(RecordedPayloads.postToolUse, session: session.id)
                #expect(await !session.isHookSilent)
                #expect(await session.info.hookSilent == nil)
                _ = try await client.receive { message in
                    if case .sessionUpdate(let update) = message { return update.hookSilent == false }
                    return false
                }
                // Still working: the mark comes back after another silent threshold.
                try await waitUntil("hook-silent again", timeout: .seconds(5)) { await session.isHookSilent }
                // An event that leaves `working` clears it, and no timer runs while idle.
                try await host.post(RecordedPayloads.stop, session: session.id)
                #expect(await !session.isHookSilent)
                try await Task.sleep(for: .milliseconds(700))
                #expect(await !session.isHookSilent)
                #expect(await session.agentState == .idle)
            }
        }

        @Test func waitingSessionsAreNeverHookSilent() async throws {
            try await withAgentHost(settings: Self.quick) { host in
                let session = try await host.catSession()
                try await host.post(RecordedPayloads.permissionRequest, session: session.id,
                                    path: HookListener.permissionPath)
                try await Task.sleep(for: .milliseconds(700))
                #expect(await !session.isHookSilent)
                #expect(await session.agentState == .waitingForApproval)
            }
        }

        @Test func thresholdComesFromHostJSON() throws {
            let decoded = try JSONDecoder().decode(HostSettings.self, from: Data(
                #"{"hook_silent_seconds": 0.25, "hook_port": 7400, "prevent_idle_sleep": false}"#.utf8))
            #expect(decoded.hookSilentInterval == .milliseconds(250), "an earlier host.json with hook_port still reads")
            #expect(!decoded.preventIdleSleep)
            let defaults = try JSONDecoder().decode(HostSettings.self, from: Data("{}".utf8))
            #expect(defaults.hookSilentInterval == .seconds(60) && defaults.preventIdleSleep)
            #expect(HostSettings(hookSilentSeconds: -1).hookSilentInterval == .seconds(60))
            #expect(HostSettings(hookSilentSeconds: .nan).hookSilentInterval == .seconds(60))
        }
    }
}

// MARK: - AC 9: idle sleep follows agent states

extension AgentBridgeTests {
    @Suite struct PowerTests {
        @Test func assertionIsHeldWhileWorkingAndReleasedAfterTheGrace() async throws {
            let fake = FakeAssertion()
            let policy = IdleSleepPolicy(assertion: fake, releaseDelay: .milliseconds(300))
            try await withAgentHost(idleSleep: policy) { host in
                let first = try await host.catSession()
                let second = try await host.catSession()
                #expect(!policy.isHeld, "nothing working yet")
                try await host.post(RecordedPayloads.userPromptSubmit, session: first.id)
                #expect(policy.isHeld && fake.held && fake.acquires == 1)
                try await host.post(RecordedPayloads.permissionRequest, session: second.id,
                                    path: HookListener.permissionPath)
                try await host.post(RecordedPayloads.stop, session: first.id)
                try await Task.sleep(for: .milliseconds(500))
                #expect(fake.held, "second still waits for approval")
                try await host.post(RecordedPayloads.notification("idle_prompt"), session: second.id)
                #expect(fake.held, "released only after the grace")
                // Re-entering within the grace cancels the release.
                try await Task.sleep(for: .milliseconds(100))
                try await host.post(RecordedPayloads.userPromptSubmit, session: first.id)
                try await Task.sleep(for: .milliseconds(500))
                #expect(fake.held && fake.releases == 0 && fake.acquires == 1)
                try await host.post(RecordedPayloads.stop, session: first.id)
                try await waitUntil("release", timeout: .seconds(3)) { !fake.held }
                #expect(fake.releases == 1 && !policy.isHeld)

                // A working session whose PTY exits leaves the working set too.
                try await host.post(RecordedPayloads.userPromptSubmit, session: second.id)
                #expect(fake.held)
                await host.registry.kill(second.id)
                _ = await second.waitForExit()
                try await waitUntil("release after exit", timeout: .seconds(3)) { !fake.held }
            }
            #expect(IdleSleepPolicy.defaultReleaseDelay == .seconds(120))
        }

        #if os(macOS)
        @Test func theIOKitAssertionCanBeTakenAndReleased() {
            let assertion = IOPMIdleSleepAssertion()
            #expect(assertion.acquire())
            #expect(assertion.acquire(), "idempotent")
            assertion.release()
            assertion.release()
        }
        #endif
    }
}

// MARK: - AC 10: nothing secret is logged

extension AgentBridgeTests {
    @Suite struct SecrecyTests {
        @Test func neitherTheTokenNorToolInputReachLogsOrTheEventLog() async throws {
            let since = Date().addingTimeInterval(-1)
            var token = ""
            try await withAgentHost(settings: HostSettings(hookSilentSeconds: 0.2)) { host in
                token = host.token.value
                let session = try await host.catSession()
                let bodies: [(Data, String)] = [
                    (RecordedPayloads.sessionStart, HookListener.eventPath),
                    (RecordedPayloads.userPromptSubmit, HookListener.eventPath),
                    (RecordedPayloads.postToolUse, HookListener.eventPath),
                    (RecordedPayloads.permissionRequest, HookListener.permissionPath),
                    (RecordedPayloads.notification("permission_prompt"), HookListener.eventPath),
                    (RecordedPayloads.stop, HookListener.eventPath),
                    (RecordedPayloads.subagentStop, HookListener.eventPath),
                    (RecordedPayloads.sessionEnd, HookListener.eventPath),
                ]
                for (body, path) in bodies {
                    try await host.post(body, session: session.id, path: path)
                    try await host.post(body, session: WireID.makeV7(), path: path)
                }
                _ = try await hookRequest(socket: host.socket, token: "wrong-\(toolInputSentinel)", session: nil,
                                          body: RecordedPayloads.postToolUse)
                let log = try String(contentsOf: host.storage.eventsURL, encoding: .utf8)
                #expect(!log.contains(toolInputSentinel) && !log.contains(token))
                #expect(log.split(separator: "\n").count == bodies.count)
            }
            // The unified log is searchable on Apple platforms only; elsewhere the events log check above stands.
            #if canImport(OSLog)
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let entries = try store.getEntries(at: store.position(date: since))
            var checked = 0
            for case let entry as OSLogEntryLog in entries where entry.subsystem == TetherConstants.logSubsystem {
                checked += 1
                guard entry.level != .debug else { continue }
                #expect(!entry.composedMessage.contains(toolInputSentinel), "\(entry.composedMessage)")
                #expect(!entry.composedMessage.contains(token), "\(entry.composedMessage)")
            }
            #expect(checked > 0, "the host logged something to search")
            #endif
        }
    }
}
