#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
import TetherCore
@testable import TetherHost

/// Story 1.4 against real PTY children. One serialized parent so descriptor counts and child checks do not race.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct HostSessionTests {}

// MARK: - AC 1: any command runs in a PTY

extension HostSessionTests {
    @Suite struct SpawnTests {
        @Test func spawnEchoesAndCarriesSessionID() async throws {
            try await withTempRoot { cwd in
                try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
                try await withRegistry { registry, _ in
                    let session = try await registry.create(
                        argv: ["/bin/sh", "-l", "-c", "echo hello; echo \"sid=$TETHER_SESSION_ID term=$TERM\"; pwd -P; cat"],
                        cwd: cwd.path(percentEncoded: false))
                    #expect(session.id.bytes[6] >> 4 == 7, "session id is a UUIDv7")

                    try await waitForOutput(session, containing: "hello")
                    try await waitForOutput(session, containing: "sid=\(session.id.string) term=xterm-256color")
                    try await waitForOutput(session, containing: realPath(cwd))
                    let history = await session.phaseHistory
                    #expect(Array(history.prefix(2)) == [.starting, .running])
                    #expect(await session.info.state == .running)

                    try await session.write(Data("ping-4711\n".utf8))
                    try await waitForOutput(session, containing: "ping-4711\r\nping-4711\r\n")
                }
            }
        }

        @Test func resizeReachesTheChild() async throws {
            try await withRegistry { registry, _ in
                let session = try await registry.create(argv: ["/bin/sh", "-c", "read _; stty size; cat"], cols: 80, rows: 24)
                await session.resize(cols: 100, rows: 30)
                try await Task.sleep(for: .milliseconds(100))
                try await session.write(Data("\n".utf8))
                try await waitForOutput(session, containing: "30 100")
                #expect(await session.info.cols == 100)
                #expect(await session.info.rows == 30)
            }
        }

        /// The child holds only its terminal: a descriptor of the host without close-on-exec (what swift-nio opens on
        /// Darwin) does not cross `execve`.
        @Test func theChildInheritsNoDescriptorBeyondItsTerminal() async throws {
            let planted: Int32 = 200
            let opened = open("/dev/null", O_RDONLY)
            try #require(opened >= 0)
            try #require(dup2(opened, planted) == planted)
            close(opened)
            defer { close(planted) }
            #expect(fcntl(planted, F_GETFD, 0) & FD_CLOEXEC == 0, "the planted descriptor is inheritable")
            try await withRegistry { registry, _ in
                // `[ -e /dev/fd/N ]` is a shell builtin, so it probes the shell's own descriptors, 3 to 1023.
                let script = "n=3; while [ $n -lt 1024 ]; do [ -e /dev/fd/$n ] && printf 'fd%s ' $n; n=$((n+1)); done;"
                    + " echo END"
                let session = try await registry.create(argv: ["/bin/sh", "-c", script])
                try await waitForOutput(session, containing: "END")
                let text = await session.ringText()
                #expect(!text.contains("fd\(planted) "), "the planted descriptor crossed execve: \(text)")
                #expect(!text.contains("fd"), "the child holds only its terminal: \(text)")
            }
        }

        /// The child closes up to the highest open descriptor plus a margin, not the whole descriptor table.
        @Test func theCloseBoundFollowsTheOpenDescriptors() throws {
            let opened = open("/dev/null", O_RDONLY)
            try #require(opened >= 0)
            let planted: Int32 = 900
            try #require(dup2(opened, planted) == planted)
            close(opened)
            let withPlanted = PTYProcess.closeBound()
            close(planted)
            #expect(withPlanted > planted, "a descriptor open now is inside the closed range")
            #expect(withPlanted <= PTYProcess.descriptorLimit())
            let without = PTYProcess.closeBound()
            #expect(without < withPlanted || without == PTYProcess.descriptorLimit())
            #expect(without <= 4096, "a few hundred closes per spawn, not kern.maxfilesperproc: \(without)")
        }

        @Test func badCommandThrowsWithoutLeakingDescriptors() async throws {
            try await withRegistry { registry, storage in
                let before = openDescriptorCount(under: storage.root)
                await #expect(throws: HostSessionError.executableNotFound("/nonexistent/tether-no-such-binary")) {
                    _ = try await registry.create(argv: ["/nonexistent/tether-no-such-binary"])
                }
                await #expect(throws: HostSessionError.executableNotFound("tether-no-such-binary-on-path")) {
                    _ = try await registry.create(argv: ["tether-no-such-binary-on-path"])
                }
                await #expect(throws: HostSessionError.executableNotFound("/bin")) {
                    _ = try await registry.create(argv: ["/bin"])
                }
                await #expect(throws: HostSessionError.emptyCommand) {
                    _ = try await registry.create(argv: [])
                }
                await #expect(throws: HostSessionError.invalidWorkingDirectory("/nonexistent/dir")) {
                    _ = try await registry.create(argv: ["/bin/sh"], cwd: "/nonexistent/dir")
                }
                #expect(openDescriptorCount(under: storage.root) == before)
                #expect(await registry.list().isEmpty)
                #expect(storage.sessionIDs().isEmpty)
            }
        }

        @Test func relativeCommandResolvesAgainstSessionCwd() async throws {
            try await withTempRoot { dir in
                try FileManager.default.createDirectory(at: dir.appending(path: "bin"), withIntermediateDirectories: true)
                let script = dir.appending(path: "bin/run-rel")
                try Data("#!/bin/sh\necho rel-ok\nexec cat\n".utf8).write(to: script)
                chmod(script.path(percentEncoded: false), 0o755)
                try await withRegistry { registry, _ in
                    let session = try await registry.create(argv: ["bin/run-rel"], cwd: dir.path(percentEncoded: false))
                    try await waitForOutput(session, containing: "rel-ok")
                    let viaPath = try await registry.create(argv: ["run-rel"], cwd: dir.path(percentEncoded: false),
                                                            environment: ["PATH": "bin:/usr/bin:/bin"])
                    try await waitForOutput(viaPath, containing: "rel-ok")
                }
            }
        }

        @Test func unexecutableFileExits127() async throws {
            try await withTempRoot { dir in
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let script = dir.appending(path: "not-a-program")
                try Data("\u{7f}garbage".utf8).write(to: script)
                chmod(script.path(percentEncoded: false), 0o755)
                try await withRegistry { registry, storage in
                    let before = openDescriptorCount(under: storage.root)
                    let session = try await registry.create(argv: [script.path(percentEncoded: false)])
                    let phase = await session.waitForExit()
                    #expect(phase == .exited(reason: .processExited, code: 127))
                    #expect(!isAlive(session.pid))
                    // The journal is closed: nothing of the session's stays open (counted under its root only, so
                    // suites running in parallel do not move the count).
                    #expect(openDescriptorCount(under: storage.root) == before)
                }
            }
        }
    }
}

// MARK: - AC 2: output is numbered and kept

extension HostSessionTests {
    @Suite struct RingTests {
        @Test func twentyMiBWithoutReaderKeepsLastEightMiB() async throws {
            let total: UInt64 = 20 * 1024 * 1024
            let ringBytes = UInt64(HostSettings.defaultRingBytes)
            try await withRegistry { registry, storage in
                let session = try await registry.create(
                    argv: ["/bin/sh", "-c", "stty -opost; head -c \(total) /dev/zero | tr '\\0' a"])
                let phase = await session.waitForExit()
                #expect(phase == .exited(reason: .processExited, code: 0), "the child was never blocked")
                #expect(await session.outSeq == total)
                let window = await session.ringWindow
                #expect(window.head == total)
                #expect(window.oldest == total - ringBytes)
                let ring = await session.ringBytes()
                #expect(ring.count == Int(ringBytes))
                #expect(ring.allSatisfy { $0 == UInt8(ascii: "a") })
                #expect(await session.replay(from: window.oldest - 1) == nil)
                #expect(storage.journalSize(session.id) == total)
                #expect(try readMetaFile(storage, session.id).outSeq == total)
            }
        }

        @Test func ringSettingIsClamped() async throws {
            let mib = HostSettings.mebibyte
            for (configured, effective) in [(0, 1), (1, 1), (8, 8), (64, 64), (100, 64)] {
                #expect(HostSettings(ringBytes: configured * mib).effectiveRingBytes == effective * mib)
            }
            try await withRegistry(settings: HostSettings(ringBytes: 0)) { registry, _ in
                let session = try await registry.create(
                    argv: ["/bin/sh", "-c", "stty -opost; head -c 3145728 /dev/zero | tr '\\0' b"])
                _ = await session.waitForExit()
                let window = await session.ringWindow
                #expect(window.head - window.oldest == UInt64(mib))
            }
        }

        @Test func hostJSONIsReadWithDefaults() throws {
            try withTempRootSync { root in
                let storage = HostStorage(root: root)
                try storage.prepare()
                #expect(storage.readSettings() == HostSettings())
                try Data(#"{"ring_bytes": 2097152, "tsp_port": 7341}"#.utf8).write(to: storage.hostSettingsURL)
                #expect(storage.readSettings() == HostSettings(ringBytes: 2 * HostSettings.mebibyte))
                try Data("not json".utf8).write(to: storage.hostSettingsURL)
                #expect(storage.readSettings() == HostSettings())
            }
        }
    }
}

func withTempRootSync(_ body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "tether-host-tests-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(root)
}

// MARK: - AC 3: journal matches output

extension HostSessionTests {
    @Suite struct JournalTests {
        @Test func journalSHAMatchesTappedOutputAfterTimerFlush() async throws {
            // AD-13's 1 s timer flush (the registry default), not the shorter interval the other tests use.
            try await withRegistry(flushInterval: .seconds(1)) { registry, storage in
                let session = try await registry.create(
                    argv: ["/bin/sh", "-c", "read _; head -c 1500000 /dev/urandom | base64; echo DONE-MARK; cat"])
                let (startSeq, stream) = await session.tap()
                #expect(startSeq == 0, "the tap sees every byte")
                try await session.write(Data("\n".utf8))
                let tapped = await collect(stream, from: startSeq) { $0.tailContains("DONE-MARK\r\n") }
                try await waitUntil("journal flush") { storage.journalSize(session.id) == UInt64(tapped.count) }

                let journal = try Data(contentsOf: storage.journalURL(session.id))
                #expect(journal.count == tapped.count)
                #expect(SHA256.hash(data: journal) == SHA256.hash(data: tapped))
                #expect(await session.info.state == .running, "still running: the timer flushed, not the exit")
                #expect(await session.outSeq == UInt64(tapped.count))
                let meta = try readJSONObject(storage.metaURL(session.id))
                #expect(meta["journal_start_seq"] as? Int == 0)
            }
        }

        @Test func journalPastCapTruncatesFromHead() async throws {
            let cap = 64 * 1024
            let expected = Data((1...60_000).map { "\($0)\n" }.joined().utf8)
            try await withRegistry(settings: HostSettings(journalCapBytes: cap)) { registry, storage in
                let session = try await registry.create(argv: ["/bin/sh", "-c", "stty -opost; seq 1 60000"])
                _ = await session.waitForExit()
                #expect(await session.outSeq == UInt64(expected.count))

                let journal = try Data(contentsOf: storage.journalURL(session.id))
                let meta = try readMetaFile(storage, session.id)
                #expect(journal.count <= cap)
                #expect(meta.journalStartSeq > 0)
                #expect(meta.journalStartSeq + UInt64(journal.count) == UInt64(expected.count))
                #expect(meta.outSeq == UInt64(expected.count))
                #expect(journal == expected.subdata(in: Int(meta.journalStartSeq)..<expected.count))
            }
        }

        @Test func journalWriterKeepsItsInvariantAcrossCompactions() throws {
            try withTempRootSync { root in
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let url = root.appending(path: "scrollback.log")
                let writer = try JournalWriter(url: url, cap: 10_000)
                var output = Data()
                var generator = SystemRandomNumberGenerator()
                for _ in 0..<200 {
                    let chunk = Data((0..<Int.random(in: 1...3_000, using: &generator)).map { _ in UInt8.random(in: 0...255) })
                    output.append(chunk)
                    try writer.append(chunk)
                    if Bool.random(using: &generator) { try writer.flush() }
                    let file = try Data(contentsOf: url)
                    #expect(file.count + writer.pendingCount + Int(writer.startSeq) == output.count)
                    #expect(file == output.subdata(in: Int(writer.startSeq)..<(Int(writer.startSeq) + file.count)))
                }
                try writer.close()
                let file = try Data(contentsOf: url)
                #expect(file.count <= 10_000)
                #expect(file == output.suffix(file.count))
                #expect(posixMode(url) == 0o600)
            }
        }
    }
}

// MARK: - AC 4: exit is recorded

extension HostSessionTests {
    @Suite struct ExitTests {
        @Test func exitStatusIsRecordedAndJournalStaysReadable() async throws {
            try await withRegistry { registry, storage in
                let session = try await registry.create(argv: ["/bin/sh", "-c", "printf bye-bye; exit 3"])
                let phase = await session.waitForExit()
                #expect(phase == .exited(reason: .processExited, code: 3))
                let info = await session.info
                #expect(info.state == .exited)
                #expect(info.exitCode == 3)
                #expect(info.exitReason == .processExited)
                #expect(try Data(contentsOf: storage.journalURL(session.id)) == Data("bye-bye".utf8),
                        "the bytes written just before exit are drained")
                let meta = try readMetaFile(storage, session.id)
                #expect(meta.state == .exited)
                #expect(meta.exitCode == 3)
                #expect(meta.exitReason == .processExited)
                #expect(meta.endedAt != nil)
                #expect(meta.outSeq == 7)
                #expect(!isAlive(session.pid))
                await #expect(throws: HostSessionError.sessionExited) { try await session.write(Data("x".utf8)) }
            }
        }

        @Test func signalDeathIs128PlusSignal() async throws {
            try await withRegistry { registry, _ in
                let session = try await registry.create(argv: ["/bin/sh", "-c", "kill -9 $$"])
                #expect(await session.waitForExit() == .exited(reason: .processExited, code: 128 + SIGKILL))
            }
        }
    }
}

// MARK: - AC 5: host restart ends sessions cleanly

extension HostSessionTests {
    @Suite struct RestartTests {
        @Test func gracefulRestartEndsChildrenAndKeepsJournals() async throws {
            try await withTempRoot { root in
                let (ids, pids) = try await withRegistry(root: root) { registry, _ in
                    var ids: [WireID] = []
                    var pids: [pid_t] = []
                    for n in 1...2 {
                        let session = try await registry.create(argv: ["/bin/sh", "-c", "echo start-\(n); cat"])
                        try await waitForOutput(session, containing: "start-\(n)")
                        ids.append(session.id)
                        pids.append(session.pid)
                    }
                    await registry.shutdown()
                    return (ids, pids)
                }
                for pid in pids {
                    #expect(!isAlive(pid), "child \(pid) was reaped")
                }
                try await withRegistry(root: root) { registry, storage in
                    let infos = await registry.list()
                    #expect(infos.map(\.sessionID) == ids)
                    for (n, info) in infos.enumerated() {
                        #expect(info.state == .exited)
                        #expect(info.exitReason == .hostRestarted)
                        let journal = try Data(contentsOf: storage.journalURL(info.sessionID))
                        #expect(journal == Data("start-\(n + 1)\r\n".utf8))
                        #expect(info.outSeq == UInt64(journal.count))
                        let meta = try readMetaFile(storage, info.sessionID)
                        #expect(meta.state == .exited)
                        #expect(meta.endedAt != nil)
                    }
                }
            }
        }

        @Test func shutdownKillsAChildThatIgnoresHangup() async throws {
            try await withRegistry { registry, _ in
                let session = try await registry.create(
                    argv: ["/bin/sh", "-c", "trap '' HUP; echo ready; while :; do sleep 1; done"])
                try await waitForOutput(session, containing: "ready")
                let started = ContinuousClock.now  // the host's grace timers run on the continuous clock: lower bounds use it too
                await registry.shutdown()
                let elapsed = ContinuousClock.now - started
                #expect(!isAlive(session.pid))
                #expect(elapsed >= .seconds(2), "SIGKILL only after the 2 s grace")
                #expect(await session.info.exitReason == .hostRestarted)
                #expect(await session.info.exitCode == nil, "as the next host start lists it")
                await #expect(throws: HostSessionError.registryClosed) {
                    _ = try await registry.create(argv: ["/bin/sh"])
                }
            }
        }

        @Test func crashLeftoverIsListedAsHostRestarted() async throws {
            try await withTempRoot { root in
                let storage = HostStorage(root: root)
                try storage.prepare()
                let id = WireID.makeV7()
                try storage.createSessionDirectory(id)
                let meta = SessionMeta(sessionID: id, argv: ["/bin/sh"], cwd: "/tmp", createdAt: Date(), state: .running,
                                       journalStartSeq: 100, outSeq: 0, cols: 80, rows: 24)
                try storage.writeMeta(meta)
                try Data(repeating: 0x41, count: 50).write(to: storage.journalURL(id))

                try await withRegistry(root: root) { registry, storage in
                    let infos = await registry.list()
                    #expect(infos.count == 1)
                    #expect(infos.first?.state == .exited)
                    #expect(infos.first?.exitReason == .hostRestarted)
                    #expect(infos.first?.outSeq == 150)
                    let onDisk = try readMetaFile(storage, id)
                    #expect(onDisk.state == .exited)
                    #expect(onDisk.exitReason == .hostRestarted)
                    #expect(onDisk.endedAt != nil)
                    #expect(try Data(contentsOf: storage.journalURL(id)).count == 50)
                }
            }
        }
    }
}

// MARK: - AC 6: storage is private and documented

extension HostSessionTests {
    @Suite struct StorageTests {
        @Test func layoutAndModes() async throws {
            try await withRegistry { registry, storage in
                let session = try await registry.create(argv: ["/bin/sh", "-c", "echo stored; cat"])
                try await waitForOutput(session, containing: "stored")
                try await waitUntil("journal flush") { storage.journalSize(session.id) > 0 }

                #expect(posixMode(storage.root) == 0o700)
                #expect(posixMode(storage.sessionsURL) == 0o700)
                #expect(posixMode(storage.sessionDirectory(session.id)) == 0o700)
                #expect(posixMode(storage.metaURL(session.id)) == 0o600)
                #expect(posixMode(storage.journalURL(session.id)) == 0o600)
                let files = try FileManager.default.contentsOfDirectory(atPath: storage.sessionDirectory(session.id).path(percentEncoded: false))
                #expect(files.sorted() == ["meta.json", "scrollback.log"])

                let meta = try readJSONObject(storage.metaURL(session.id))
                #expect(Set(meta.keys) == ["session_id", "argv", "cwd", "created_at", "state", "journal_start_seq",
                                           "out_seq", "cols", "rows"])
                #expect(meta["session_id"] as? String == session.id.string)
                #expect(meta["state"] as? String == "running")
                let created = try #require(meta["created_at"] as? String)
                #expect(try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(created) <= Date())
            }
        }

        @Test func contractDocumentsTheLayout() throws {
            let doc = URL(filePath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "docs/contracts/host-storage.md")
            let text = try String(contentsOf: doc, encoding: .utf8)
            for item in ["host.json", "devices.json", "sessions/<session_id>/meta.json", "scrollback.log", "events.jsonl",
                         "metrics.jsonl", "0700", "0600", "journal_start_seq", "ring_bytes", "journal_cap_bytes",
                         "retention_days"] {
                #expect(text.contains(item), "host-storage.md mentions \(item)")
            }
        }
    }
}

// MARK: - AC 7: host keeps a screen model

extension HostSessionTests {
    @Suite struct ScreenTests {
        private static let fullScreenProgram = """
            printf '\\033[?1049h\\033[H\\033[2J'; \
            printf '\\033[1;31mRED\\033[0m plain \\033[4munder\\033[0m'; \
            printf '\\033[5;10H\\033[44m blue background \\033[0m'; \
            printf '\\033[38;5;208m\\033[8;2Horange-256\\033[0m \\033[38;2;10;200;30mtruecolor\\033[0m'; \
            printf '\\033[12;1Hbottom line'; \
            printf '\\033[2;10r\\033[?1h\\033=\\033[?2004h\\033[?25l\\033[3;3H'; cat
            """

        private static let scrollingProgram = """
            seq 1 40; printf '\\033[7m inverse \\033[0m and \\033[1mbold\\033[0m'; printf '\\033[3;5H'; cat
            """

        @Test(arguments: [fullScreenProgram, scrollingProgram])
        func repaintReproducesTheScreen(program: String) async throws {
            try await withRegistry { registry, _ in
                let session = try await registry.create(argv: ["/bin/sh", "-c", program], cols: 40, rows: 12)
                try await waitForQuiet(session, minimum: 20)
                let snapshot = await session.snapshot()
                let (dumpSeq, hostDump) = await session.screenState()
                #expect(snapshot.snapSeq == dumpSeq)
                #expect(snapshot.snapSeq == (await session.outSeq))
                #expect((snapshot.cols, snapshot.rows) == (40, 12))

                let fresh = SwiftTermScreenModel(columns: 40, rows: 12)
                fresh.feed(snapshot.repaint)
                #expect(fresh.screenDump() == hostDump)
                let repaint = String(decoding: snapshot.repaint, as: UTF8.self)
                for osc in ["\u{1b}]4;", "\u{1b}]10;", "\u{1b}]11;"] {
                    #expect(!repaint.contains(osc), "the repaint leaves the client's colours alone")
                }
                #expect(hostDump.lines.contains { !$0.text.isEmpty })
            }
        }

        @Test func fullScreenDumpSeesAlternateBufferAndCursor() async throws {
            try await withRegistry { registry, _ in
                let session = try await registry.create(argv: ["/bin/sh", "-c", Self.fullScreenProgram], cols: 40, rows: 12)
                try await waitForQuiet(session, minimum: 20)
                let dump = await session.screenState().dump
                #expect(dump.alternateBuffer)
                #expect((dump.cursorRow, dump.cursorColumn) == (2, 2))
                #expect(dump.cursorHidden && dump.applicationCursor && dump.applicationKeypad && dump.bracketedPaste)
                #expect((dump.scrollTop, dump.scrollBottom) == (1, 9))
                #expect(dump.lines[0].text == "RED plain under")
                #expect(dump.lines[11].text == "bottom line")
                #expect(dump.lines[0].sgr.first != dump.lines[0].sgr[5], "SGR differs between RED and plain")
            }
        }
    }
}

// MARK: - AC 8: old exited sessions are pruned

extension HostSessionTests {
    @Suite struct PruneTests {
        @Test func pruneRemovesOnlyOldExitedSessions() async throws {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let day: TimeInterval = 86_400
            try await withTempRoot { root in
                let storage = HostStorage(root: root)
                try storage.prepare()
                func make(_ state: SessionMeta.State, created: TimeInterval, ended: TimeInterval?) throws -> WireID {
                    let id = WireID.makeV7(now: now.addingTimeInterval(created))
                    try storage.createSessionDirectory(id)
                    try storage.writeMeta(SessionMeta(
                        sessionID: id, argv: ["/bin/sh"], cwd: "/", createdAt: now.addingTimeInterval(created),
                        endedAt: ended.map { now.addingTimeInterval($0) }, state: state,
                        exitReason: state == .exited ? .processExited : nil, exitCode: state == .exited ? 0 : nil,
                        cols: 80, rows: 24))
                    try Data("x".utf8).write(to: storage.journalURL(id))
                    return id
                }
                let old = try make(.exited, created: -9 * day, ended: -8 * day)
                let young = try make(.exited, created: -2 * day, ended: -1 * day)
                let running = try make(.running, created: -30 * day, ended: nil)
                try FileManager.default.createDirectory(at: storage.sessionsURL.appending(path: "not-a-session"),
                                                        withIntermediateDirectories: true)

                try await withRegistry(root: root, clock: { now }) { registry, storage in
                    let fm = FileManager.default
                    #expect(!fm.fileExists(atPath: storage.sessionDirectory(old).path(percentEncoded: false)))
                    #expect(fm.fileExists(atPath: storage.sessionDirectory(young).path(percentEncoded: false)))
                    #expect(fm.fileExists(atPath: storage.sessionDirectory(running).path(percentEncoded: false)))
                    let infos = await registry.list()
                    #expect(Set(infos.map(\.sessionID)) == [young, running])
                    #expect(infos.first { $0.sessionID == running }?.exitReason == .hostRestarted)
                }
            }
        }
    }
}

// MARK: - Story 1.5 session seams: kill, title, input cursors, bounded taps

extension HostSessionTests {
    @Suite struct ControlTests {
        @Test func killHangsUpThenKillsAfterTheGrace() async throws {
            try await withTempRoot { root in
                try await withRegistry(root: root, killGrace: .milliseconds(700)) { registry, storage in
                    let session = try await registry.create(
                        argv: ["/bin/sh", "-c", "trap 'echo got-hup' HUP; echo ready; while :; do sleep 0.1; done"])
                    try await waitForOutput(session, containing: "ready")
                    let started = ContinuousClock.now  // the host's grace timers run on the continuous clock: lower bounds use it too
                    #expect(await registry.kill(session.id))
                    try await waitForOutput(session, containing: "got-hup")
                    let phase = await session.waitForExit()
                    let elapsed = ContinuousClock.now - started
                    #expect(phase == .exited(reason: .killed, code: 128 + SIGKILL))
                    #expect(elapsed >= .milliseconds(700), "SIGKILL only after the grace")
                    #expect(!isAlive(session.pid))
                    let meta = try readMetaFile(storage, session.id)
                    #expect(meta.state == .exited)
                    #expect(meta.exitReason == .killed)
                    #expect(meta.exitCode == 128 + SIGKILL)
                    var updates = registry.updates.makeAsyncIterator()
                    let update = await updates.next()
                    #expect(update == SessionUpdate(sessionID: session.id, state: .exited, exitReason: .killed,
                                                    exitCode: 128 + SIGKILL))
                    #expect(await registry.kill(WireID.makeV7()) == false)
                }
            }
        }

        @Test func killOfAChildThatHonoursHangupDoesNotWaitForTheGrace() async throws {
            try await withRegistry { registry, storage in
                #expect(registry.killGrace == .seconds(5))
                #expect(SessionRegistry.defaultKillGrace == .seconds(5))
                let session = try await registry.create(argv: ["/bin/sh", "-c", "echo ready; exec cat"])
                try await waitForOutput(session, containing: "ready")
                let started = SuspendingClock.now
                await registry.kill(session.id)
                let phase = await session.waitForExit()
                #expect(SuspendingClock.now - started < .seconds(4))
                #expect(phase == .exited(reason: .killed, code: 128 + SIGHUP))
                #expect(try readMetaFile(storage, session.id).exitReason == .killed)
            }
        }

        @Test func titleIsListedAndReported() async throws {
            try await withRegistry { registry, _ in
                let session = try await registry.create(
                    argv: ["/bin/sh", "-c", "read _; printf '\\033]0;tether-title\\007'; cat"], name: "initial")
                #expect(await session.info.name == "initial")
                try await session.write(Data("\n".utf8))
                var updates = registry.updates.makeAsyncIterator()
                let update = await updates.next()
                #expect(update == SessionUpdate(sessionID: session.id, name: "tether-title"))
                #expect(await session.info.name == "tether-title")
                #expect(await registry.info(session.id)?.name == "tether-title")
            }
        }

        @Test func inputCursorSeedsOnceAndAppliesEachByteOnce() async throws {
            try await withRegistry { registry, _ in
                let session = try await registry.create(argv: ["/bin/sh", "-c", "stty -echo; echo ready; cat"])
                try await waitForOutput(session, containing: "ready")
                #expect(await session.inputCursor(device: "local", seed: 0) == 0)
                #expect(await session.inputCursor(device: "local", seed: 99) == 0, "the host's cursor wins")
                var result = await session.acceptInput(device: "local", seq: 0, bytes: Data("ab\n".utf8))
                #expect(result.decision == .apply(Data("ab\n".utf8)) && result.inNext == 3)
                result = await session.acceptInput(device: "local", seq: 0, bytes: Data("ab\ncd\n".utf8))
                #expect(result.decision == .apply(Data("cd\n".utf8)) && result.inNext == 6)
                result = await session.acceptInput(device: "local", seq: 2, bytes: Data("\n".utf8))
                #expect(result.decision == .duplicate && result.inNext == 6)
                result = await session.acceptInput(device: "local", seq: 9, bytes: Data("zz".utf8))
                #expect(result.decision == .gap(expected: 6) && result.inNext == 6)
                #expect(await session.inputCursor(device: "phone", seed: 40) == 40, "cursors are per device")
                try await waitForOutput(session, containing: "cd\r\n")
                let text = await session.ringText()
                #expect(text.components(separatedBy: "ab").count == 2 && !text.contains("zz"))
            }
        }

        @Test func slowTapIsDropped() async throws {
            try await withRegistry { registry, _ in
                let session = try await registry.create(
                    argv: ["/bin/sh", "-c", "read _; i=0; while [ $i -lt 30 ]; do echo tick-$i; sleep 0.02; i=$((i+1)); done; echo done; cat"])
                let (_, stream) = await session.tap(bufferLimit: 3)
                #expect(await session.tapCount == 1)
                try await session.write(Data("\n".utf8))
                try await waitForOutput(session, containing: "done")
                #expect(await session.tapCount == 0, "the tap fell behind and was dropped")
                var received = 0
                for await _ in stream { received += 1 }
                #expect(received <= 3, "the stream finished after its buffer")
            }
        }
    }
}
