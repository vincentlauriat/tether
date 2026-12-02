import Foundation
import TetherCore

/// The open terminal's screen, kept on disk while the app is in the background so a relaunch after the app was killed
/// shows the last screen at once, dimmed, then goes live from its stored cursor (story 2.3 AC7).
///
/// `bytes` are what the terminal drew since its last reset point (offset 0 or a snapshot), so feeding them to a fresh
/// terminal rebuilds its screen and modes exactly; `cursor` is the output offset they end at. When the bytes outgrew
/// `limit`, only a tail is kept (`exact == false`): it is shown, but the terminal restarts from offset 0.
public struct TerminalScreenCache: Sendable, Equatable, Codable {
    public var hostID: String
    public var session: SessionInfo
    public var cursor: UInt64
    /// Line feeds in the output below `cursor` (for the gap marker's line count).
    public var lineFeeds: UInt64
    public var exact: Bool
    public var bytes: Data

    /// Most bytes kept.
    public static let limit = 2 * 1024 * 1024

    public init(hostID: String, session: SessionInfo, cursor: UInt64, lineFeeds: UInt64, exact: Bool, bytes: Data) {
        self.hostID = hostID
        self.session = session
        self.cursor = cursor
        self.lineFeeds = lineFeeds
        self.exact = exact
        self.bytes = bytes
    }

    enum CodingKeys: String, CodingKey {
        case hostID = "host_id"
        case session, cursor
        case lineFeeds = "line_feeds"
        case exact, bytes
    }

    /// The app's cache file (Caches: the system may purge it, which only costs the dimmed first screen).
    public static func defaultURL() -> URL {
        URL.cachesDirectory.appending(path: "terminal-screen.json")
    }

    public static func load(from url: URL) -> TerminalScreenCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TerminalScreenCache.self, from: data)
    }

    public func save(to url: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public static func clear(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
