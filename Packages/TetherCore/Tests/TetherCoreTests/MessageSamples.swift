import Foundation
@testable import TetherCore

/// One full sample (every optional set) and one minimal sample (required fields only) per `MessageType`.
/// The exhaustive switches make a new `MessageType` case fail to compile until it has samples.
enum MessageSamples {
    static let sid = WireID(string: "0190f3a2-7b4c-7d10-8e2f-3a4b5c6d7e8f")!
    static let rid = WireID(string: "0190f3a2-7b4c-7d10-8e2f-000000000001")!
    static let eid = WireID(string: "0190f3a2-7b4c-7d10-8e2f-000000000002")!
    static let deviceID = "abcdefghijklmnopqrstuvwxyz234567"
    static let hostID = "q7rs2tuv3wxyz4abcdefghijklmnopqr"
    static let nonce = Base64URLBytes([0xFB, 0xFF, 0xBF, 0x00, 0x01, 0x02, 0x03, 0x04,
                                       0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x3E])
    static let proof = Base64URLBytes(Array(repeating: 0xFF, count: 32))

    static let fullSession = SessionInfo(
        sessionID: sid, state: .running, cols: 120, rows: 40, outSeq: 1_234_567, createdAt: 1_764_547_200_000,
        name: "claude — Tether", cwd: "/Users/owner/DevApps/Tether", agentKind: .claudeCode,
        agentState: .waitingForApproval, sizeOwner: deviceID, exitReason: .hostRestarted, exitCode: -1,
        hookSilent: true)
    static let minimalSession = SessionInfo(sessionID: sid, state: .exited, cols: 80, rows: 24, outSeq: 0,
                                            createdAt: 0)

    static let attrs: [String: JSONValue] = [
        "tool_name": .string("Bash"),
        "count": .int(3),
        "ratio": .double(0.5),
        "flag": .bool(true),
        "none": .null,
        "list": .array([.int(1), .string("x")]),
        "nested": .object(["inner_key": .int(Int64.min)]),
    ]

    static func full(_ type: MessageType) -> TSPMessage {
        switch type {
        case .hello:
            .hello(Hello(protoMin: 1, protoMax: 2, deviceID: deviceID, appVersion: "1.0.0 (42)",
                         resume: [ResumeCursor(sessionID: sid, outAck: .max, inNext: 17)], evAck: 9_000))
        case .welcome:
            .welcome(Welcome(proto: 1, hostID: hostID, hostVersion: "1.0.0", sessions: [fullSession, minimalSession],
                             evSeq: .max, hostName: "Studio Mac",
                             hostAddresses: ["192.168.1.20", "2001:db8:1:2::a", "100.64.0.1"],
                             features: [HostFeature.sessionRemove, HostFeature.sessionRestart, HostFeature.folderList]))
        case .error:
            .error(ProtocolError(.approvalNotPending, message: "already answered", ref: rid.string))
        case .ping: .ping(Ping(id: .max, sentAt: 1_764_547_200_123))
        case .pong: .pong(Pong(id: 7, sentAt: -1))
        case .sessionList: .sessionList(SessionList(sessions: [fullSession, minimalSession]))
        case .sessionUpdate:
            .sessionUpdate(SessionUpdate(sessionID: sid, state: .exited, name: "renamed", cwd: "/tmp",
                                         agentKind: .codex, agentState: .done, cols: 100, rows: 30,
                                         sizeOwner: deviceID, exitReason: .killed, exitCode: 137, removed: true,
                                         hookSilent: false))
        case .sessionCreate:
            .sessionCreate(SessionCreate(requestID: rid, argv: ["claude", "--resume", "a b"], cols: 120, rows: 40,
                                         cwd: "/Users/owner", agentKind: .claudeCode, name: "agent"))
        case .sessionCreated: .sessionCreated(SessionCreated(requestID: rid, session: fullSession))
        case .sessionKill: .sessionKill(SessionKill(sessionID: sid))
        case .sessionRemove: .sessionRemove(SessionRemove(sessionID: sid))
        case .sessionRestart: .sessionRestart(SessionRestart(requestID: rid, sessionID: sid, cols: 120, rows: 40))
        case .folderList: .folderList(FolderList(requestID: rid, path: "~/src"))
        case .folderListing:
            .folderListing(FolderListing(requestID: rid, path: "/Users/ada/src", folders: ["app", ".config", "été"],
                                         truncated: true))
        case .attach: .attach(Attach(sessionID: sid, fromOutSeq: 8_388_608, inNext: 3))
        case .detach: .detach(Detach(sessionID: sid))
        case .ack: .ack(Ack(sessionID: sid, outAck: .max))
        case .output: .output(DataFrame(sessionID: sid, seq: 0x0102_0304_0506_0708, bytes: Data("hello\r\n".utf8)))
        case .replay: .replay(DataFrame(sessionID: sid, seq: .max, bytes: Data([0x00, 0xFF, 0x1B, 0x5B])))
        case .snapshotBegin:
            .snapshotBegin(SnapshotBegin(sessionID: sid, snapSeq: 99, cols: 120, rows: 40, totalBytes: 65_537))
        case .snapshotChunk:
            .snapshotChunk(DataFrame(sessionID: sid, seq: 65_536, bytes: Data(repeating: 0x41, count: TSPLimits.maxDataBytes)))
        case .snapshotEnd: .snapshotEnd(SnapshotEnd(sessionID: sid, snapSeq: 99))
        case .input: .input(DataFrame(sessionID: sid, seq: 5, bytes: Data("ls\r".utf8)))
        case .inputAck: .inputAck(InputAck(sessionID: sid, inNext: 8))
        case .resize: .resize(Resize(sessionID: sid, cols: .max, rows: 1))
        case .event:
            .event(EventMessage(evSeq: 12, eventID: eid, kind: EventKind(rawValue: "tool_use"), at: 1_764_547_200_000,
                                sessionID: sid, agentKind: .claudeCode, attrs: attrs))
        case .approvalRequest:
            .approvalRequest(ApprovalRequest(
                requestID: rid, sessionID: sid, nonce: nonce, tool: "Bash", summary: "rm -rf build/ && make",
                createdAt: 1_764_547_200_000, expiresAt: 1_764_547_770_000,
                toolInput: .object(["command": .string("rm -rf build/"), "timeout": .int(120)]),
                sessionName: "claude — Tether", cwd: "/Users/owner/DevApps/Tether", agentKind: .claudeCode))
        case .approvalAnswer:
            .approvalAnswer(ApprovalAnswer(requestID: rid, nonce: nonce, decision: .deny, message: "not now", sessionID: sid))
        case .approvalResolved:
            .approvalResolved(ApprovalResolved(requestID: rid, sessionID: sid, outcome: .approved,
                                               at: 1_764_547_201_000, resolvedBy: deviceID, resolvedByName: "iPhone"))
        case .pushRegister:
            .pushRegister(PushRegister(token: String(repeating: "ab", count: 32), environment: .sandbox,
                                       bundleID: "fr.lauriat.tether.ios"))
        case .pairComplete: .pairComplete(PairComplete(deviceName: "iPhone", nonce: nonce, proof: proof))
        case .pairAccepted: .pairAccepted(PairAccepted(hostID: hostID, deviceID: deviceID, pairedAt: 1_764_547_200_000))
        case .hostKeyImport:
            .hostKeyImport(HostKeyImport(requestID: rid, keyID: "ABC123DEFG", teamID: "TEAM123456",
                                         privateKeyPEM: "-----BEGIN PRIVATE KEY-----\nMIGT\n-----END PRIVATE KEY-----\n"))
        case .hostPairingIssue: .hostPairingIssue(HostRequest(requestID: rid))
        case .hostPairingIssued:
            .hostPairingIssued(HostPairingIssued(requestID: rid, uri: "tether://pair?v=1&host=\(hostID)",
                                                 expiresAt: 1_764_547_500_000))
        case .hostDeviceList: .hostDeviceList(HostRequest(requestID: rid))
        case .hostDevices:
            .hostDevices(HostDevices(requestID: rid, devices: [
                PairedDeviceInfo(deviceID: deviceID, name: "iPhone", pairedAt: 1, lastSeenAt: 2),
                PairedDeviceInfo(deviceID: hostID, name: "iPad", pairedAt: 3),
            ]))
        case .hostDeviceRevoke: .hostDeviceRevoke(HostDeviceRevoke(requestID: rid, deviceID: deviceID))
        case .hostSettingsGet: .hostSettingsGet(HostRequest(requestID: rid))
        case .hostSettingsSet:
            .hostSettingsSet(HostSettingsPayload(requestID: rid, settings: ["ring_mib": .int(16)]))
        case .hostSettings:
            .hostSettings(HostSettingsPayload(requestID: rid, settings: ["ring_mib": .int(16), "power_assertion": .bool(true)]))
        case .hostOK: .hostOK(HostRequest(requestID: rid))
        case .hostPairingCancel: .hostPairingCancel(HostRequest(requestID: rid))
        case .hostSessionFocus: .hostSessionFocus(HostSessionFocus(requestID: rid, sessionID: sid, focused: true))
        case .hostPushStatusGet: .hostPushStatusGet(HostRequest(requestID: rid))
        case .hostPushStatus: .hostPushStatus(HostPushStatus(requestID: rid, state: .ready, keyID: "ABC123DEFG", teamID: "TEAM123456"))
        }
    }

    static func minimal(_ type: MessageType) -> TSPMessage {
        switch type {
        case .hello: .hello(Hello(protoMin: 1, protoMax: 1, deviceID: deviceID, appVersion: "1"))
        case .welcome: .welcome(Welcome(proto: 1, hostID: hostID, hostVersion: "1", sessions: [], evSeq: 0))
        case .error: .error(ProtocolError(code: "future.code", message: "", fatal: false))
        case .ping: .ping(Ping(id: 0, sentAt: 0))
        case .pong: .pong(Pong(id: 0, sentAt: 0))
        case .sessionList: .sessionList(SessionList(sessions: []))
        case .sessionUpdate: .sessionUpdate(SessionUpdate(sessionID: sid))
        case .sessionCreate: .sessionCreate(SessionCreate(requestID: rid, argv: [], cols: 80, rows: 24))
        case .sessionCreated: .sessionCreated(SessionCreated(requestID: rid, session: minimalSession))
        case .sessionKill: .sessionKill(SessionKill(sessionID: sid))
        case .sessionRemove: .sessionRemove(SessionRemove(sessionID: sid))
        case .sessionRestart: .sessionRestart(SessionRestart(requestID: rid, sessionID: sid, cols: 80, rows: 24))
        case .folderList: .folderList(FolderList(requestID: rid))
        case .folderListing: .folderListing(FolderListing(requestID: rid, path: "/", folders: []))
        case .attach: .attach(Attach(sessionID: sid, fromOutSeq: 0, inNext: 0))
        case .detach: .detach(Detach(sessionID: sid))
        case .ack: .ack(Ack(sessionID: sid, outAck: 0))
        case .output: .output(DataFrame(sessionID: sid, seq: 0, bytes: Data()))
        case .replay: .replay(DataFrame(sessionID: sid, seq: 0, bytes: Data()))
        case .snapshotBegin: .snapshotBegin(SnapshotBegin(sessionID: sid, snapSeq: 0, cols: 80, rows: 24))
        case .snapshotChunk: .snapshotChunk(DataFrame(sessionID: sid, seq: 0, bytes: Data()))
        case .snapshotEnd: .snapshotEnd(SnapshotEnd(sessionID: sid, snapSeq: 0))
        case .input: .input(DataFrame(sessionID: sid, seq: 0, bytes: Data()))
        case .inputAck: .inputAck(InputAck(sessionID: sid, inNext: 0))
        case .resize: .resize(Resize(sessionID: sid, cols: 80, rows: 24))
        case .event: .event(EventMessage(evSeq: 0, eventID: eid, kind: EventKind(rawValue: "stop"), at: 0))
        case .approvalRequest:
            .approvalRequest(ApprovalRequest(requestID: rid, sessionID: sid, nonce: Base64URLBytes([]), tool: "",
                                             summary: "", createdAt: 0, expiresAt: 0))
        case .approvalAnswer: .approvalAnswer(ApprovalAnswer(requestID: rid, nonce: nonce, decision: .approve))
        case .approvalResolved:
            .approvalResolved(ApprovalResolved(requestID: rid, sessionID: sid, outcome: .expired, at: 0))
        case .pushRegister: .pushRegister(PushRegister(token: "00", environment: .production, bundleID: "b"))
        case .pairComplete: .pairComplete(PairComplete(deviceName: "", nonce: nonce, proof: proof))
        case .pairAccepted: .pairAccepted(PairAccepted(hostID: hostID, deviceID: deviceID, pairedAt: 0))
        case .hostKeyImport: .hostKeyImport(HostKeyImport(requestID: rid, keyID: "k", teamID: "t", privateKeyPEM: "p"))
        case .hostPairingIssue: .hostPairingIssue(HostRequest(requestID: rid))
        case .hostPairingIssued: .hostPairingIssued(HostPairingIssued(requestID: rid, uri: "tether://pair", expiresAt: 0))
        case .hostDeviceList: .hostDeviceList(HostRequest(requestID: rid))
        case .hostDevices: .hostDevices(HostDevices(requestID: rid, devices: []))
        case .hostDeviceRevoke: .hostDeviceRevoke(HostDeviceRevoke(requestID: rid, deviceID: deviceID))
        case .hostSettingsGet: .hostSettingsGet(HostRequest(requestID: rid))
        case .hostSettingsSet: .hostSettingsSet(HostSettingsPayload(requestID: rid, settings: [:]))
        case .hostSettings: .hostSettings(HostSettingsPayload(requestID: rid, settings: [:]))
        case .hostOK: .hostOK(HostRequest(requestID: rid))
        case .hostPairingCancel: .hostPairingCancel(HostRequest(requestID: rid))
        case .hostSessionFocus: .hostSessionFocus(HostSessionFocus(requestID: rid, sessionID: sid, focused: false))
        case .hostPushStatusGet: .hostPushStatusGet(HostRequest(requestID: rid))
        case .hostPushStatus: .hostPushStatus(HostPushStatus(requestID: rid, state: .notConfigured))
        }
    }

    /// Top-level JSON keys every control message must carry (mirrors the spec's field tables).
    static func requiredKeys(_ type: MessageType) -> Set<String> {
        switch type {
        case .hello: ["proto_min", "proto_max", "device_id", "app_version", "resume"]
        case .welcome: ["proto", "host_id", "host_version", "sessions", "ev_seq"]
        case .error: ["code", "message", "fatal"]
        case .ping, .pong: ["id", "sent_at"]
        case .sessionList: ["sessions"]
        case .sessionUpdate, .sessionKill, .sessionRemove, .detach: ["session_id"]
        case .sessionRestart: ["request_id", "session_id", "cols", "rows"]
        case .folderList: ["request_id"]
        case .folderListing: ["request_id", "path", "folders"]
        case .sessionCreate: ["request_id", "argv", "cols", "rows"]
        case .sessionCreated: ["request_id", "session"]
        case .attach: ["session_id", "from_out_seq", "in_next"]
        case .ack: ["session_id", "out_ack"]
        case .snapshotBegin: ["session_id", "snap_seq", "cols", "rows"]
        case .snapshotEnd: ["session_id", "snap_seq"]
        case .inputAck: ["session_id", "in_next"]
        case .resize: ["session_id", "cols", "rows"]
        case .event: ["ev_seq", "event_id", "kind", "at"]
        case .approvalRequest: ["request_id", "session_id", "nonce", "tool", "summary", "created_at", "expires_at"]
        case .approvalAnswer: ["request_id", "nonce", "decision"]
        case .approvalResolved: ["request_id", "session_id", "outcome", "at"]
        case .pushRegister: ["token", "environment", "bundle_id"]
        case .pairComplete: ["device_name", "nonce", "proof"]
        case .pairAccepted: ["host_id", "device_id", "paired_at"]
        case .hostKeyImport: ["request_id", "key_id", "team_id", "private_key_pem"]
        case .hostPairingIssue, .hostDeviceList, .hostSettingsGet, .hostOK, .hostPairingCancel: ["request_id"]
        case .hostPairingIssued: ["request_id", "uri", "expires_at"]
        case .hostDevices: ["request_id", "devices"]
        case .hostDeviceRevoke: ["request_id", "device_id"]
        case .hostSettingsSet, .hostSettings: ["request_id", "settings"]
        case .hostSessionFocus: ["request_id", "session_id", "focused"]
        case .hostPushStatusGet: ["request_id"]
        case .hostPushStatus: ["request_id", "state"]
        case .output, .replay, .snapshotChunk, .input: []
        }
    }

    static var controlTypes: [MessageType] { MessageType.allCases.filter { !$0.isData } }
}

/// Deterministic PRNG for the fuzz tests (SplitMix64).
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Test helpers.
enum Wire {
    /// Builds a raw frame with an arbitrary type code and payload.
    static func frame(type: UInt16, payload: some Collection<UInt8>) -> [UInt8] {
        let length = UInt32(2 + payload.count)
        return [UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF),
                UInt8(type >> 8), UInt8(type & 0xFF)] + Array(payload)
    }

    /// Decodes every message in `bytes`, feeding them in one go.
    static func decodeAll(_ bytes: some Sequence<UInt8>) throws(TetherError) -> [TSPMessage] {
        var decoder = FrameDecoder()
        decoder.append(bytes)
        var out: [TSPMessage] = []
        while let message = try decoder.next() {
            out.append(message)
        }
        return out
    }

    static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
