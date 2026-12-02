import Foundation

/// Streaming TSP frame decoder: feed bytes as they arrive, pull messages out.
///
/// The decoder checks a frame's `length` as soon as its four bytes have arrived, so an oversized
/// frame fails before its payload is buffered. Frames with an unknown type code are skipped
/// (exactly `length` bytes consumed). Any error is terminal, like a closed connection: every later
/// call rethrows it and appended bytes are dropped.
public struct FrameDecoder: Sendable, Equatable {
    private var buffer: [UInt8] = []
    private var readIndex = 0
    private var failure: TetherError?

    /// Number of frames skipped because their type code is unknown.
    public private(set) var skippedFrameCount = 0

    public init() {}

    /// Bytes buffered but not yet consumed.
    public var bufferedByteCount: Int { buffer.count - readIndex }

    /// The terminal error, once one was thrown.
    public var terminalError: TetherError? { failure }

    public mutating func append(_ bytes: some Sequence<UInt8>) {
        guard failure == nil else { return }
        if readIndex > 0, readIndex >= buffer.count / 2 {
            buffer.removeFirst(readIndex)
            readIndex = 0
        }
        buffer.append(contentsOf: bytes)
    }

    /// The next complete frame of any type code, or `nil` when more bytes are needed.
    public mutating func nextFrame() throws(TetherError) -> RawFrame? {
        if let failure { throw failure }
        let available = buffer.count - readIndex
        guard available >= 4 else { return nil }
        let r = readIndex
        let length = Int(UInt32(buffer[r]) << 24 | UInt32(buffer[r + 1]) << 16 | UInt32(buffer[r + 2]) << 8 | UInt32(buffer[r + 3]))
        if length > TSPLimits.maxFrameLength { try fail(.frameTooLarge) }
        if length < TSPLimits.minFrameLength { try fail(.malformedFrame) }
        guard available >= 4 + length else { return nil }
        let typeCode = UInt16(buffer[r + 4]) << 8 | UInt16(buffer[r + 5])
        let payload = Data(buffer[(r + TSPLimits.headerLength)..<(r + 4 + length)])
        readIndex = r + 4 + length
        if readIndex == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            readIndex = 0
        }
        return RawFrame(typeCode: typeCode, payload: payload)
    }

    /// The next decoded message, skipping unknown type codes; `nil` when more bytes are needed.
    public mutating func next() throws(TetherError) -> TSPMessage? {
        while let frame = try nextFrame() {
            let message: TSPMessage?
            do {
                message = try TSPMessage.decode(typeCode: frame.typeCode, payload: frame.payload)
            } catch {
                try fail(error)
            }
            if let message { return message }
            skippedFrameCount += 1
        }
        return nil
    }

    private mutating func fail(_ error: TetherError) throws(TetherError) -> Never {
        failure = error
        buffer = []
        readIndex = 0
        throw error
    }
}
