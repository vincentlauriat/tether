import Foundation
import Testing
import TetherCore
@testable import TetherClient

/// The Mac-UI half of `Scripts/e2e-ios-pairing.sh` (E02 story 2.1), `Scripts/e2e-ios-terminal.sh` (story 2.2) and
/// `Scripts/e2e-ios-size.sh` (story 2.5, the Mac as the other attached client): runs only when `TETHER_E2E_SOCKET` names the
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
        let welcome = try await client.connect(socketPath: try #require(Self.socketPath))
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
        case "info":
            // Story 2.5: the size as the host lists it, read without acting (no Input, no Resize, no claim); the cockpit
            // e2e (epic-multi-agent-cockpit story 1) reads the host-side states from the same record.
            let sessions = welcome.sessions.map { session -> [String: Any] in
                ["session_id": session.sessionID.string, "cols": Int(session.cols), "rows": Int(session.rows),
                 "size_owner": session.sizeOwner ?? "", "name": session.name ?? "", "state": session.state.rawValue,
                 "agent_state": session.agentState?.rawValue ?? "", "hook_silent": session.hookSilent ?? false,
                 "exit_code": session.exitCode.map { Int($0) } ?? -1]
            }
            try JSONSerialization.data(withJSONObject: sessions).write(to: out, options: [.atomic])
        case "drive":
            // Story 2.5: the Mac attached to a session: optional `TETHER_E2E_RESIZE` ("100x30") then optional
            // `TETHER_E2E_TYPE`, held `TETHER_E2E_HOLD_MS`; writes the `size_owner`s announced meanwhile. Leaving
            // (disconnect) is the owner detaching. `TETHER_E2E_READY` names a file written once attached.
            let sessionText = try #require(Self.environment["TETHER_E2E_SESSION"])
            let id = try #require(WireID(string: sessionText))
            let owners = OwnerLog()
            let watch = Task { for await event in client.events { owners.note(event, id) } }
            try await client.attach(id, from: nil)
            // The attach's InputAck carries the host's input cursor for `local` (an earlier helper run typed); input
            // sent before it would be numbered from 0 and dropped as a resend (TSP §8).
            for _ in 0..<100 where !owners.acked {
                try await Task.sleep(for: .milliseconds(50))
            }
            if let ready = Self.environment["TETHER_E2E_READY"] {
                // Attached: the harness may act on the other client now (the helper's build takes a while).
                try Data("ok".utf8).write(to: URL(filePath: ready), options: [.atomic])
            }
            if let resize = Self.environment["TETHER_E2E_RESIZE"] {
                let parts = resize.split(separator: "x").compactMap { UInt16($0) }
                try await client.resize(id, cols: parts[0], rows: parts[1])
            }
            if let text = Self.environment["TETHER_E2E_TYPE"] {
                await client.send(input: Data(text.utf8), to: id)
                try await waitForAck(client, id)
            }
            try await Task.sleep(for: .milliseconds(Int(Self.environment["TETHER_E2E_HOLD_MS"] ?? "500") ?? 500))
            watch.cancel()
            try JSONSerialization.data(withJSONObject: ["owners": owners.all]).write(to: out, options: [.atomic])
        case "key-import":
            // E03 story 4 (Scripts/e2e-ios-push.sh): a throwaway key from `TETHER_E2E_KEY_FILE`, as the Mac row sends it.
            let pem = try String(contentsOf: URL(filePath: try #require(Self.environment["TETHER_E2E_KEY_FILE"])),
                                 encoding: .utf8)
            try await client.importAPNsKey(keyID: "E2EKEY0001", teamID: "E2ETEAM001", privateKeyPEM: pem)
            let status = try await client.pushStatus()
            try Data(status.state.rawValue.utf8).write(to: out, options: [.atomic])
        case "revoke":
            try await client.revokeDevice(try #require(Self.environment["TETHER_E2E_DEVICE"]))
            try Data("ok".utf8).write(to: out, options: [.atomic])
        default:
            Issue.record("unknown TETHER_E2E_ACTION \(action)")
        }
        print("e2e-helper: OK \(action)")
    }

    private func waitForAck(_ client: HostConnection, _ id: WireID) async throws {
        for _ in 0..<100 where await client.unackedInputCount(id) > 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// The `size_owner` values announced for one session, in order, and whether the attach's `InputAck` came.
final class OwnerLog: @unchecked Sendable {
    private let lock = NSLock()
    private var owners: [String] = []

    private var ackSeen = false
    var acked: Bool { lock.withLock { ackSeen } }

    func note(_ event: ClientEvent, _ id: WireID) {
        if case .inputAck(let ack) = event, ack.sessionID == id { lock.withLock { ackSeen = true } }
        guard case .sessionUpdate(let update) = event, update.sessionID == id, let owner = update.sizeOwner else { return }
        lock.withLock { owners.append(owner) }
    }

    var all: [String] { lock.withLock { owners } }
}
