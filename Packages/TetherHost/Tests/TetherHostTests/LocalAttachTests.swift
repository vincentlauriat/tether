#if canImport(Network)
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

/// Story 1.5 end to end: a real Unix socket, real PTYs and `TetherClient.HostConnection`.
/// Nested in the serialized `HostSessionTests` so descriptor counts and child checks never race.
extension HostSessionTests {
    @Suite struct LocalAttachTests {
        // MARK: 1. Only the same user connects

        @Test func onlyTheSameUserConnects() async throws {
            try await withServer { server, registry, _ in
                var info = stat()
                #expect(lstat(server.socketPath, &info) == 0)
                #expect(info.st_mode & S_IFMT == S_IFSOCK)
                #expect(info.st_mode & 0o777 == 0o600)

                let session = try await registry.create(argv: ["/bin/sh", "-c", "stty -echo; cat"])
                try await withClient(server) { client, log, _ in
                    try await client.attach(session.id, from: 0)
                    await client.send(input: Data("x".utf8), to: session.id)
                    try await log.wait("InputAck 1") { if case .inputAck(let ack) = $0, ack.inNext == 1 { true } else { nil } }
                    #expect(await session.inputCursorValue(device: "local") == 1, "a same-uid peer is the device local")
                }
            }
            // A foreign uid is closed before any frame.
            try await withServer(allowedUID: getuid() &+ 1) { server, _, _ in
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                raw.send(.hello(Hello(protoMin: 1, protoMax: 1, deviceID: "local", appVersion: "raw")))
                #expect(try await raw.receive() == nil, "closed without a byte")
                let client = HostConnection()
                await #expect(throws: HostConnectionError.connectionClosed) {
                    try await client.connect(socketPath: server.socketPath)
                }
            }
        }

        // MARK: 2. Hello and session list

        @Test func helloListsSessionsThenSendsDeltas() async throws {
            try await withServer { server, registry, _ in
                let first = try await registry.create(
                    argv: ["/bin/sh", "-c", "read _; printf '\\033]0;renamed\\007'; read _; exit 3"])
                let second = try await registry.create(argv: ["/bin/sh", "-c", "cat"])
                try await withClient(server) { _, log, welcome in
                    #expect(welcome.proto == 1)
                    #expect(welcome.hostID == "testhost")
                    #expect(welcome.hostVersion == "1.5.0-test")
                    #expect(welcome.evSeq == 0)
                    #expect(Set(welcome.sessions.map(\.sessionID)) == [first.id, second.id])
                    #expect(welcome.sessions.allSatisfy { $0.state == .running })

                    try await first.write(Data("\n".utf8))
                    try await log.wait("title delta") {
                        $0 == .sessionUpdate(SessionUpdate(sessionID: first.id, name: "renamed")) ? true : nil
                    }
                    try await first.write(Data("\n".utf8))
                    try await log.wait("exit delta") {
                        $0 == .sessionUpdate(SessionUpdate(sessionID: first.id, state: .exited,
                                                           exitReason: .processExited, exitCode: 3)) ? true : nil
                    }
                }
            }
        }

        // MARK: 3. Create and kill

        @Test func createInACwdThenKill() async throws {
            try await withTempRoot { cwd in
                try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
                try await withServer(killGrace: .seconds(1)) { server, registry, storage in
                    try await withClient(server) { client, log, _ in
                        let info = try await client.createSession(
                            argv: ["/bin/sh", "-c", "trap 'echo got-hup' HUP; pwd -P; echo ready; while :; do sleep 0.1; done"],
                            cwd: cwd.path(percentEncoded: false), cols: 100, rows: 30)
                        #expect(info.state == .running)
                        #expect((info.cols, info.rows) == (100, 30))
                        #expect(info.cwd == cwd.path(percentEncoded: false))
                        try await log.wait("SessionList with the new session") {
                            if case .sessionList(let sessions) = $0, sessions.contains(where: { $0.sessionID == info.sessionID }) {
                                true
                            } else { nil }
                        }
                        let session = try #require(await registry.session(info.sessionID))
                        try await client.attach(info.sessionID, from: 0)
                        try await waitUntil("ready") { await log.text(info.sessionID).contains("ready") }
                        #expect(await log.text(info.sessionID).contains(realPath(cwd)))

                        let started = ContinuousClock.now  // the host's grace timers run on the continuous clock: lower bounds use it too
                        try await client.kill(info.sessionID)
                        try await waitUntil("SIGHUP seen") { await log.text(info.sessionID).contains("got-hup") }
                        try await log.wait("killed delta") {
                            $0 == .sessionUpdate(SessionUpdate(sessionID: info.sessionID, state: .exited,
                                                               exitReason: .killed, exitCode: 128 + SIGKILL)) ? true : nil
                        }
                        #expect(ContinuousClock.now - started >= .seconds(1), "SIGKILL only after the grace")
                        #expect(!isAlive(session.pid))
                        #expect(try readMetaFile(storage, info.sessionID).exitReason == .killed)
                    }
                }
            }
        }

        @Test func createFailureIsANonFatalLaunchFailure() async throws {
            try await withServer { server, _, _ in
                try await withClient(server) { client, _, _ in
                    await #expect {
                        _ = try await client.createSession(argv: ["/bin/sh"], cwd: "/nonexistent/tether-dir")
                    } throws: { error in
                        guard case HostConnectionError.rejected(let refusal) = error else { return false }
                        return refusal.code == "session.launch_failed" && !refusal.fatal && refusal.ref != nil
                    }
                    // The connection carries on: the next create succeeds.
                    let session = try await client.createSession(argv: ["/bin/sh", "-c", "exec cat"])
                    #expect(session.state != .exited)
                }
            }
        }

        @Test func defaultLaunchGoesThroughTheLoginShell() {
            #expect(TSPServer.loginShellCommand(["vim", "a b"], environment: ["SHELL": "/bin/bash"])
                    == ["/bin/bash", "-l", "-c", "exec \"$@\"", "tether", "vim", "a b"])
            #expect(TSPServer.loginShellCommand([], environment: ["SHELL": "/bin/bash"]) == ["/bin/bash", "-l"])
            #expect(TSPServer.loginShellCommand(["ls"], environment: [:]).first == "/bin/zsh")
        }

        // MARK: 4. Reattach replays exactly what was missed

        private static let ticker = "i=0; while :; do echo \"tick $i\"; i=$((i+1)); sleep 0.01; done"

        @Test func reattachReplaysExactlyWhatWasMissed() async throws {
            try await withServer { server, registry, storage in
                let session = try await registry.create(argv: ["/bin/sh", "-c", Self.ticker])
                try await withClient(server) { client, log, _ in
                    try await client.attach(session.id, from: 0)
                    try await waitUntil("first output") { await client.renderedOffset(session.id) >= 100 }
                    try await client.detach(session.id)
                    try await Task.sleep(for: .milliseconds(50))  // frames in flight land
                    let from = await client.renderedOffset(session.id)
                    try await waitUntil("output while detached") { await session.outSeq >= from + 300 }
                    let mark = await log.count
                    try await client.attach(session.id)
                    let replay = try await log.wait("Replay from F", after: mark) {
                        if case .replay(let id, let seq, let bytes) = $0, id == session.id { (seq, bytes.count) } else { nil }
                    }
                    #expect(replay.value.0 == from)
                    #expect(replay.value.1 > 0, "the missed bytes are replayed")
                    try await log.wait("live Output after the Replay", after: replay.index) {
                        if case .output(let id, _, _) = $0, id == session.id { true } else { nil }
                    }
                    let rendered = await log.rendered(session.id)
                    #expect(rendered.start == 0)
                    let journal = try await journalBytes(storage, session.id, from: 0, to: UInt64(rendered.bytes.count))
                    #expect(journal == rendered.bytes)
                    #expect(await client.gapCount == 0)
                }
            }
        }

        /// Story risk check: criterion 4 at 100 seeded random detach points, mixing Detach/Attach with
        /// disconnect/Hello.resume.
        @Test(.timeLimit(.minutes(3))) func hundredRandomDetachPointsNeverMismatch() async throws {
            try await withServer { server, registry, storage in
                let session = try await registry.create(argv: ["/bin/sh", "-c", Self.ticker])
                try await withClient(server) { client, log, _ in
                    var rng = SplitMix64(seed: 0x7E7E_0105)
                    try await client.attach(session.id, from: 0)
                    var reconnects = 0
                    for iteration in 0..<100 {
                        try await Task.sleep(for: .milliseconds(Int(rng.next() % 25)))
                        let viaReconnect = rng.next() % 2 == 0
                        if viaReconnect {
                            await client.disconnect()
                        } else {
                            try await client.detach(session.id)
                        }
                        try await Task.sleep(for: .milliseconds(Int(rng.next() % 25)))
                        if viaReconnect {
                            let welcome = try await client.reconnect()
                            #expect(welcome.sessions.contains { $0.sessionID == session.id })
                            reconnects += 1
                        } else {
                            try await client.attach(session.id)
                        }
                        #expect(await client.gapCount == 0, "iteration \(iteration)")
                    }
                    #expect(reconnects > 20 && reconnects < 80)
                    // Settle: everything produced so far reaches the client.
                    let target = await session.outSeq
                    try await waitUntil("client catches up") { await client.renderedOffset(session.id) >= target }
                    let rendered = await log.rendered(session.id)
                    #expect(rendered.start == 0)
                    let journal = try await journalBytes(storage, session.id, from: 0, to: UInt64(rendered.bytes.count))
                    let mismatch = zip(journal, rendered.bytes).enumerated().first { $0.element.0 != $0.element.1 }?.offset
                    #expect(mismatch == nil, "first mismatch at \(String(describing: mismatch))")
                    #expect(journal.count == rendered.bytes.count)
                    #expect(await client.gapCount == 0)
                }
            }
        }

        // MARK: 5. Reattach past the ring gets a snapshot

        private static let fullScreenProgram = """
            seq 1 160000; \
            printf '\\033[?1049h\\033[H\\033[2J'; \
            printf '\\033[1;31mRED\\033[0m plain \\033[4munder\\033[0m'; \
            printf '\\033[5;10H\\033[44m blue background \\033[0m'; \
            printf '\\033[12;1Hbottom line'; \
            printf '\\033[2;10r\\033[?1h\\033=\\033[?2004h\\033[3;3H'; stty -echo; cat
            """

        @Test func reattachPastTheRingGetsASnapshot() async throws {
            let settings = HostSettings(ringBytes: HostSettings.mebibyte)
            try await withServer(settings: settings) { server, registry, storage in
                let session = try await registry.create(argv: ["/bin/sh", "-c", Self.fullScreenProgram], cols: 40, rows: 12)
                try await waitForQuiet(session, minimum: 1_100_000)
                #expect(await session.ringWindow.oldest > 0, "offset 0 left the ring")
                try await withClient(server) { client, log, _ in
                    try await client.attach(session.id, from: 0)
                    let begin = try await log.wait("SnapshotBegin") {
                        if case .snapshotBegin(let begin) = $0 { begin } else { nil }
                    }
                    #expect(begin.value.snapSeq == (await session.outSeq))
                    #expect((begin.value.cols, begin.value.rows) == (40, 12))
                    // The line feeds below snap_seq, as the journal holds them (the client's gap marker count).
                    let journal = try Data(contentsOf: storage.journalURL(session.id)).prefix(Int(begin.value.snapSeq))
                    #expect(begin.value.lineFeeds == UInt64(journal.filter { $0 == 0x0A }.count))
                    #expect((begin.value.lineFeeds ?? 0) > 0)
                    let end = try await log.wait("SnapshotEnd", after: begin.index) {
                        if case .snapshotEnd(let end) = $0 { end } else { nil }
                    }
                    #expect(end.value.snapSeq == begin.value.snapSeq)
                    let replay = try await log.wait("Replay from snap_seq", after: end.index) {
                        if case .replay(_, let seq, let bytes) = $0 { (seq, bytes) } else { nil }
                    }
                    #expect(replay.value.0 == begin.value.snapSeq && replay.value.1.isEmpty)

                    // Live output after the snapshot renders on top of it.
                    await client.send(input: Data("after\n".utf8), to: session.id)
                    try await waitUntil("echo of the input") { await session.ringText().contains("after\r\n") }
                    try await waitForQuiet(session)
                    let head = await session.outSeq
                    try await waitUntil("client caught up") { await client.renderedOffset(session.id) >= head }

                    let model = SwiftTermScreenModel(columns: Int(begin.value.cols), rows: Int(begin.value.rows))
                    for event in await log.events {
                        switch event {
                        case .snapshotChunk(_, let bytes), .replay(_, _, let bytes), .output(_, _, let bytes):
                            model.feed(bytes)
                        default:
                            break
                        }
                    }
                    let (dumpSeq, hostDump) = await session.screenState()
                    #expect(dumpSeq == head)
                    #expect(model.screenDump() == hostDump)

                    let line = try #require(metricLines(storage).last)
                    #expect(line["path"] as? String == "snapshot")
                }
            }
        }

        // MARK: 6. No keystroke twice

        private static let lineEcho = "stty -echo; echo ready; while read l; do echo \"got:$l\"; done"

        @Test func resentInputIsAppliedOnce() async throws {
            try await withServer { server, registry, _ in
                let session = try await registry.create(argv: ["/bin/sh", "-c", Self.lineEcho])
                try await waitForOutput(session, containing: "ready")
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                _ = try await raw.hello()
                func ack(after message: TSPMessage) async throws -> UInt64? {
                    raw.send(message)
                    let frames = try await raw.receive { if case .inputAck = $0 { true } else { false } }
                    guard case .inputAck(let ack) = frames.last else { return nil }
                    return ack.inNext
                }
                let id = session.id
                #expect(try await ack(after: .attach(Attach(sessionID: id, fromOutSeq: 0, inNext: 0))) == 0)
                #expect(try await ack(after: .input(DataFrame(sessionID: id, seq: 0, bytes: Data("one\n".utf8)))) == 4)
                // A resend that overlaps: only the new suffix applies.
                #expect(try await ack(after: .input(DataFrame(sessionID: id, seq: 0, bytes: Data("one\ntwo\n".utf8)))) == 8)
                // A pure duplicate and a gap: nothing applies; the cursor is re-announced.
                #expect(try await ack(after: .input(DataFrame(sessionID: id, seq: 4, bytes: Data("two\n".utf8)))) == 8)
                #expect(try await ack(after: .input(DataFrame(sessionID: id, seq: 20, bytes: Data("zzz\n".utf8)))) == 8)
                raw.close()

                // After a reconnect the host's cursor wins over the client's lower in_next.
                let again = try RawClient(server.socketPath)
                defer { again.close() }
                _ = try await again.hello(resume: [ResumeCursor(sessionID: id, outAck: await session.outSeq, inNext: 0)])
                let frames = try await again.receive { if case .inputAck = $0 { true } else { false } }
                #expect(frames.last == .inputAck(InputAck(sessionID: id, inNext: 8)))

                try await waitForOutput(session, containing: "got:two")
                try await Task.sleep(for: .milliseconds(200))
                let text = await session.ringText()
                #expect(text.components(separatedBy: "got:one").count == 2, "applied once")
                #expect(text.components(separatedBy: "got:two").count == 2, "applied once")
                #expect(!text.contains("zzz"))
            }
        }

        @Test func reconnectDoesNotRetypeInput() async throws {
            try await withServer { server, registry, _ in
                let session = try await registry.create(argv: ["/bin/sh", "-c", Self.lineEcho])
                try await withClient(server) { client, log, _ in
                    try await client.attach(session.id, from: 0)
                    try await waitUntil("ready") { await log.text(session.id).contains("ready") }
                    await client.send(input: Data("one\n".utf8), to: session.id)
                    await client.disconnect()  // likely before the InputAck: "one" is still unacked here
                    try await client.reconnect()
                    await client.send(input: Data("two\n".utf8), to: session.id)
                    try await waitUntil("got:two") { await log.text(session.id).contains("got:two") }
                    try await waitUntil("input acked") { await client.unackedInputCount(session.id) == 0 }
                    let text = await log.text(session.id)
                    #expect(text.components(separatedBy: "got:one").count == 2)
                    #expect(text.components(separatedBy: "got:two").count == 2)
                }
            }
        }

        // MARK: 7. Resize from the attached client

        @Test func resizeReachesThePTY() async throws {
            try await withServer { server, registry, _ in
                let session = try await registry.create(argv: ["/bin/sh", "-c", "read _; stty size; cat"])
                try await withClient(server) { client, log, _ in
                    try await client.attach(session.id, from: 0)
                    try await client.resize(session.id, cols: 120, rows: 40)
                    await client.send(input: Data("\n".utf8), to: session.id)
                    try await waitUntil("stty size") { await log.text(session.id).contains("40 120") }
                    try await log.wait("size delta") {
                        $0 == .sessionUpdate(SessionUpdate(sessionID: session.id, cols: 120, rows: 40)) ? true : nil
                    }
                }
            }
        }

        // MARK: 8. Approvals never wait behind bulk

        private static let bigOutput = "head -c 3500000 /dev/zero | base64; echo BIG-END; cat"

        @Test func controlFrameOvertakesALargeReplay() async throws {
            try await withServer { server, registry, _ in
                let session = try await registry.create(argv: ["/bin/sh", "-c", Self.bigOutput])
                try await waitForOutput(session, containing: "BIG-END")
                let head = await session.outSeq
                #expect(head >= 4 * 1024 * 1024)
                try await withClient(server) { client, log, _ in
                    try await client.attach(session.id, from: 0)
                    try await client.ping(id: 7)
                    let pong = try await log.wait("Pong") { if case .pong(let pong) = $0, pong.id == 7 { true } else { nil } }
                    try await waitUntil("replay done") { await client.renderedOffset(session.id) >= head }
                    let events = await log.events
                    let lastReplay = try #require(events.lastIndex {
                        if case .replay(let id, _, let bytes) = $0, id == session.id, !bytes.isEmpty { true } else { false }
                    })
                    #expect(pong.index < lastReplay, "the Pong reached the client before the replay ended")
                    let connection = try #require(await server.openConnections().first)
                    #expect(await connection.maxBulkFramesAheadOfControl <= 1)
                    #expect(await connection.bulkFramesStarted >= 64)
                }
            }
        }

        /// The same with a client that reads slowly and pings mid-replay, and the backlog stays bounded.
        @Test func pingMidReplayFromASlowReader() async throws {
            try await withServer { server, registry, _ in
                let session = try await registry.create(argv: ["/bin/sh", "-c", Self.bigOutput])
                try await waitForOutput(session, containing: "BIG-END")
                let head = await session.outSeq
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                _ = try await raw.hello()
                raw.send(.attach(Attach(sessionID: session.id, fromOutSeq: 0, inNext: 0)))
                var replayed: UInt64 = 0
                var pinged = false
                var pongAt: UInt64?
                var bulkAfterPong = 0
                while replayed < head, let message = try await raw.receive() {
                    switch message {
                    case .replay(let frame):
                        replayed = frame.seq + UInt64(frame.bytes.count)
                        if pongAt != nil { bulkAfterPong += 1 }
                        if !pinged, replayed >= 512 * 1024 {
                            pinged = true
                            raw.send(.ping(Ping(id: 9, sentAt: 0)))
                        }
                        try await Task.sleep(for: .milliseconds(2))
                    case .pong(let pong) where pong.id == 9:
                        pongAt = replayed
                    default:
                        break
                    }
                }
                let at = try #require(pongAt)
                #expect(at < head, "the Pong arrived mid-replay")
                #expect(bulkAfterPong > 0)
                let connection = try #require(await server.openConnections().first)
                #expect(await connection.maxBulkFramesAheadOfControl <= 1)
                #expect(await connection.maxBulkBacklogBytes <= 2 * TSPServerConfiguration.defaultBulkWindow)
            }
        }

        // MARK: 9. Resume is measured

        @Test func resumeIsMeasured() async throws {
            try await withServer { server, registry, storage in
                let session = try await registry.create(argv: ["/bin/sh", "-c", Self.ticker])
                try await withClient(server) { client, _, _ in
                    try await client.attach(session.id, from: 0)
                    try await waitUntil("output") { await client.renderedOffset(session.id) > 50 }
                    try await waitUntil("first metric") { metricLines(storage).count == 1 }
                    try await client.detach(session.id)
                    try await client.attach(session.id)
                    try await waitUntil("attach metric") { metricLines(storage).count == 2 }
                    await client.disconnect()
                    try await client.reconnect()
                    try await waitUntil("hello metric") { metricLines(storage).count == 3 }
                }
                let lines = metricLines(storage)
                #expect(lines.map { $0["trigger"] as? String } == ["attach", "attach", "hello"])
                for line in lines {
                    #expect(line["metric"] as? String == "resume")
                    #expect(line["session_id"] as? String == session.id.string)
                    #expect(line["device_id"] as? String == "local")
                    #expect(line["path"] as? String == "replay")
                    #expect((line["duration_ms"] as? Double).map { $0 >= 0 } == true)
                    #expect((line["at"] as? Int).map { $0 > 1_700_000_000_000 } == true)
                    #expect(line["from_out_seq"] != nil)
                }
                #expect(posixMode(storage.metricsURL) == 0o600)
            }
        }

        // MARK: Edge cases

        @Test func helloMustComeFirst() async throws {
            try await withServer { server, _, _ in
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                raw.send(.ping(Ping(id: 1, sentAt: 0)))
                guard case .error(let error) = try await raw.receive() else {
                    Issue.record("expected Error")
                    return
                }
                #expect(error.code == "auth.unauthorized" && error.fatal)
                #expect(try await raw.receive() == nil, "closed after the Error")
            }
        }

        @Test(arguments: [
            ([UInt8]([0, 0x20, 0, 0]), "frame.too_large"),
            ([UInt8]([0, 0, 0, 1, 0]), "frame.malformed"),
            ([UInt8]([0, 0, 0, 3, 0, 1, 0x7B]), "payload.malformed"),
        ])
        func badFramesAreFatal(bytes: [UInt8], code: String) async throws {
            try await withServer { server, _, _ in
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                raw.sendRaw(bytes)
                guard case .error(let error) = try await raw.receive() else {
                    Issue.record("expected Error")
                    return
                }
                #expect(error.code == code && error.fatal)
                #expect(try await raw.receive() == nil)
            }
        }

        @Test func noCommonVersionIsFatal() async throws {
            try await withServer { server, _, _ in
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                raw.send(.hello(Hello(protoMin: 2, protoMax: 3, deviceID: "local", appVersion: "future")))
                guard case .error(let error) = try await raw.receive() else {
                    Issue.record("expected Error")
                    return
                }
                #expect(error.code == "proto.incompatible" && error.fatal)
                #expect(try await raw.receive() == nil)
            }
        }

        @Test func unknownSessionsAndHostMessagesKeepTheConnection() async throws {
            try await withTempRoot { root in
                // A session of a previous host instance is listed but cannot be attached (journal only).
                let storage = HostStorage(root: root)
                try storage.prepare()
                let past = WireID.makeV7()
                try storage.createSessionDirectory(past)
                try storage.writeMeta(SessionMeta(sessionID: past, argv: ["/bin/sh"], cwd: "/", createdAt: Date(),
                                                  state: .running, cols: 80, rows: 24))
                try await withServer(root: root) { server, _, _ in
                    let raw = try RawClient(server.socketPath)
                    defer { raw.close() }
                    let welcome = try await raw.hello()
                    #expect(welcome.sessions.map(\.sessionID) == [past])
                    #expect(welcome.sessions.first?.exitReason == .hostRestarted)
                    let unknown = WireID.makeV7()
                    let requests: [TSPMessage] = [
                        .attach(Attach(sessionID: past, fromOutSeq: 0, inNext: 0)),
                        .attach(Attach(sessionID: unknown, fromOutSeq: 0, inNext: 0)),
                        .detach(Detach(sessionID: unknown)),
                        .input(DataFrame(sessionID: unknown, seq: 0, bytes: Data("x".utf8))),
                        .resize(Resize(sessionID: unknown, cols: 10, rows: 10)),
                        .sessionKill(SessionKill(sessionID: unknown)),
                    ]
                    for (index, request) in requests.enumerated() {
                        raw.send(request)
                        guard case .error(let error) = try await raw.receive() else {
                            Issue.record("request \(index): expected Error")
                            return
                        }
                        #expect(error.code == "session.not_found" && !error.fatal)
                        #expect(error.ref == (index == 0 ? past : unknown).string)
                    }
                    // host.* is accepted and ignored until story 1.6: the next answer is the Pong.
                    raw.send(.hostSettingsGet(HostRequest(requestID: WireID.makeV7())))
                    raw.send(.ping(Ping(id: 5, sentAt: 1)))
                    #expect(try await raw.receive() == .pong(Pong(id: 5, sentAt: 1)))
                }
            }
        }

        @Test func slowClientFallsBackToASnapshot() async throws {
            let settings = HostSettings(ringBytes: HostSettings.mebibyte)
            try await withServer(settings: settings) { server, registry, _ in
                let script = "stty -echo; echo ready; read _; head -c 2400000 /dev/zero | base64; echo FLOOD-END; cat"
                let session = try await registry.create(argv: ["/bin/sh", "-c", script])
                try await waitForOutput(session, containing: "ready")
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                _ = try await raw.hello()
                raw.send(.attach(Attach(sessionID: session.id, fromOutSeq: await session.outSeq, inNext: 0)))
                _ = try await raw.receive { if case .replay = $0 { true } else { false } }
                // Flood more than the ring while the client does not read.
                try await session.write(Data("\n".utf8))
                try await waitForOutput(session, containing: "FLOOD-END")
                let connection = try #require(await server.openConnections().first)
                #expect(await connection.maxBulkBacklogBytes <= 2 * TSPServerConfiguration.defaultBulkWindow)
                // Now read: some Output, then a repaint, then the stream goes on from snap_seq.
                let frames = try await raw.receive { if case .snapshotEnd = $0 { true } else { false } }
                let begin = frames.compactMap { if case .snapshotBegin(let begin) = $0 { begin } else { nil } }.first
                #expect(begin != nil, "fell out of the ring: snapshot")
                let rest = try await raw.receive { if case .replay = $0 { true } else { false } }
                if case .replay(let frame) = rest.last {
                    #expect(frame.seq == begin?.snapSeq && frame.bytes.isEmpty)
                }
            }
        }
    }
}
#endif
