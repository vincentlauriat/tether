#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Synchronization
import Testing
import TetherCore
@testable import TetherHost

struct TimedOut: Error, CustomStringConvertible {
    var description: String
}

/// A fresh temporary host root; removed after `body`, even when it throws.
func withTempRoot<T>(_ body: (URL) async throws -> T) async throws -> T {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "tether-host-tests-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
    do {
        let result = try await body(root)
        try? FileManager.default.removeItem(at: root)
        return result
    } catch {
        try? FileManager.default.removeItem(at: root)
        throw error
    }
}

/// A registry on `root`; always shut down (every child reaped) after `body`, even when it throws.
func withRegistry<T>(root: URL, settings: HostSettings? = nil, flushInterval: Duration = .milliseconds(200),
                     clock: @escaping @Sendable () -> Date = { Date() },
                     killGrace: Duration = SessionRegistry.defaultKillGrace,
                     _ body: (SessionRegistry, HostStorage) async throws -> T) async throws -> T {
    let storage = HostStorage(root: root)
    let registry = try SessionRegistry(storage: storage, settings: settings, flushInterval: flushInterval, clock: clock,
                                       killGrace: killGrace)
    do {
        let result = try await body(registry, storage)
        await registry.shutdown()
        return result
    } catch {
        await registry.shutdown()
        throw error
    }
}

/// A registry on a fresh temporary root, shut down and deleted afterwards.
func withRegistry<T>(settings: HostSettings? = nil, flushInterval: Duration = .milliseconds(200),
                     _ body: (SessionRegistry, HostStorage) async throws -> T) async throws -> T {
    try await withTempRoot { root in
        try await withRegistry(root: root, settings: settings, flushInterval: flushInterval, body)
    }
}

/// Polls `condition` every 20 ms until it holds or `timeout` passes.
func waitUntil(_ what: String, timeout: Duration = .seconds(10), _ condition: () async throws -> Bool) async throws {
    let deadline = SuspendingClock.now + timeout
    while try await !condition() {
        guard SuspendingClock.now < deadline else { throw TimedOut(description: "timed out waiting for \(what)") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

extension SessionActor {
    /// Everything still in the ring.
    func ringBytes() -> Data {
        replay(from: ringWindow.oldest) ?? Data()
    }

    func ringText() -> String {
        String(decoding: ringBytes(), as: UTF8.self)
    }
}

func waitForOutput(_ session: SessionActor, containing needle: String, timeout: Duration = .seconds(10)) async throws {
    try await waitUntil("output containing \(needle.debugDescription)", timeout: timeout) {
        await session.ringText().contains(needle)
    }
}

/// Waits until the output head has not moved for `quiet`.
func waitForQuiet(_ session: SessionActor, minimum: UInt64 = 1, quiet: Duration = .milliseconds(300)) async throws {
    var last = await session.outSeq
    var stableSince = SuspendingClock.now
    let deadline = SuspendingClock.now + .seconds(10)
    while true {
        try await Task.sleep(for: .milliseconds(20))
        let now = await session.outSeq
        if now != last {
            last = now
            stableSince = SuspendingClock.now
        } else if now >= minimum && SuspendingClock.now - stableSince >= quiet {
            return
        }
        guard SuspendingClock.now < deadline else { throw TimedOut(description: "timed out waiting for quiet output") }
    }
}

/// True while `pid` names a process (zombies included).
func isAlive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
}

/// Open descriptors of this process on files under `root` (`F_GETPATH`, or `/proc/self/fd` on Linux). A process-wide count would move with every
/// suite running in parallel (sockets, other registries); this one only with the files of the test's own root.
func openDescriptorCount(under root: URL) -> Int {
    let prefix = realPath(root)
    #if canImport(Darwin)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? []
    return names.compactMap(Int32.init).filter { fd in
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return false }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }.hasPrefix(prefix)
    }.count
    #else
    // Linux has no F_GETPATH: each /proc/self/fd entry is a link to the open file.
    let directory = "/proc/self/fd"
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
    return names.filter { name in
        let target = try? FileManager.default.destinationOfSymbolicLink(atPath: "\(directory)/\(name)")
        return target?.hasPrefix(prefix) ?? false
    }.count
    #endif
}

func posixMode(_ url: URL) -> mode_t {
    var info = stat()
    guard stat(url.path(percentEncoded: false), &info) == 0 else { return 0 }
    return info.st_mode & 0o777
}

func realPath(_ url: URL) -> String {
    guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return url.path(percentEncoded: false) }
    defer { free(resolved) }
    return String(cString: resolved)
}

func readMetaFile(_ storage: HostStorage, _ id: WireID) throws -> SessionMeta {
    try SessionMeta.decoded(Data(contentsOf: storage.metaURL(id)))
}

func readJSONObject(_ url: URL) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
}

/// Collects tapped output until `stop` holds for the bytes so far; checks that offsets are contiguous.
func collect(_ stream: AsyncStream<OutputChunk>, from startSeq: UInt64,
             until stop: (Data) -> Bool) async -> Data {
    var collected = Data()
    for await chunk in stream {
        #expect(chunk.seq == startSeq + UInt64(collected.count), "tap offsets are contiguous")
        collected.append(chunk.bytes)
        if stop(collected) { break }
    }
    return collected
}

extension Data {
    /// True when the last `window` bytes contain `marker`.
    func tailContains(_ marker: String, window: Int = 64 * 1024) -> Bool {
        let tail = suffix(window)
        return tail.range(of: Data(marker.utf8)) != nil
    }
}

/// A clock the tests move by hand.
final class TestClock: Sendable {
    private let current = Mutex(Date(timeIntervalSince1970: 1_764_547_200))

    var now: Date { current.withLock { $0 } }

    func advance(_ seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}
