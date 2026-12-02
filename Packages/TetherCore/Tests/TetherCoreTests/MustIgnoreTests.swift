import Foundation
import Testing
@testable import TetherCore

@Suite struct MustIgnoreTests {
    @Test func unknownTypeIsSkippedThenKnownFrameDecodes() throws {
        let ping = TSPMessage.ping(Ping(id: 42, sentAt: 7))
        var decoder = FrameDecoder()
        decoder.append(Wire.frame(type: 0x0FFF, payload: Array("{\"whatever\":1}".utf8)))
        decoder.append(Wire.frame(type: 0xFFFF, payload: [UInt8]()))
        decoder.append(try ping.encodedFrame())
        #expect(try decoder.next() == ping)
        #expect(decoder.skippedFrameCount == 2)
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test func unknownTypeConsumesExactlyItsLengthAcrossChunks() throws {
        // The unknown payload looks like a frame header; it must not be parsed as one.
        let decoy = Wire.frame(type: MessageType.ping.rawValue, payload: Array("{}".utf8))
        let unknown = Wire.frame(type: 0x00EE, payload: decoy + [UInt8](repeating: 0xAB, count: 5000))
        let ping = TSPMessage.ping(Ping(id: 1, sentAt: 2))
        let stream = unknown + Array(try ping.encodedFrame())
        for chunk in [1, 3, 7, 1000] {
            var decoder = FrameDecoder()
            var out: [TSPMessage] = []
            var i = 0
            while i < stream.count {
                decoder.append(stream[i..<min(i + chunk, stream.count)])
                i += chunk
                while let m = try decoder.next() { out.append(m) }
            }
            #expect(out == [ping])
            #expect(decoder.skippedFrameCount == 1)
        }
    }

    @Test func rawFramesExposeUnknownCodes() throws {
        var decoder = FrameDecoder()
        decoder.append(Wire.frame(type: 0x0abc, payload: [1, 2, 3]))
        #expect(try decoder.nextFrame() == RawFrame(typeCode: 0x0abc, payload: Data([1, 2, 3])))
        #expect(try TSPMessage.decode(typeCode: 0x0abc, payload: Data()) == nil)
    }

    @Test(arguments: MessageSamples.controlTypes)
    func unknownKeysAreIgnored(_ type: MessageType) throws {
        let message = MessageSamples.full(type)
        var json = try #require(Wire.jsonObject(try message.encodedPayload()))
        json["future_field"] = ["nested": [1, 2, 3], "flag": true]
        json["zz_extra"] = "value"
        let data = try JSONSerialization.data(withJSONObject: json)
        #expect(try TSPMessage.decode(type: type, payload: data) == message)
    }

    @Test func unknownKeysInsideNestedRecordsAreIgnored() throws {
        let json = """
        {"sessions":[{"session_id":"\(MessageSamples.sid.string)","state":"running","cols":80,"rows":24,
        "out_seq":5,"created_at":1,"future":{"x":1}}],"later":[]}
        """
        let decoded = try TSPMessage.decode(type: .sessionList, payload: Data(json.utf8))
        #expect(decoded == .sessionList(SessionList(sessions: [
            SessionInfo(sessionID: MessageSamples.sid, state: .running, cols: 80, rows: 24, outSeq: 5, createdAt: 1),
        ])))
    }

    @Test func unknownEnumValuesDecode() throws {
        let json = """
        {"session_id":"\(MessageSamples.sid.string)","state":"suspended","agent_kind":"opencode",
        "agent_state":"thinking_hard","exit_reason":"oom"}
        """
        let decoded = try TSPMessage.decode(type: .sessionUpdate, payload: Data(json.utf8))
        guard case .sessionUpdate(let update) = decoded else { Issue.record("wrong type"); return }
        #expect(update.state == SessionStateName(rawValue: "suspended"))
        #expect(update.agentKind?.rawValue == "opencode")
        #expect(update.agentState?.rawValue == "thinking_hard")
        #expect(update.exitReason?.rawValue == "oom")
        #expect(try Wire.decodeAll(try decoded.encodedFrame()) == [decoded])
    }

    @Test func unknownErrorCodeDecodes() throws {
        let decoded = try TSPMessage.decode(type: .error, payload: Data(#"{"code":"future.thing","message":"m","fatal":true}"#.utf8))
        guard case .error(let error) = decoded else { Issue.record("wrong type"); return }
        #expect(error.knownError == nil)
        #expect(error.fatal)
    }

    @Test func uppercaseUUIDIsAcceptedAndReencodedLowercase() throws {
        let upper = MessageSamples.sid.string.uppercased()
        let decoded = try TSPMessage.decode(type: .detach, payload: Data("{\"session_id\":\"\(upper)\"}".utf8))
        #expect(decoded == .detach(Detach(sessionID: MessageSamples.sid)))
        let json = String(decoding: try decoded.encodedPayload(), as: UTF8.self)
        #expect(json.contains(MessageSamples.sid.string))
    }
}
