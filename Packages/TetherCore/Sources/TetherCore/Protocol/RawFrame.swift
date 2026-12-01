import Foundation

/// A frame split out of the byte stream, before its payload is decoded.
public struct RawFrame: Sendable, Equatable {
    public var typeCode: UInt16
    public var payload: Data

    public init(typeCode: UInt16, payload: Data) {
        self.typeCode = typeCode
        self.payload = payload
    }
}
