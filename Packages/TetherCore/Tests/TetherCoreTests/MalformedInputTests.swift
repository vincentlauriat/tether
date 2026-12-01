import Foundation
import Testing
@testable import TetherCore

@Suite struct MalformedInputTests {
    @Test func oversizedHeaderThrowsBeforeAnyPayload() {
        var decoder = FrameDecoder()
        let length = UInt32(TSPLimits.maxFrameLength + 1)
        decoder.append([UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)])
        #expect(throws: TetherError.frameTooLarge) { try decoder.next() }
    }

    @Test func maximumLengthIsAccepted() throws {
        var decoder = FrameDecoder()
        decoder.append(Wire.frame(type: 0x7FFF, payload: [UInt8](repeating: 0, count: TSPLimits.maxFrameLength - 2)))
        #expect(try decoder.next() == nil)
        #expect(decoder.skippedFrameCount == 1)
    }

    @Test func partialHeaderWaits() throws {
        var decoder = FrameDecoder()
        decoder.append([0, 0, 0])
        #expect(try decoder.next() == nil)
    }

    @Test(arguments: [0, 1])
    func lengthBelowTwoIsMalformed(_ length: UInt8) {
        var decoder = FrameDecoder()
        decoder.append([0, 0, 0, length, 0, 1])
        #expect(throws: TetherError.malformedFrame) { try decoder.next() }
    }

    @Test(arguments: [MessageType.output, .replay, .snapshotChunk, .input])
    func shortDataFrameIsMalformed(_ type: MessageType) {
        #expect(throws: TetherError.malformedFrame) { try Wire.decodeAll(Wire.frame(type: type.rawValue, payload: [UInt8](repeating: 1, count: 23))) }
    }

    @Test func oversizedDataPayloadIsMalformedOnDecode() {
        let payload = MessageSamples.sid.bytes + [UInt8](repeating: 0, count: 8 + TSPLimits.maxDataBytes + 1)
        #expect(throws: TetherError.malformedFrame) { try Wire.decodeAll(Wire.frame(type: MessageType.output.rawValue, payload: payload)) }
    }

    @Test func encoderRefusesDataAbove64KiB() {
        let frame = DataFrame(sessionID: MessageSamples.sid, seq: 0, bytes: Data(count: TSPLimits.maxDataBytes + 1))
        for message in [TSPMessage.output(frame), .replay(frame), .snapshotChunk(frame), .input(frame)] {
            #expect(throws: TetherError.payloadTooLarge) { try message.encodedFrame() }
        }
    }

    @Test func encoderRefusesControlFrameAbove1MiB() {
        let big = String(repeating: "x", count: TSPLimits.maxFrameLength)
        let message = TSPMessage.hostSettings(HostSettingsPayload(requestID: MessageSamples.rid, settings: ["blob": .string(big)]))
        #expect(throws: TetherError.frameTooLarge) { try message.encodedFrame() }
    }

    @Test func encoderMapsUnencodableJSONToTypedError() {
        let message = TSPMessage.hostSettings(HostSettingsPayload(requestID: MessageSamples.rid, settings: ["nan": .double(.nan)]))
        #expect(throws: TetherError.malformedPayload) { try message.encodedFrame() }
    }

    @Test(arguments: ["", "{}", "[]", "null", "{\"session_id\": 3}", "{\"session_id\": \"not-a-uuid\"}", "{bad json", "\u{FF}"])
    func badControlPayloadIsMalformedPayload(_ text: String) {
        #expect(throws: TetherError.malformedPayload) {
            try Wire.decodeAll(Wire.frame(type: MessageType.detach.rawValue, payload: Array(text.utf8)))
        }
    }

    @Test func badBase64URLIsMalformedPayload() {
        for nonce in ["AAA=", "AA+A", "AA/A", "A"] {
            let json = "{\"request_id\":\"\(MessageSamples.rid.string)\",\"nonce\":\"\(nonce)\",\"decision\":\"approve\"}"
            #expect(throws: TetherError.malformedPayload) {
                try Wire.decodeAll(Wire.frame(type: MessageType.approvalAnswer.rawValue, payload: Array(json.utf8)))
            }
        }
    }

    @Test func errorsAreTerminal() throws {
        var decoder = FrameDecoder()
        decoder.append([0, 0, 0, 1, 0])
        #expect(throws: TetherError.malformedFrame) { try decoder.next() }
        decoder.append(try TSPMessage.ping(Ping(id: 1, sentAt: 1)).encodedFrame())
        #expect(throws: TetherError.malformedFrame) { try decoder.next() }
        #expect(decoder.terminalError == .malformedFrame)
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test func deeplyNestedJSONFailsWithoutCrashing() {
        let depth = (TSPLimits.maxFrameLength - 2 - 256) / 2
        let attrs = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        let json = "{\"ev_seq\":0,\"event_id\":\"\(MessageSamples.eid.string)\",\"kind\":\"k\",\"at\":0,\"attrs\":{\"a\":\(attrs)}}"
        let frame = Wire.frame(type: MessageType.event.rawValue, payload: Array(json.utf8))
        #expect(frame.count <= TSPLimits.maxFrameLength + 4)
        #expect(throws: TetherError.malformedPayload) { try Wire.decodeAll(frame) }
    }

    @Test func errorWireCodesAreUniqueAndRoundTrip() {
        let codes = TetherError.allCases.map(\.wireCode)
        #expect(Set(codes).count == codes.count)
        for error in TetherError.allCases {
            #expect(TetherError(wireCode: error.wireCode) == error)
            #expect(error.wireCode.range(of: "^[a-z_]+(\\.[a-z_]+)*$", options: .regularExpression) != nil)
        }
        #expect(TetherError.frameTooLarge.wireCode == "frame.too_large")
        #expect(TetherError.approvalNotPending.wireCode == "approval.not_pending")
        #expect(TetherError.incompatible.isFatal)
        #expect(!TetherError.approvalNotPending.isFatal)
    }
}
