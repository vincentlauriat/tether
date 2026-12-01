import Foundation

/// Splits a byte run into data frames of at most 64 KiB, numbering each by the offset of its first byte.
public enum DataChunker: Sendable, Equatable {
    /// The frames for `bytes` starting at `startSeq`; empty input gives no frames.
    ///
    /// Throws `sequenceOverflow` if the run would end past `UInt64.max`.
    public static func frames(sessionID: WireID, startSeq: UInt64, bytes: Data,
                              maxChunk: Int = TSPLimits.maxDataBytes) throws(TetherError) -> [DataFrame] {
        let chunk = max(1, min(maxChunk, TSPLimits.maxDataBytes))
        guard UInt64(exactly: bytes.count).map({ !startSeq.addingReportingOverflow($0).overflow }) ?? false else {
            throw .sequenceOverflow
        }
        var frames: [DataFrame] = []
        frames.reserveCapacity((bytes.count + chunk - 1) / chunk)
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + chunk, bytes.count)
            let start = bytes.startIndex + offset
            frames.append(DataFrame(sessionID: sessionID, seq: startSeq + UInt64(offset),
                                    bytes: Data(bytes[start..<(bytes.startIndex + end)])))
            offset = end
        }
        return frames
    }
}
