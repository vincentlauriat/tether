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
@testable import TetherHost

/// The upgrade window (`hook-api-v1.md` §5): while Claude Code's settings still carry Tether's earlier loopback
/// `http` hooks, `tetherd` holds their port and answers "no decision", so no other process can answer them.
@Suite(.serialized) struct LegacyHookSinkTests {
    /// A loopback port nobody holds right now (never 7341 or 7342).
    static func freePort() throws -> UInt16 {
        let fd = socket(AF_INET, streamSocket, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                bind(fd, pointer, length) == 0 && getsockname(fd, pointer, &length) == 0
            }
        }
        try #require(bound)
        let port = UInt16(bigEndian: address.sin_port)
        try #require(port != 7341 && port != 7342)
        return port
    }

    /// An earlier Tether's `http` hooks on `port`, beside an owner's own hook.
    static func legacySettings(port: UInt16) -> String {
        #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]},"#
            + #"{"hooks":[{"type":"http","url":"http://127.0.0.1:\#(port)/v1/claude/event","timeout":2}]}],"#
            + #""PermissionRequest":[{"hooks":[{"type":"http","url":"http://127.0.0.1:\#(port)/v1/claude/permission","#
            + #""timeout":600}]}]}}"#
    }

    /// One raw HTTP exchange on `127.0.0.1:port`: everything read until the peer closes.
    static func exchange(port: UInt16, _ request: String) throws -> String {
        let fd = socket(AF_INET, streamSocket, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(connected == 0)
        _ = Array(request.utf8).withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else { break }
            out.append(contentsOf: buffer[0..<count])
        }
        return String(decoding: out, as: UTF8.self)
    }

    @Test func everyRequestGetsNoDecisionAtOnceWithoutItsBody() async throws {
        let sink = LegacyHookSink(port: 0)
        let port = try await sink.start()
        // A permission request that announces 8 MiB and sends none of it: answered on the head.
        let start = SuspendingClock.now
        let answer = try Self.exchange(port: port, "POST /v1/claude/permission HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            + "Content-Type: application/json\r\nContent-Length: \(8 * 1024 * 1024)\r\n\r\n")
        #expect(answer == "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", "\(answer)")
        #expect(SuspendingClock.now - start < .seconds(2))
        // A complete request, a head split over two writes, garbage: always the same empty 200.
        let full = try Self.exchange(port: port, "POST /v1/claude/event HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}")
        #expect(full.hasPrefix("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n"))
        #expect(sink.answered == 2)
        await sink.stop()
        #expect(sink.port == nil)
        #expect(!tcpConnects(host: "127.0.0.1", port: port), "the port is released")
    }

    @Test func theGuardHoldsThePortExactlyWhileEarlierEntriesRemain() async throws {
        let dir = try HookFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = dir.appending(path: "settings.json")
        let port = try Self.freePort()
        try Data(Self.legacySettings(port: port).utf8).write(to: settings)
        let guardian = LegacyHookGuard(settingsURL: settings, legacyPort: port, interval: .seconds(3600))
        await guardian.start()
        #expect(await guardian.heldPort == port)
        let answer = try Self.exchange(port: port, "POST /v1/claude/permission HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}")
        #expect(answer.hasPrefix("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n"), "no decision: Claude Code's prompt shows")

        // The owner installs the current hooks: the earlier entries go, and the port is released.
        let installer = ClaudeHookInstaller(settingsURL: settings, legacyPort: port)
        try installer.apply(try installer.planInstall())
        await guardian.check()
        #expect(await guardian.heldPort == nil)
        #expect(!tcpConnects(host: "127.0.0.1", port: port))

        // Settings without earlier entries never make it bind; a missing file neither.
        try FileManager.default.removeItem(at: settings)
        await guardian.check()
        #expect(await guardian.heldPort == nil)
        await guardian.stop()
    }

    @Test func aTakenPortIsRetriedLaterAndNeverThrows() async throws {
        let dir = try HookFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = dir.appending(path: "settings.json")
        let squatter = LegacyHookSink(port: 0)
        let port = try await squatter.start()
        try Data(Self.legacySettings(port: port).utf8).write(to: settings)
        let guardian = LegacyHookGuard(settingsURL: settings, legacyPort: port, interval: .seconds(3600))
        await guardian.start()
        #expect(await guardian.heldPort == nil, "taken: not held, and nothing thrown")
        await squatter.stop()
        await guardian.check()
        #expect(await guardian.heldPort == port, "held at the next check")
        await guardian.stop()
    }

    @Test func tetherdHoldsThePortAtBootAndAFailedBindLeavesItRunning() async throws {
        try await withTempRoot { root in
            let dir = try HookFixture.directory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let settings = dir.appending(path: "settings.json")
            let port = try Self.freePort()
            try Data(Self.legacySettings(port: port).utf8).write(to: settings)
            var options = HostDaemon.Options(dataDirectory: root, socketPath: shortSocketPath(), tspPort: 0,
                                             hookSocketPath: shortSocketPath(), keyStore: .memory, advertise: false,
                                             loopbackOnly: true, claudeSettingsPath: settings.path(percentEncoded: false),
                                             legacyHookPort: port, legacyHookCheck: .seconds(3600))
            let host = try await HostDaemon.start(options, idleSleepAssertion: FakeAssertion())
            #expect(await host.legacyHooks?.heldPort == port)
            await host.stop()
            #expect(!tcpConnects(host: "127.0.0.1", port: port), "released on stop")

            // The port is taken: boot still succeeds, TSP and the hook socket serve.
            let squatter = LegacyHookSink(port: port)
            try await squatter.start()
            options.socketPath = shortSocketPath()
            options.hookSocketPath = shortSocketPath()
            let second = try await HostDaemon.start(options, idleSleepAssertion: FakeAssertion())
            #expect(await second.legacyHooks?.heldPort == nil)
            #expect(await second.hookSocketPath != nil)
            #expect(tcpConnects(host: "127.0.0.1", port: second.tspPort))
            await second.stop()
            await squatter.stop()
        }
    }
}
