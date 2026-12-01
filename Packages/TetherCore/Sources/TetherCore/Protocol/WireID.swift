import Foundation

/// A UUID as TSP carries it: a lowercase canonical string in JSON, 16 raw bytes in data-frame headers.
///
/// Decoding accepts any UUID version (and either letter case). `makeV7(now:)` generates the UUIDv7 values the
/// host uses for `session_id` and clients use for `request_id`.
public struct WireID: Sendable, Hashable, Codable, CustomStringConvertible {
    public let uuid: UUID

    public init(_ uuid: UUID) {
        self.uuid = uuid
    }

    /// Parses a canonical 36-character UUID string.
    public init?(string: String) {
        guard let uuid = UUID(uuidString: string) else { return nil }
        self.uuid = uuid
    }

    /// Builds an id from exactly 16 raw bytes.
    public init?(bytes: some Collection<UInt8>) {
        let b = Array(bytes)
        guard b.count == 16 else { return nil }
        uuid = UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// A new RFC 9562 UUIDv7: 48-bit big-endian Unix milliseconds, version 7, variant `10`, random rest.
    ///
    /// Ids made in different milliseconds sort by time; within one millisecond their order is random.
    public static func makeV7(now: Date = Date()) -> WireID {
        var generator = SystemRandomNumberGenerator()
        return makeV7(now: now, using: &generator)
    }

    /// `makeV7(now:)` with an injectable random source.
    public static func makeV7(now: Date, using generator: inout some RandomNumberGenerator) -> WireID {
        let seconds = now.timeIntervalSince1970
        let millis: UInt64 = seconds <= 0 ? 0 : min(UInt64(seconds * 1000), (1 << 48) - 1)
        var b = [UInt8](repeating: 0, count: 16)
        for i in 0..<6 {
            b[i] = UInt8(truncatingIfNeeded: millis >> (8 * (5 - i)))
        }
        for i in 6..<16 {
            b[i] = UInt8.random(in: .min ... .max, using: &generator)
        }
        b[6] = 0x70 | (b[6] & 0x0F)
        b[8] = 0x80 | (b[8] & 0x3F)
        return WireID(bytes: b)!
    }

    /// The lowercase canonical string used on the wire.
    public var string: String { uuid.uuidString.lowercased() }

    /// The 16 raw bytes used in binary headers.
    public var bytes: [UInt8] { withUnsafeBytes(of: uuid.uuid) { Array($0) } }

    public var description: String { string }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let id = WireID(string: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a UUID")
        }
        self = id
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}
