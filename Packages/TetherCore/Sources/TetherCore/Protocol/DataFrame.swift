import Foundation

/// Payload of a data frame: `session_id (16 bytes) | seq (u64 BE) | bytes (≤ 64 KiB)`.
///
/// `seq` is the offset of the first byte (for `SnapshotChunk`, the offset within the snapshot stream).
public struct DataFrame: Sendable, Equatable {
    public static let headerLength = 24

    public var sessionID: WireID
    public var seq: UInt64
    public var bytes: Data

    public init(sessionID: WireID, seq: UInt64, bytes: Data) {
        self.sessionID = sessionID
        self.seq = seq
        self.bytes = bytes
    }

    /// The binary payload; refuses more than `TSPLimits.maxDataBytes` bytes.
    public func encodedPayload() throws(TetherError) -> Data {
        guard bytes.count <= TSPLimits.maxDataBytes else { throw .payloadTooLarge }
        var out = Data(capacity: Self.headerLength + bytes.count)
        out.append(contentsOf: sessionID.bytes)
        for shift in stride(from: 56, through: 0, by: -8) {
            out.append(UInt8(truncatingIfNeeded: seq >> UInt64(shift)))
        }
        out.append(bytes)
        return out
    }

    /// Parses a binary payload; any `Data` slice is accepted.
    public init(payload: Data) throws(TetherError) {
        guard payload.count >= Self.headerLength,
              payload.count - Self.headerLength <= TSPLimits.maxDataBytes else { throw .malformedFrame }
        let base = payload.startIndex
        guard let id = WireID(bytes: payload[base..<base + 16]) else { throw .malformedFrame }
        var seq: UInt64 = 0
        for i in 16..<24 {
            seq = seq << 8 | UInt64(payload[base + i])
        }
        sessionID = id
        self.seq = seq
        bytes = Data(payload[(base + Self.headerLength)...])
    }
}
