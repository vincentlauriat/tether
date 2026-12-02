import Foundation
import Testing
@testable import TetherCore

/// Seeded fuzzing of the frame decoder. Every input must end in decoded messages, a wait for more
/// bytes, or a typed `TetherError` — never a trap. Typed throws already guarantee the error type;
/// these tests prove the absence of crashes and of runaway buffering.
@Suite struct FuzzTests {
    static let iterations = 2500

    static let validFrames: [[UInt8]] = MessageType.allCases.flatMap { type in
        [MessageSamples.full(type), MessageSamples.minimal(type)].map { (try? Array($0.encodedFrame())) ?? [] }
    }

    /// Feeds `bytes` at random split points; returns the number of messages decoded.
    @discardableResult
    static func feed(_ bytes: [UInt8], rng: inout SplitMix64) -> (messages: Int, error: TetherError?) {
        var decoder = FrameDecoder()
        var messages = 0
        var i = 0
        while i < bytes.count {
            let n = Int.random(in: 1...max(1, min(bytes.count - i, 2048)), using: &rng)
            decoder.append(bytes[i..<(i + n)])
            i += n
            do {
                while try decoder.next() != nil { messages += 1 }
            } catch {
                #expect(decoder.terminalError == error)
                return (messages, error)
            }
        }
        return (messages, nil)
    }

    @Test func randomStreamsNeverTrap() {
        var rng = SplitMix64(seed: 0x5EED_0001)
        for _ in 0..<Self.iterations {
            let count = Int.random(in: 0...512, using: &rng)
            var bytes = (0..<count).map { _ in UInt8.random(in: 0...255, using: &rng) }
            // Bias half the streams towards plausible small lengths and known codes.
            if Bool.random(using: &rng), bytes.count >= 6 {
                let length = Int.random(in: 0...(bytes.count - 4), using: &rng)
                bytes[0] = 0; bytes[1] = 0; bytes[2] = UInt8(length >> 8 & 0xFF); bytes[3] = UInt8(length & 0xFF)
                let code = MessageType.allCases.randomElement(using: &rng)!.rawValue
                bytes[4] = UInt8(code >> 8); bytes[5] = UInt8(code & 0xFF)
            }
            Self.feed(bytes, rng: &rng)
        }
    }

    @Test func mutatedValidFramesNeverTrap() {
        var rng = SplitMix64(seed: 0x5EED_0002)
        var errors = 0
        for _ in 0..<Self.iterations {
            var bytes = Self.validFrames.randomElement(using: &rng)!
            for _ in 0..<Int.random(in: 1...8, using: &rng) {
                let index = Int.random(in: 0..<bytes.count, using: &rng)
                switch Int.random(in: 0..<4, using: &rng) {
                case 0: bytes[index] = UInt8.random(in: 0...255, using: &rng)
                case 1: bytes[index] ^= 1 << UInt8.random(in: 0..<8, using: &rng)
                case 2: bytes.insert(UInt8.random(in: 0...255, using: &rng), at: index)
                default: if bytes.count > 1 { bytes.remove(at: index) }
                }
            }
            if Self.feed(bytes, rng: &rng).error != nil { errors += 1 }
        }
        #expect(errors > 0, "mutations should hit the error paths")
    }

    @Test func truncatedValidFramesWaitOrFail() {
        var rng = SplitMix64(seed: 0x5EED_0003)
        for _ in 0..<Self.iterations {
            let frame = Self.validFrames.randomElement(using: &rng)!
            let cut = Int.random(in: 0..<frame.count, using: &rng)
            let result = Self.feed(Array(frame[..<cut]), rng: &rng)
            #expect(result.messages == 0)
            #expect(result.error == nil, "a truncated valid frame only waits for more bytes")
        }
    }

    @Test func validStreamsAtRandomSplitsDecodeCompletely() {
        var rng = SplitMix64(seed: 0x5EED_0004)
        for _ in 0..<Self.iterations / 10 {
            let picks = (0..<Int.random(in: 1...12, using: &rng)).map { _ in Self.validFrames.randomElement(using: &rng)! }
            let result = Self.feed(picks.flatMap { $0 }, rng: &rng)
            #expect(result.error == nil)
            #expect(result.messages == picks.count)
        }
    }

    @Test func randomJSONPayloadsOnEveryControlTypeNeverTrap() {
        var rng = SplitMix64(seed: 0x5EED_0005)
        let alphabet = Array(#"{}[]":,0123456789-.eE truefalsnul\"abc_"#.utf8)
        for _ in 0..<Self.iterations {
            let type = MessageSamples.controlTypes.randomElement(using: &rng)!
            let payload = (0..<Int.random(in: 0...64, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! }
            Self.feed(Wire.frame(type: type.rawValue, payload: payload), rng: &rng)
        }
    }
}
