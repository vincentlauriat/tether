import Foundation
import Synchronization
import Testing
import TetherCore
@testable import TetherClient

/// The client half of `Scripts/smoke-tetherd.sh` (story 1.6): runs only when `TETHER_SMOKE_SOCKET` names the socket
/// of a `tetherd` started by that script, and is skipped otherwise.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct DaemonSmokeTests {
    static let socketPath = ProcessInfo.processInfo.environment["TETHER_SMOKE_SOCKET"]

    @Test(.enabled(if: socketPath != nil, "set TETHER_SMOKE_SOCKET (Scripts/smoke-tetherd.sh)"))
    func aClientCreatesAttachesAndKillsASessionOnTheRealDaemon() async throws {
        let client = HostConnection(appVersion: "smoke")
        let events = client.events
        let welcome = try await client.connect(socketPath: try #require(Self.socketPath))
        #expect(welcome.hostID.count == 26, "host_id is the identity id")
        #expect(try await client.listDevices().isEmpty, "a fresh data dir has no paired device")

        let marker = "tether-smoke-\(UInt32.random(in: 0...UInt32.max))"
        let session = try await client.createSession(argv: ["/bin/sh", "-c", "echo \(marker); exec cat"],
                                                     name: "smoke")
        try await client.attach(session.sessionID)
        let seen = Mutex(Data())
        _ = try await next(events, timeout: .seconds(10)) { event -> Bool? in
            switch event {
            case .output(let id, _, let bytes) where id == session.sessionID: seen.withLock { $0.append(bytes) }
            case .replay(let id, _, let bytes) where id == session.sessionID: seen.withLock { $0.append(bytes) }
            default: break
            }
            return seen.withLock { String(decoding: $0, as: UTF8.self) }.contains(marker) ? true : nil
        }
        try await client.kill(session.sessionID)
        _ = try await next(events, timeout: .seconds(10)) { event -> Bool? in
            if case .sessionUpdate(let update) = event, update.sessionID == session.sessionID,
               update.state == .exited { return true }
            return nil
        }
        await client.disconnect()
        print("smoke-client: OK \(welcome.hostID) host_version=\(welcome.hostVersion)")
    }
}
