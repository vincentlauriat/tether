import Foundation
import Testing
import TetherCore
@testable import TetherClient

/// The multi-host session cache behind the cockpit's "Updated {age}" / "Last seen {age}" rows
/// (epic-multi-agent-cockpit story 3).
struct HostSessionCacheTests {
    func session(_ name: String, _ state: AgentStateName?) -> SessionInfo {
        SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 1,
                    name: name, cwd: "/tmp/\(name)", agentKind: .claudeCode, agentState: state)
    }

    @Test func severalHostsRoundTripWithTheirSeenTimes() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "thc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = HostSessionCache.defaultURL(directory: directory)
        #expect(HostSessionCache.load(from: url) == HostSessionCache(), "missing file: empty")

        var cache = HostSessionCache()
        let studio = [session("api", .waitingForApproval), session("web", .working)]
        let laptop = [session("docs", .idle)]
        cache.record("studio", sessions: studio, seenAt: Date(timeIntervalSince1970: 1_764_547_200))
        cache.record("laptop", sessions: laptop, seenAt: Date(timeIntervalSince1970: 1_764_547_260.5))
        try cache.save(to: url)

        let loaded = HostSessionCache.load(from: url)
        #expect(loaded.hosts["studio"]?.sessions == studio)
        #expect(loaded.hosts["laptop"]?.sessions == laptop)
        #expect(loaded.hosts["studio"]?.seenDate == Date(timeIntervalSince1970: 1_764_547_200))
        #expect(loaded.hosts["laptop"]?.seenAt == 1_764_547_260_500)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions]
        #expect((mode as? NSNumber)?.intValue == 0o600)

        // A new record replaces only its host; a removed host leaves nothing behind.
        var updated = loaded
        updated.record("studio", sessions: [], seenAt: Date(timeIntervalSince1970: 1_764_547_300))
        updated.retain(["studio"])
        try updated.save(to: url)
        let again = HostSessionCache.load(from: url)
        #expect(again.hosts.keys.sorted() == ["studio"] && again.hosts["studio"]?.sessions.isEmpty == true)
    }

    @Test func aDamagedOrNewerFileReadsAsEmpty() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "thc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = HostSessionCache.defaultURL(directory: directory)
        try Data("{not json".utf8).write(to: url)
        #expect(HostSessionCache.load(from: url).hosts.isEmpty)
        try Data(#"{"version":2,"hosts":{}}"#.utf8).write(to: url)
        #expect(HostSessionCache.load(from: url).hosts.isEmpty)
    }
}
