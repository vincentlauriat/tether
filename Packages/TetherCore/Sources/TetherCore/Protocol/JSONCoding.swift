import Foundation

/// JSON coding for control payloads. Coders are built per call, never shared.
enum JSONCoding {
    static func encode<T: Encodable>(_ value: T) throws(TetherError) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(value)
        } catch {
            throw .malformedPayload
        }
    }

    static func decode<T: Decodable>(_ data: Data, as type: T.Type = T.self) throws(TetherError) -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw .malformedPayload
        }
    }
}
