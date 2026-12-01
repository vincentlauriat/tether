import Foundation
import Testing
@testable import TetherCore

@Suite struct CodecRoundTripTests {
    static let allSamples: [TSPMessage] = MessageType.allCases.flatMap { [MessageSamples.full($0), MessageSamples.minimal($0)] }

    @Test func samplesCoverEveryMessageType() {
        let covered = Set(Self.allSamples.map(\.type))
        #expect(covered == Set(MessageType.allCases))
        for type in MessageType.allCases {
            #expect(MessageSamples.full(type).type == type)
            #expect(MessageSamples.minimal(type).type == type)
        }
    }

    @Test(arguments: allSamples)
    func roundTripsThroughFrameAndDecoder(_ message: TSPMessage) throws {
        let frame = try message.encodedFrame()
        #expect(try Wire.decodeAll(frame) == [message])
        let payload = try message.encodedPayload()
        #expect(try TSPMessage.decode(typeCode: message.type.rawValue, payload: payload) == message)
    }

    @Test(arguments: allSamples)
    func roundTripsWhenSplitByteByByte(_ message: TSPMessage) throws {
        let frame = try message.encodedFrame()
        var decoder = FrameDecoder()
        var decoded: [TSPMessage] = []
        for byte in frame {
            decoder.append(CollectionOfOne(byte))
            if let m = try decoder.next() { decoded.append(m) }
        }
        #expect(decoded == [message])
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test func wholeCatalogueDecodesFromOneStreamAtRandomSplits() throws {
        var stream: [UInt8] = []
        for message in Self.allSamples {
            stream += try message.encodedFrame()
        }
        var rng = SplitMix64(seed: 0xC0DEC)
        for _ in 0..<20 {
            var decoder = FrameDecoder()
            var decoded: [TSPMessage] = []
            var i = 0
            while i < stream.count {
                let n = Int.random(in: 1...4096, using: &rng)
                decoder.append(stream[i..<min(i + n, stream.count)])
                i += n
                while let m = try decoder.next() { decoded.append(m) }
            }
            #expect(decoded == Self.allSamples)
        }
    }

    @Test func frameHeaderIsLengthThenTypeBigEndian() throws {
        let frame = try TSPMessage.ping(Ping(id: 1, sentAt: 2)).encodedFrame()
        let length = Int(frame[0]) << 24 | Int(frame[1]) << 16 | Int(frame[2]) << 8 | Int(frame[3])
        #expect(length == frame.count - 4)
        #expect(frame[4] == 0x00 && frame[5] == 0x04)
    }

    @Test func dataFrameHasBinaryHeader() throws {
        let sid = MessageSamples.sid
        let frame = try TSPMessage.output(DataFrame(sessionID: sid, seq: 0x0102_0304_0506_0708,
                                                   bytes: Data([0xAA, 0xBB]))).encodedFrame()
        #expect(Array(frame) == [0, 0, 0, 28, 0x00, 0x30] + sid.bytes + [1, 2, 3, 4, 5, 6, 7, 8, 0xAA, 0xBB])
    }

    @Test func dataFrameDecodesFromASlice() throws {
        let payload = try DataFrame(sessionID: MessageSamples.sid, seq: 9, bytes: Data([1, 2, 3])).encodedPayload()
        let padded = Data([0xEE, 0xEE]) + payload
        let slice = padded[2...]
        #expect(try DataFrame(payload: slice) == DataFrame(sessionID: MessageSamples.sid, seq: 9, bytes: Data([1, 2, 3])))
    }

    @Test(arguments: MessageSamples.controlTypes)
    func controlKeysAreSnakeCase(_ type: MessageType) throws {
        let json = try #require(Wire.jsonObject(try MessageSamples.full(type).encodedPayload()))
        var bad: [String] = []
        func walk(_ value: Any, path: String) {
            if let dict = value as? [String: Any] {
                for (key, child) in dict {
                    if key.range(of: "^[a-z][a-z0-9_]*$", options: .regularExpression) == nil { bad.append("\(path).\(key)") }
                    // Free-form bags are user data, not schema.
                    if ["attrs", "settings", "tool_input"].contains(key) { continue }
                    walk(child, path: "\(path).\(key)")
                }
            } else if let array = value as? [Any] {
                for child in array { walk(child, path: path + "[]") }
            }
        }
        walk(json, path: type.name)
        #expect(bad.isEmpty, "non snake_case keys: \(bad)")
    }

    @Test(arguments: MessageSamples.controlTypes)
    func minimalSampleOmitsOptionalKeys(_ type: MessageType) throws {
        let json = try #require(Wire.jsonObject(try MessageSamples.minimal(type).encodedPayload()))
        #expect(Set(json.keys) == MessageSamples.requiredKeys(type))
    }

    @Test(arguments: MessageSamples.controlTypes)
    func requiredKeysAloneDecode(_ type: MessageType) throws {
        let full = try #require(Wire.jsonObject(try MessageSamples.full(type).encodedPayload()))
        let required = MessageSamples.requiredKeys(type)
        let stripped = full.filter { required.contains($0.key) }
        let data = try JSONSerialization.data(withJSONObject: stripped)
        let decoded = try TSPMessage.decode(type: type, payload: data)
        let reencoded = try #require(Wire.jsonObject(try decoded.encodedPayload()))
        #expect(Set(reencoded.keys) == required)
    }

    @Test(arguments: MessageSamples.controlTypes)
    func eachRequiredKeyIsRequired(_ type: MessageType) throws {
        let full = try #require(Wire.jsonObject(try MessageSamples.full(type).encodedPayload()))
        for key in MessageSamples.requiredKeys(type) {
            var missing = full
            missing.removeValue(forKey: key)
            let data = try JSONSerialization.data(withJSONObject: missing)
            #expect(throws: TetherError.malformedPayload, "\(type.name) without \(key)") {
                try TSPMessage.decode(type: type, payload: data)
            }
        }
    }

    @Test func idsAreLowercaseStringsAndBlobsAreBase64URL() throws {
        let data = try MessageSamples.full(.approvalRequest).encodedPayload()
        let json = try #require(Wire.jsonObject(data))
        #expect(json["request_id"] as? String == MessageSamples.rid.string)
        #expect((json["request_id"] as? String) == (json["request_id"] as? String)?.lowercased())
        let nonce = try #require(json["nonce"] as? String)
        #expect(!nonce.contains("=") && !nonce.contains("+") && !nonce.contains("/"))
        #expect(nonce == Base64URL.encode(MessageSamples.nonce.data))
    }

    @Test func integralDoublesCompareEqualAfterRoundTrip() throws {
        let message = TSPMessage.hostSettings(HostSettingsPayload(requestID: MessageSamples.rid,
                                                                  settings: ["x": .double(2.0)]))
        #expect(try Wire.decodeAll(try message.encodedFrame()) == [message])
    }

    @Test func messageTableIsConsistent() {
        let data = Set(MessageType.allCases.filter(\.isData))
        #expect(data == [.output, .replay, .snapshotChunk, .input])
        #expect(Set(MessageType.allCases.map(\.rawValue)).count == MessageType.allCases.count)
        #expect(Set(MessageType.allCases.map(\.name)).count == MessageType.allCases.count)
        for type in MessageType.allCases {
            #expect(type.isHostOnly == type.name.hasPrefix("host."))
        }
        #expect(MessageType.approvalRequest.lane == .control)
        #expect(MessageType.input.lane == .input)
        #expect(MessageType.snapshotBegin.lane == .bulk)
    }
}
