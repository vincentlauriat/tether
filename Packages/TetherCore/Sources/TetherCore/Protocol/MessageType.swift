import Foundation

/// TSP v1 message type codes (`u16` in the frame header). Codes are never reused.
///
/// `docs/protocol/tsp-v1.md` is the canonical table; keep the two in step.
public enum MessageType: UInt16, Sendable, Equatable, Hashable, CaseIterable {
    // 0x0001–0x0005 connection
    case hello = 0x0001
    case welcome = 0x0002
    case error = 0x0003
    case ping = 0x0004
    case pong = 0x0005
    // 0x0010–0x0016 sessions
    case sessionList = 0x0010
    case sessionUpdate = 0x0011
    case sessionCreate = 0x0012
    case sessionCreated = 0x0013
    case sessionKill = 0x0014
    case sessionRemove = 0x0015
    case sessionRestart = 0x0016
    // 0x0020–0x0022 attach and output cursor
    case attach = 0x0020
    case detach = 0x0021
    case ack = 0x0022
    // 0x0030–0x0034 output stream
    case output = 0x0030
    case replay = 0x0031
    case snapshotBegin = 0x0032
    case snapshotChunk = 0x0033
    case snapshotEnd = 0x0034
    // 0x0040–0x0042 input
    case input = 0x0040
    case inputAck = 0x0041
    case resize = 0x0042
    // 0x0050 events
    case event = 0x0050
    // 0x0060–0x0062 approvals
    case approvalRequest = 0x0060
    case approvalAnswer = 0x0061
    case approvalResolved = 0x0062
    // 0x0070–0x0072 devices
    case pushRegister = 0x0070
    case pairComplete = 0x0071
    case pairAccepted = 0x0072
    // 0x0080–0x0081 folders
    case folderList = 0x0080
    case folderListing = 0x0081
    // 0x0100–0x01FF host.* (local Unix socket only)
    case hostKeyImport = 0x0100
    case hostPairingIssue = 0x0101
    case hostPairingIssued = 0x0102
    case hostDeviceList = 0x0103
    case hostDevices = 0x0104
    case hostDeviceRevoke = 0x0105
    case hostSettingsGet = 0x0106
    case hostSettingsSet = 0x0107
    case hostSettings = 0x0108
    case hostOK = 0x0109
    case hostPairingCancel = 0x010A
    case hostSessionFocus = 0x010B
    case hostPushStatusGet = 0x010C
    case hostPushStatus = 0x010D

    /// The name used in the spec (`Hello`, `host.key_import`, …).
    public var name: String {
        switch self {
        case .hello: "Hello"
        case .welcome: "Welcome"
        case .error: "Error"
        case .ping: "Ping"
        case .pong: "Pong"
        case .sessionList: "SessionList"
        case .sessionUpdate: "SessionUpdate"
        case .sessionCreate: "SessionCreate"
        case .sessionCreated: "SessionCreated"
        case .sessionKill: "SessionKill"
        case .sessionRemove: "SessionRemove"
        case .sessionRestart: "SessionRestart"
        case .folderList: "FolderList"
        case .folderListing: "FolderListing"
        case .attach: "Attach"
        case .detach: "Detach"
        case .ack: "Ack"
        case .output: "Output"
        case .replay: "Replay"
        case .snapshotBegin: "SnapshotBegin"
        case .snapshotChunk: "SnapshotChunk"
        case .snapshotEnd: "SnapshotEnd"
        case .input: "Input"
        case .inputAck: "InputAck"
        case .resize: "Resize"
        case .event: "Event"
        case .approvalRequest: "ApprovalRequest"
        case .approvalAnswer: "ApprovalAnswer"
        case .approvalResolved: "ApprovalResolved"
        case .pushRegister: "PushRegister"
        case .pairComplete: "PairComplete"
        case .pairAccepted: "PairAccepted"
        case .hostKeyImport: "host.key_import"
        case .hostPairingIssue: "host.pairing_issue"
        case .hostPairingIssued: "host.pairing_issued"
        case .hostDeviceList: "host.device_list"
        case .hostDevices: "host.devices"
        case .hostDeviceRevoke: "host.device_revoke"
        case .hostSettingsGet: "host.settings_get"
        case .hostSettingsSet: "host.settings_set"
        case .hostSettings: "host.settings"
        case .hostOK: "host.ok"
        case .hostPairingCancel: "host.pairing_cancel"
        case .hostSessionFocus: "host.session_focus"
        case .hostPushStatusGet: "host.push_status_get"
        case .hostPushStatus: "host.push_status"
        }
    }

    public var direction: MessageDirection {
        switch self {
        case .error, .ping, .pong:
            .both
        case .hello, .sessionCreate, .sessionKill, .sessionRemove, .sessionRestart, .folderList, .attach, .detach, .ack, .input, .resize,
             .approvalAnswer, .pushRegister, .pairComplete,
             .hostKeyImport, .hostPairingIssue, .hostDeviceList, .hostDeviceRevoke,
             .hostSettingsGet, .hostSettingsSet, .hostPairingCancel, .hostSessionFocus, .hostPushStatusGet:
            .clientToHost
        case .welcome, .sessionList, .sessionUpdate, .sessionCreated, .output, .replay,
             .snapshotBegin, .snapshotChunk, .snapshotEnd, .inputAck, .event,
             .approvalRequest, .approvalResolved, .pairAccepted, .folderListing,
             .hostPairingIssued, .hostDevices, .hostSettings, .hostOK, .hostPushStatus:
            .hostToClient
        }
    }

    public var lane: Lane {
        switch self {
        case .input, .inputAck, .resize:
            .input
        case .output, .replay, .snapshotBegin, .snapshotChunk, .snapshotEnd:
            .bulk
        default:
            .control
        }
    }

    /// Data frames carry the binary header `session_id(16) | seq(u64 BE)` and raw bytes; the rest carry JSON.
    public var isData: Bool {
        switch self {
        case .output, .replay, .snapshotChunk, .input: true
        default: false
        }
    }

    /// `host.*` messages are accepted only on the local Unix socket and rejected on TCP with `host.local_only`.
    public var isHostOnly: Bool { rawValue >= 0x0100 && rawValue <= 0x01FF }
}
