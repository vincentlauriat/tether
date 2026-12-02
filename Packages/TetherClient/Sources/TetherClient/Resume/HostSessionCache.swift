import Foundation
import TetherCore

/// Each paired host's last session list and when it was last seen live (epic-multi-agent-cockpit story 3): the
/// cockpit shows these rows, greyed and dated, while a host is connecting or offline (EXPERIENCE.md, connection
/// states: "Updated {age}", "Last seen {age}"). Non-secret (names, cwds, states, as `SessionInfo` carries them), kept
/// as `sessions-cache.json` next to `hosts.json` in the App Group container. Never holds terminal output.
public struct HostSessionCache: Sendable, Equatable, Codable {
    public static let fileName = "sessions-cache.json"

    public struct Entry: Sendable, Equatable, Codable {
        public var sessions: [SessionInfo]
        /// When the host was last seen live (Unix ms).
        public var seenAt: Int64

        public init(sessions: [SessionInfo], seenAt: Int64) {
            self.sessions = sessions
            self.seenAt = seenAt
        }

        public var seenDate: Date { Date(timeIntervalSince1970: TimeInterval(seenAt) / 1000) }
    }

    public var version = 1
    /// By `host_id`.
    public var hosts: [String: Entry] = [:]

    public init(hosts: [String: Entry] = [:]) {
        self.hosts = hosts
    }

    public static func defaultURL(directory: URL) -> URL {
        directory.appending(path: fileName)
    }

    /// The cache at `url`; empty when missing, unreadable or of another version.
    public static func load(from url: URL) -> HostSessionCache {
        guard let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(HostSessionCache.self, from: data), cache.version == 1 else {
            return HostSessionCache()
        }
        return cache
    }

    /// Records `sessions` for `hostID`, seen live at `seenAt`.
    public mutating func record(_ hostID: String, sessions: [SessionInfo], seenAt: Date) {
        hosts[hostID] = Entry(sessions: sessions, seenAt: Int64((seenAt.timeIntervalSince1970 * 1000).rounded()))
    }

    /// Keeps only the hosts still paired (a removed host leaves no rows behind).
    public mutating func retain(_ hostIDs: Set<String>) {
        hosts = hosts.filter { hostIDs.contains($0.key) }
    }

    /// Writes atomically, readable by this app only (`0600`).
    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
    }
}
