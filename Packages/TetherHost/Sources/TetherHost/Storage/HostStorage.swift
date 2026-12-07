#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
#if canImport(os)
import os
#endif
import TetherCore

/// The host root and its layout (AD-13). The contract is `docs/contracts/host-storage.md`.
///
/// Directories are mode 0700 and files 0600; JSON files use `snake_case` keys; `meta.json` is written atomically.
public struct HostStorage: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// `~/Library/Application Support/Tether/`.
    /// Linux: `$XDG_DATA_HOME/tether`, else `~/.local/share/tether` (XDG Base Directory).
    public static var defaultRoot: URL {
        #if canImport(Darwin)
        URL.applicationSupportDirectory.appending(path: "Tether", directoryHint: .isDirectory)
        #else
        let environment = ProcessInfo.processInfo.environment
        let base = environment["XDG_DATA_HOME"].flatMap { $0.hasPrefix("/") ? URL(filePath: $0, directoryHint: .isDirectory) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/share", directoryHint: .isDirectory)
        return base.appending(path: "tether", directoryHint: .isDirectory)
        #endif
    }

    public var hostSettingsURL: URL { root.appending(path: "host.json") }
    public var devicesURL: URL { root.appending(path: "devices.json") }
    public var eventsURL: URL { root.appending(path: "events.jsonl") }
    public var metricsURL: URL { root.appending(path: "metrics.jsonl") }
    /// The Claude Code hook listener's Unix socket (AD-10, `hook-api-v1.md` §2).
    public var hookSocketURL: URL { root.appending(path: "hooks.sock") }
    /// The previous event log, kept after one rotation.
    public var rotatedEventsURL: URL { root.appending(path: "events.1.jsonl") }
    public var sessionsURL: URL { root.appending(path: "sessions", directoryHint: .isDirectory) }

    public func sessionDirectory(_ id: WireID) -> URL {
        sessionsURL.appending(path: id.string, directoryHint: .isDirectory)
    }

    public func metaURL(_ id: WireID) -> URL { sessionDirectory(id).appending(path: "meta.json") }
    public func journalURL(_ id: WireID) -> URL { sessionDirectory(id).appending(path: "scrollback.log") }

    private static let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "storage")

    /// Creates the root and `sessions/` (0700), and resets their mode to 0700 if they already exist.
    public func prepare() throws(HostSessionError) {
        try Self.makePrivateDirectory(root)
        try Self.makePrivateDirectory(sessionsURL)
    }

    /// Reads `host.json`, with defaults for a missing file, missing keys or an unreadable file.
    public func readSettings() -> HostSettings {
        guard let data = try? Data(contentsOf: hostSettingsURL) else { return HostSettings() }
        do {
            return try JSONDecoder().decode(HostSettings.self, from: data)
        } catch {
            Self.logger.error("host.json is not valid; using default settings")
            return HostSettings()
        }
    }

    /// Creates `sessions/<id>/` (0700).
    func createSessionDirectory(_ id: WireID) throws(HostSessionError) {
        try Self.makePrivateDirectory(sessionDirectory(id))
    }

    /// Writes `meta.json` atomically (0600).
    func writeMeta(_ meta: SessionMeta) throws(HostSessionError) {
        let data: Data
        do {
            data = try SessionMeta.encoded(meta)
        } catch {
            throw .storage(path: metaURL(meta.sessionID).path(percentEncoded: false), errno: EINVAL)
        }
        try Self.writeAtomically(data, to: metaURL(meta.sessionID))
    }

    func readMeta(_ id: WireID) throws -> SessionMeta {
        try SessionMeta.decoded(Data(contentsOf: metaURL(id)))
    }

    /// The ids of the folders under `sessions/` whose names are session ids.
    func sessionIDs() -> [WireID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: sessionsURL.path(percentEncoded: false))) ?? []
        return names.compactMap { name in
            WireID(string: name).flatMap { $0.string == name ? $0 : nil }
        }
    }

    /// Size of `scrollback.log`, or 0 when it is missing.
    func journalSize(_ id: WireID) -> UInt64 {
        var info = stat()
        guard stat(journalURL(id).path(percentEncoded: false), &info) == 0 else { return 0 }
        return UInt64(max(info.st_size, 0))
    }

    func removeSession(_ id: WireID) throws {
        try FileManager.default.removeItem(at: sessionDirectory(id))
    }

    // MARK: - POSIX helpers

    static func makePrivateDirectory(_ url: URL) throws(HostSessionError) {
        let path = url.path(percentEncoded: false)
        if mkdir(path, 0o700) != 0 && errno != EEXIST {
            throw .storage(path: path, errno: errno)
        }
        if chmod(path, 0o700) != 0 {
            throw .storage(path: path, errno: errno)
        }
    }

    /// Opens `url` for writing with mode 0600; `flags` adds to `O_WRONLY | O_CREAT | O_CLOEXEC`.
    static func openPrivateFile(_ url: URL, flags: Int32) throws(HostSessionError) -> Int32 {
        let path = url.path(percentEncoded: false)
        let fd = open(path, O_WRONLY | O_CREAT | O_CLOEXEC | flags, 0o600)
        guard fd >= 0 else { throw .storage(path: path, errno: errno) }
        if fchmod(fd, 0o600) != 0 {
            let failure = errno
            close(fd)
            throw .storage(path: path, errno: failure)
        }
        return fd
    }

    /// Writes every byte of `bytes` to `fd`.
    static func writeAll(_ fd: Int32, _ bytes: UnsafeRawBufferPointer, path: String) throws(HostSessionError) {
        var offset = 0
        while offset < bytes.count {
            let n = Foundation.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                throw .storage(path: path, errno: n < 0 ? errno : EIO)
            }
        }
    }

    /// Writes `data` to a 0600 temporary file beside `url`, then renames it over `url`.
    static func writeAtomically(_ data: Data, to url: URL) throws(HostSessionError) {
        let temp = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).tmp-\(UUID().uuidString.lowercased())")
        let tempPath = temp.path(percentEncoded: false)
        let fd = try openPrivateFile(temp, flags: O_EXCL)
        do throws(HostSessionError) {
            try data.withUnsafeBytes { (bytes) throws(HostSessionError) in
                if bytes.count > 0 { try writeAll(fd, bytes, path: tempPath) }
            }
            if fsync(fd) != 0 { throw .storage(path: tempPath, errno: errno) }
        } catch {
            close(fd)
            unlink(tempPath)
            throw error
        }
        close(fd)
        if rename(tempPath, url.path(percentEncoded: false)) != 0 {
            let failure = errno
            unlink(tempPath)
            throw .storage(path: url.path(percentEncoded: false), errno: failure)
        }
    }
}
