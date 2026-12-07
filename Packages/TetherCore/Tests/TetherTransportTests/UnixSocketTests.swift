#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
@testable import TetherTransport

/// A short socket path under `/tmp` (`sun_path` is 104 bytes; the temporary directory is too deep).
func shortSocketPath() -> String {
    "/tmp/tth-\(UUID().uuidString.prefix(8).lowercased()).sock"
}

private func mode(_ path: String) -> mode_t {
    var info = stat()
    guard lstat(path, &info) == 0 else { return 0 }
    return info.st_mode
}

private func exists(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0
}

/// Reads until `count` bytes have arrived or the peer closes.
private func readAll(_ connection: UnixSocketConnection, count: Int) async -> Data {
    var out = Data()
    while out.count < count, let chunk = await connection.read() {
        out.append(chunk)
    }
    return out
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct UnixSocketTests {
    @Test func socketIsOwnerOnlyAndRemovedOnStop() throws {
        let path = shortSocketPath()
        let listener = try UnixSocketListener(path: path)
        #expect(mode(path) & S_IFMT == S_IFSOCK)
        #expect(mode(path) & 0o777 == 0o600)
        listener.stop()
        #expect(!exists(path))
    }

    @Test func foreignUIDIsClosedWithoutAByte() async throws {
        let path = shortSocketPath()
        let listener = try UnixSocketListener(path: path, allowedUID: getuid() &+ 1)
        defer { listener.stop() }
        let client = try UnixSocketConnection.connect(path: path)
        defer { client.close() }
        // EOF (or a reset, reported the same way): nothing was sent.
        #expect(await client.read() == nil)
        try await waitFor { listener.rejectedCount == 1 }
    }

    @Test func staleSocketIsReplaced() async throws {
        let path = shortSocketPath()
        let first = try UnixSocketListener(path: path)
        // Simulate a crash: the old socket file stays behind.
        let staleInode = inode(path)
        let second = try UnixSocketListener(path: path)
        defer { second.stop() }
        #expect(inode(path) != staleInode)
        first.stop()  // Not its socket any more: the path stays.
        #expect(exists(path))
        let client = try UnixSocketConnection.connect(path: path)
        client.close()
    }

    @Test func regularFileAtThePathIsRefused() throws {
        let path = shortSocketPath()
        #expect(FileManager.default.createFile(atPath: path, contents: Data("keep".utf8)))
        defer { unlink(path) }
        #expect(throws: UnixSocketError.notASocket(path)) {
            _ = try UnixSocketListener(path: path)
        }
        #expect(FileManager.default.contents(atPath: path) == Data("keep".utf8))
    }

    @Test func pathPastSunPathIsRefused() {
        let long = "/tmp/" + String(repeating: "x", count: 100) + ".sock"
        #expect(long.utf8.count > 104)
        #expect(throws: UnixSocketError.pathTooLong(long)) {
            _ = try UnixSocketListener(path: long)
        }
        #expect(throws: UnixSocketError.pathTooLong(long)) {
            _ = try UnixSocketConnection.connect(path: long)
        }
        // `sun_path` holds 104 bytes on Darwin and 108 on Linux, one of them the terminating NUL.
        #if canImport(Darwin)
        #expect(UnixSocketSupport.maxPathLength == 103)
        #else
        #expect(UnixSocketSupport.maxPathLength == 107)
        #endif
    }

    @Test func fourMiBRoundTrip() async throws {
        let path = shortSocketPath()
        let listener = try UnixSocketListener(path: path)
        defer { listener.stop() }
        var rng = SplitMix64(seed: 42)
        var words = [UInt64](repeating: 0, count: 512 * 1024)
        for index in words.indices { words[index] = rng.next() }
        let payload = words.withUnsafeBytes { Data($0) }

        let client = try UnixSocketConnection.connect(path: path)
        var iterator = listener.connections.makeAsyncIterator()
        let server = try #require(await iterator.next())
        #expect(server.peerUID == getuid())
        #expect(client.peerUID == getuid())

        // Echo server: send everything back.
        let echo = Task {
            while let chunk = await server.read() {
                try await server.write(chunk)
            }
        }
        async let sent: Void = client.write(payload)
        let received = await readAll(client, count: payload.count)
        try await sent
        #expect(received == payload)
        client.close()
        try await echo.value
        server.close()
    }

    @Test func closeEndsAPendingReadAndFailsWrites() async throws {
        let path = shortSocketPath()
        let listener = try UnixSocketListener(path: path)
        defer { listener.stop() }
        let client = try UnixSocketConnection.connect(path: path)
        var iterator = listener.connections.makeAsyncIterator()
        let server = try #require(await iterator.next())
        let pending = Task { await client.read() }
        try await Task.sleep(for: .milliseconds(50))
        client.close()
        #expect(await pending.value == nil)
        await #expect(throws: UnixSocketError.closed) { try await client.write(Data([1])) }
        #expect(await server.read() == nil, "the peer sees EOF")
        server.close()
    }

    private func inode(_ path: String) -> ino_t {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_ino : 0
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("timed out"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Deterministic test RNG.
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
