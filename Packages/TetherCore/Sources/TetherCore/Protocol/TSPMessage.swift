import Foundation

/// One TSP v1 message: its type and its decoded payload.
public enum TSPMessage: Sendable, Equatable {
    case hello(Hello)
    case welcome(Welcome)
    case error(ProtocolError)
    case ping(Ping)
    case pong(Pong)
    case sessionList(SessionList)
    case sessionUpdate(SessionUpdate)
    case sessionCreate(SessionCreate)
    case sessionCreated(SessionCreated)
    case sessionKill(SessionKill)
    case sessionRemove(SessionRemove)
    case sessionRestart(SessionRestart)
    case folderList(FolderList)
    case folderListing(FolderListing)
    case attach(Attach)
    case detach(Detach)
    case ack(Ack)
    case output(DataFrame)
    case replay(DataFrame)
    case snapshotBegin(SnapshotBegin)
    case snapshotChunk(DataFrame)
    case snapshotEnd(SnapshotEnd)
    case input(DataFrame)
    case inputAck(InputAck)
    case resize(Resize)
    case event(EventMessage)
    case approvalRequest(ApprovalRequest)
    case approvalAnswer(ApprovalAnswer)
    case approvalResolved(ApprovalResolved)
    case pushRegister(PushRegister)
    case pairComplete(PairComplete)
    case pairAccepted(PairAccepted)
    case hostKeyImport(HostKeyImport)
    case hostPairingIssue(HostRequest)
    case hostPairingIssued(HostPairingIssued)
    case hostDeviceList(HostRequest)
    case hostDevices(HostDevices)
    case hostDeviceRevoke(HostDeviceRevoke)
    case hostSettingsGet(HostRequest)
    case hostSettingsSet(HostSettingsPayload)
    case hostSettings(HostSettingsPayload)
    case hostOK(HostRequest)
    case hostPairingCancel(HostRequest)
    case hostSessionFocus(HostSessionFocus)
    case hostPushStatusGet(HostRequest)
    case hostPushStatus(HostPushStatus)

    public var type: MessageType {
        switch self {
        case .hello: .hello
        case .welcome: .welcome
        case .error: .error
        case .ping: .ping
        case .pong: .pong
        case .sessionList: .sessionList
        case .sessionUpdate: .sessionUpdate
        case .sessionCreate: .sessionCreate
        case .sessionCreated: .sessionCreated
        case .sessionKill: .sessionKill
        case .sessionRemove: .sessionRemove
        case .sessionRestart: .sessionRestart
        case .folderList: .folderList
        case .folderListing: .folderListing
        case .attach: .attach
        case .detach: .detach
        case .ack: .ack
        case .output: .output
        case .replay: .replay
        case .snapshotBegin: .snapshotBegin
        case .snapshotChunk: .snapshotChunk
        case .snapshotEnd: .snapshotEnd
        case .input: .input
        case .inputAck: .inputAck
        case .resize: .resize
        case .event: .event
        case .approvalRequest: .approvalRequest
        case .approvalAnswer: .approvalAnswer
        case .approvalResolved: .approvalResolved
        case .pushRegister: .pushRegister
        case .pairComplete: .pairComplete
        case .pairAccepted: .pairAccepted
        case .hostKeyImport: .hostKeyImport
        case .hostPairingIssue: .hostPairingIssue
        case .hostPairingIssued: .hostPairingIssued
        case .hostDeviceList: .hostDeviceList
        case .hostDevices: .hostDevices
        case .hostDeviceRevoke: .hostDeviceRevoke
        case .hostSettingsGet: .hostSettingsGet
        case .hostSettingsSet: .hostSettingsSet
        case .hostSettings: .hostSettings
        case .hostOK: .hostOK
        case .hostPairingCancel: .hostPairingCancel
        case .hostSessionFocus: .hostSessionFocus
        case .hostPushStatusGet: .hostPushStatusGet
        case .hostPushStatus: .hostPushStatus
        }
    }

    public var lane: Lane { type.lane }

    // MARK: Encoding

    /// The complete frame: `length u32 BE | type u16 BE | payload`.
    ///
    /// Throws `payloadTooLarge` for a data frame above 64 KiB and `frameTooLarge` for a control
    /// payload that would push `length` above 1 MiB.
    public func encodedFrame() throws(TetherError) -> Data {
        let payload = try encodedPayload()
        let length = TSPLimits.minFrameLength + payload.count
        guard length <= TSPLimits.maxFrameLength else { throw .frameTooLarge }
        var out = Data(capacity: 4 + length)
        let length32 = UInt32(length)
        let code = type.rawValue
        out.append(contentsOf: [UInt8(truncatingIfNeeded: length32 >> 24), UInt8(truncatingIfNeeded: length32 >> 16),
                                UInt8(truncatingIfNeeded: length32 >> 8), UInt8(truncatingIfNeeded: length32),
                                UInt8(truncatingIfNeeded: code >> 8), UInt8(truncatingIfNeeded: code)])
        out.append(payload)
        return out
    }

    /// The payload alone: binary for data frames, UTF-8 JSON for control frames.
    public func encodedPayload() throws(TetherError) -> Data {
        switch self {
        case .output(let f), .replay(let f), .snapshotChunk(let f), .input(let f): return try f.encodedPayload()
        case .hello(let m): return try JSONCoding.encode(m)
        case .welcome(let m): return try JSONCoding.encode(m)
        case .error(let m): return try JSONCoding.encode(m)
        case .ping(let m): return try JSONCoding.encode(m)
        case .pong(let m): return try JSONCoding.encode(m)
        case .sessionList(let m): return try JSONCoding.encode(m)
        case .sessionUpdate(let m): return try JSONCoding.encode(m)
        case .sessionCreate(let m): return try JSONCoding.encode(m)
        case .sessionCreated(let m): return try JSONCoding.encode(m)
        case .sessionKill(let m): return try JSONCoding.encode(m)
        case .sessionRemove(let m): return try JSONCoding.encode(m)
        case .sessionRestart(let m): return try JSONCoding.encode(m)
        case .folderList(let m): return try JSONCoding.encode(m)
        case .folderListing(let m): return try JSONCoding.encode(m)
        case .attach(let m): return try JSONCoding.encode(m)
        case .detach(let m): return try JSONCoding.encode(m)
        case .ack(let m): return try JSONCoding.encode(m)
        case .snapshotBegin(let m): return try JSONCoding.encode(m)
        case .snapshotEnd(let m): return try JSONCoding.encode(m)
        case .inputAck(let m): return try JSONCoding.encode(m)
        case .resize(let m): return try JSONCoding.encode(m)
        case .event(let m): return try JSONCoding.encode(m)
        case .approvalRequest(let m): return try JSONCoding.encode(m)
        case .approvalAnswer(let m): return try JSONCoding.encode(m)
        case .approvalResolved(let m): return try JSONCoding.encode(m)
        case .pushRegister(let m): return try JSONCoding.encode(m)
        case .pairComplete(let m): return try JSONCoding.encode(m)
        case .pairAccepted(let m): return try JSONCoding.encode(m)
        case .hostKeyImport(let m): return try JSONCoding.encode(m)
        case .hostPairingIssue(let m), .hostDeviceList(let m), .hostSettingsGet(let m), .hostOK(let m),
             .hostPairingCancel(let m):
            return try JSONCoding.encode(m)
        case .hostPairingIssued(let m): return try JSONCoding.encode(m)
        case .hostDevices(let m): return try JSONCoding.encode(m)
        case .hostDeviceRevoke(let m): return try JSONCoding.encode(m)
        case .hostSettingsSet(let m), .hostSettings(let m): return try JSONCoding.encode(m)
        case .hostSessionFocus(let m): return try JSONCoding.encode(m)
        case .hostPushStatusGet(let m): return try JSONCoding.encode(m)
        case .hostPushStatus(let m): return try JSONCoding.encode(m)
        }
    }

    // MARK: Decoding

    /// Decodes one payload. Returns `nil` for a type code this build does not know (must-ignore).
    public static func decode(typeCode: UInt16, payload: Data) throws(TetherError) -> TSPMessage? {
        guard let type = MessageType(rawValue: typeCode) else { return nil }
        return try decode(type: type, payload: payload)
    }

    /// Decodes one payload of a known type.
    public static func decode(type: MessageType, payload: Data) throws(TetherError) -> TSPMessage {
        let p = payload
        switch type {
        case .output: return .output(try DataFrame(payload: p))
        case .replay: return .replay(try DataFrame(payload: p))
        case .snapshotChunk: return .snapshotChunk(try DataFrame(payload: p))
        case .input: return .input(try DataFrame(payload: p))
        case .hello: return .hello(try JSONCoding.decode(p))
        case .welcome: return .welcome(try JSONCoding.decode(p))
        case .error: return .error(try JSONCoding.decode(p))
        case .ping: return .ping(try JSONCoding.decode(p))
        case .pong: return .pong(try JSONCoding.decode(p))
        case .sessionList: return .sessionList(try JSONCoding.decode(p))
        case .sessionUpdate: return .sessionUpdate(try JSONCoding.decode(p))
        case .sessionCreate: return .sessionCreate(try JSONCoding.decode(p))
        case .sessionCreated: return .sessionCreated(try JSONCoding.decode(p))
        case .sessionKill: return .sessionKill(try JSONCoding.decode(p))
        case .sessionRemove: return .sessionRemove(try JSONCoding.decode(p))
        case .sessionRestart: return .sessionRestart(try JSONCoding.decode(p))
        case .folderList: return .folderList(try JSONCoding.decode(p))
        case .folderListing: return .folderListing(try JSONCoding.decode(p))
        case .attach: return .attach(try JSONCoding.decode(p))
        case .detach: return .detach(try JSONCoding.decode(p))
        case .ack: return .ack(try JSONCoding.decode(p))
        case .snapshotBegin: return .snapshotBegin(try JSONCoding.decode(p))
        case .snapshotEnd: return .snapshotEnd(try JSONCoding.decode(p))
        case .inputAck: return .inputAck(try JSONCoding.decode(p))
        case .resize: return .resize(try JSONCoding.decode(p))
        case .event: return .event(try JSONCoding.decode(p))
        case .approvalRequest: return .approvalRequest(try JSONCoding.decode(p))
        case .approvalAnswer: return .approvalAnswer(try JSONCoding.decode(p))
        case .approvalResolved: return .approvalResolved(try JSONCoding.decode(p))
        case .pushRegister: return .pushRegister(try JSONCoding.decode(p))
        case .pairComplete: return .pairComplete(try JSONCoding.decode(p))
        case .pairAccepted: return .pairAccepted(try JSONCoding.decode(p))
        case .hostKeyImport: return .hostKeyImport(try JSONCoding.decode(p))
        case .hostPairingIssue: return .hostPairingIssue(try JSONCoding.decode(p))
        case .hostPairingIssued: return .hostPairingIssued(try JSONCoding.decode(p))
        case .hostDeviceList: return .hostDeviceList(try JSONCoding.decode(p))
        case .hostDevices: return .hostDevices(try JSONCoding.decode(p))
        case .hostDeviceRevoke: return .hostDeviceRevoke(try JSONCoding.decode(p))
        case .hostSettingsGet: return .hostSettingsGet(try JSONCoding.decode(p))
        case .hostSettingsSet: return .hostSettingsSet(try JSONCoding.decode(p))
        case .hostSettings: return .hostSettings(try JSONCoding.decode(p))
        case .hostOK: return .hostOK(try JSONCoding.decode(p))
        case .hostPairingCancel: return .hostPairingCancel(try JSONCoding.decode(p))
        case .hostSessionFocus: return .hostSessionFocus(try JSONCoding.decode(p))
        case .hostPushStatusGet: return .hostPushStatusGet(try JSONCoding.decode(p))
        case .hostPushStatus: return .hostPushStatus(try JSONCoding.decode(p))
        }
    }
}
