import Foundation
import Testing
import TetherCore
@testable import TetherClient

/// The Mac-UI half of `Scripts/e2e-ios-pairing.sh` (E02 story 2.1) and `Scripts/e2e-ios-terminal.sh` (story 2.2): runs only when `TETHER_E2E_SOCKET` names the
/// socket of a smoke `tetherd`, and does one `TETHER_E2E_ACTION` over the local socket, writing its result to
/// `TETHER_E2E_OUT` (a file in the harness's temp directory; the URI holds the one-time code and is never printed).
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PairingE2EHelperTests {
    static let environment = ProcessInfo.processInfo.environment
    static let socketPath = environment["TETHER_E2E_SOCKET"]

    @Test(.enabled(if: socketPath != nil, "set TETHER_E2E_SOCKET (Scripts/e2e-ios-pairing.sh)"))
    func runTheRequestedHostAction() async throws {
        let action = try #require(Self.environment["TETHER_E2E_ACTION"])
        let out = URL(filePath: try #require(Self.environment["TETHER_E2E_OUT"]))
        let client = HostConnection(appVersion: "e2e")
        try await client.connect(socketPath: try #require(Self.socketPath))
        defer { Task { await client.disconnect() } }
        switch action {
        case "issue":
            try Data(try await client.issuePairingCode().uri.utf8).write(to: out, options: [.atomic])
        case "devices":
            let devices = try await client.listDevices().map { device -> [String: Any] in
                ["device_id": device.deviceID, "name": device.name, "last_seen_at": device.lastSeenAt ?? 0]
            }
            try JSONSerialization.data(withJSONObject: devices).write(to: out, options: [.atomic])
        case "create":
            // Scripts/e2e-ios-terminal.sh: a session made on the host, as the Mac menu would (iOS never creates).
            let argv = try JSONDecoder().decode([String].self, from: Data(try #require(Self.environment["TETHER_E2E_ARGV"]).utf8))
            let session = try await client.createSession(argv: argv, cwd: Self.environment["TETHER_E2E_CWD"],
                                                         name: Self.environment["TETHER_E2E_NAME"])
            try Data(session.sessionID.string.utf8).write(to: out, options: [.atomic])
        case "revoke":
            try await client.revokeDevice(try #require(Self.environment["TETHER_E2E_DEVICE"]))
            try Data("ok".utf8).write(to: out, options: [.atomic])
        default:
            Issue.record("unknown TETHER_E2E_ACTION \(action)")
        }
        print("e2e-helper: OK \(action)")
    }
}
