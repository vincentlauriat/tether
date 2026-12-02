import Foundation
import Testing
@testable import TetherCore

@Suite struct VersionNegotiationTests {
    @Test func picksHighestCommonMajor() throws {
        #expect(try VersionNegotiation.negotiate(clientMin: 1, clientMax: 1, hostSupported: [1]) == 1)
        #expect(try VersionNegotiation.negotiate(clientMin: 1, clientMax: 3, hostSupported: [1, 2]) == 2)
        #expect(try VersionNegotiation.negotiate(clientMin: 1, clientMax: 1, hostSupported: [2, 1]) == 1)
    }

    @Test func noCommonMajorIsIncompatible() {
        #expect(throws: TetherError.incompatible) { try VersionNegotiation.negotiate(clientMin: 2, clientMax: 3, hostSupported: [1]) }
        #expect(throws: TetherError.incompatible) { try VersionNegotiation.negotiate(clientMin: 2, clientMax: 1, hostSupported: [1, 2]) }
        #expect(throws: TetherError.incompatible) { try VersionNegotiation.negotiate(clientMin: 1, clientMax: 1, hostSupported: []) }
    }

    @Test func v1HostSupportsOnlyMajorOne() throws {
        #expect(VersionNegotiation.current == 1)
        #expect(VersionNegotiation.hostSupported == [1])
        #expect(try VersionNegotiation.negotiate(Hello(protoMin: 1, protoMax: 1, deviceID: "d", appVersion: "1")) == 1)
    }
}

@Suite struct OutputRingTests {
    // Window rule over (N, H, F) as in the plan's edge-case matrix.
    @Test func windowMath() {
        let n: UInt64 = 100, h: UInt64 = 1_000
        #expect(ReplayDecision.decide(capacity: n, head: h, from: h - n) == .replay(from: 900))
        #expect(ReplayDecision.decide(capacity: n, head: h, from: h - n - 1) == .snapshot)
        #expect(ReplayDecision.decide(capacity: n, head: h, from: h) == .replay(from: h))
        #expect(ReplayDecision.decide(capacity: n, head: 50, from: 0) == .replay(from: 0))
        #expect(ReplayDecision.decide(capacity: n, head: 50, from: 49) == .replay(from: 49))
        #expect(ReplayDecision.decide(capacity: n, head: h, from: h + 1) == .snapshot)
        #expect(ReplayDecision.decide(capacity: n, head: h, from: .max) == .snapshot)
        #expect(ReplayDecision.decide(capacity: .max, head: .max, from: 0) == .replay(from: 0))
        #expect(ReplayDecision.decide(capacity: 0, head: .max, from: .max) == .replay(from: .max))
    }

    @Test func ringKeepsLastCapacityBytes() throws {
        var ring = OutputRing(capacity: 8)
        try ring.append(Data("abcde".utf8))
        #expect(ring.headSeq == 5 && ring.oldestSeq == 0)
        #expect(ring.bytes(from: 0) == Data("abcde".utf8))
        try ring.append(Data("fghij".utf8))
        #expect(ring.headSeq == 10 && ring.oldestSeq == 2 && ring.count == 8)
        #expect(ring.bytes(from: 2) == Data("cdefghij".utf8))
        #expect(ring.bytes(from: 7) == Data("hij".utf8))
        #expect(ring.bytes(from: 10) == Data())
        #expect(ring.bytes(from: 1) == nil)
        #expect(ring.bytes(from: 11) == nil)
        #expect(ring.decision(from: 1) == .snapshot)
        #expect(ring.decision(from: 2) == .replay(from: 2))
    }

    @Test func appendLargerThanCapacityKeepsTail() throws {
        var ring = OutputRing(capacity: 4)
        try ring.append(Data("xy".utf8))
        try ring.append(Data("0123456789".utf8))
        #expect(ring.headSeq == 12 && ring.oldestSeq == 8)
        #expect(ring.bytes(from: 8) == Data("6789".utf8))
    }

    @Test func ringMatchesReferenceUnderRandomAppends() throws {
        var rng = SplitMix64(seed: 77)
        for capacity in [1, 3, 16, 1000] {
            var ring = OutputRing(capacity: capacity, startSeq: 500)
            var all: [UInt8] = []
            for _ in 0..<200 {
                let chunk = (0..<Int.random(in: 0...(capacity * 2), using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
                try ring.append(Data(chunk))
                all += chunk
                let head = UInt64(500 + all.count)
                #expect(ring.headSeq == head)
                let oldest = head - UInt64(min(all.count, capacity))
                #expect(ring.oldestSeq == oldest)
                let from = oldest + UInt64.random(in: 0...(head - oldest), using: &rng)
                #expect(ring.bytes(from: from) == Data(all[Int(from - 500)...]))
            }
        }
    }

    @Test func headOverflowIsRefused() throws {
        var ring = OutputRing(capacity: 4, startSeq: .max - 2)
        try ring.append(Data([1, 2]))
        #expect(throws: TetherError.sequenceOverflow) { try ring.append(Data([3, 4])) }
        #expect(ring.headSeq == .max)
        #expect(ring.bytes(from: .max - 2) == Data([1, 2]))
    }
}

@Suite struct InputCursorTests {
    @Test func dedupeMatrix() {
        var cursor = InputCursor(nextInSeq: 5)
        #expect(cursor.accept(seq: 0, bytes: Data("abcde".utf8)) == .duplicate)
        #expect(cursor.accept(seq: 3, bytes: Data("defgh".utf8)) == .apply(Data("fgh".utf8)))
        #expect(cursor.nextInSeq == 8)
        #expect(cursor.accept(seq: 8, bytes: Data("i".utf8)) == .apply(Data("i".utf8)))
        #expect(cursor.nextInSeq == 9)
        #expect(cursor.accept(seq: 10, bytes: Data("k".utf8)) == .gap(expected: 9))
        #expect(cursor.nextInSeq == 9)
        #expect(cursor.accept(seq: 9, bytes: Data()) == .duplicate)
        #expect(cursor.accept(seq: 50, bytes: Data()) == .duplicate)
        #expect(cursor.nextInSeq == 9)
        #expect(cursor.accept(seq: 5, bytes: Data("fghi".utf8)) == .duplicate)
    }

    @Test func nearUInt64MaxNeverTraps() {
        var cursor = InputCursor(nextInSeq: .max - 1)
        #expect(cursor.accept(seq: .max - 1, bytes: Data([1, 2, 3])) == .gap(expected: .max - 1))
        #expect(cursor.accept(seq: .max, bytes: Data([1])) == .gap(expected: .max - 1))
        #expect(cursor.accept(seq: .max - 1, bytes: Data([1])) == .apply(Data([1])))
        #expect(cursor.nextInSeq == .max)
        #expect(cursor.accept(seq: .max, bytes: Data([1])) == .gap(expected: .max))
        #expect(cursor.accept(seq: .max, bytes: Data()) == .duplicate)
    }

    @Test func everyByteAppliedExactlyOnceUnderReplays() {
        var rng = SplitMix64(seed: 99)
        let text = (0..<2000).map { _ in UInt8.random(in: 0...255, using: &rng) }
        var cursor = InputCursor()
        var applied: [UInt8] = []
        var sent = 0
        while applied.count < text.count {
            // The client resends from a random point at or before what it has sent, overlapping old bytes.
            let start = Int.random(in: 0...min(sent, applied.count), using: &rng)
            let end = min(text.count, start + Int.random(in: 0...64, using: &rng))
            sent = max(sent, end)
            switch cursor.accept(seq: UInt64(start), bytes: Data(text[start..<end])) {
            case .apply(let bytes): applied += bytes
            case .duplicate: break
            case .gap: Issue.record("no gap expected when resending from at or before the cursor")
            }
        }
        #expect(applied == text)
        #expect(cursor.nextInSeq == UInt64(text.count))
    }
}

@Suite struct LaneQueueTests {
    static func bulk(_ i: UInt64) -> TSPMessage {
        .output(DataFrame(sessionID: MessageSamples.sid, seq: i * 65_536, bytes: Data(count: TSPLimits.maxDataBytes)))
    }

    @Test func approvalOvertakesQueuedBulk() {
        var queue = LaneQueue()
        for i in 0..<10 { queue.enqueue(Self.bulk(UInt64(i))) }
        #expect(queue.dequeue() == Self.bulk(0))
        let approval = MessageSamples.full(.approvalRequest)
        queue.enqueue(approval)
        #expect(queue.dequeue() == approval)
        #expect(queue.dequeue() == Self.bulk(1))
        #expect(queue.count == 8)
    }

    @Test func lanesDrainInStrictOrderAndFIFOWithin() {
        var queue = LaneQueue()
        let input1 = MessageSamples.full(.input), input2 = MessageSamples.full(.resize)
        let ctl1 = MessageSamples.full(.event), ctl2 = MessageSamples.full(.pong)
        queue.enqueue(Self.bulk(0))
        queue.enqueue(input1)
        queue.enqueue(ctl1)
        queue.enqueue(Self.bulk(1))
        queue.enqueue(input2)
        queue.enqueue(ctl2)
        #expect(queue.count(in: .control) == 2 && queue.count(in: .input) == 2 && queue.count(in: .bulk) == 2)
        var drained: [TSPMessage] = []
        while let m = queue.dequeue() { drained.append(m) }
        #expect(drained == [ctl1, ctl2, input1, input2, Self.bulk(0), Self.bulk(1)])
        #expect(queue.isEmpty)
    }

    @Test func longFIFOStaysOrdered() {
        var queue = LaneQueue()
        for i in 0..<500 { queue.enqueue(Self.bulk(UInt64(i))) }
        for i in 0..<500 {
            #expect(queue.dequeue() == Self.bulk(UInt64(i)))
            if i % 3 == 0 { queue.enqueue(Self.bulk(UInt64(1000 + i))) }
        }
        #expect(queue.count == 167)
    }
}

@Suite struct DataChunkerTests {
    @Test func splitsIntoFramesOfAtMost64KiB() throws {
        let bytes = Data((0..<(TSPLimits.maxDataBytes * 2 + 10)).map { UInt8(truncatingIfNeeded: $0) })
        let frames = try DataChunker.frames(sessionID: MessageSamples.sid, startSeq: 100, bytes: bytes)
        let expectedSeqs: [UInt64] = [100, 65_636, 131_172]
        #expect(frames.map(\.seq) == expectedSeqs)
        #expect(frames.map(\.bytes.count) == [65_536, 65_536, 10])
        #expect(Data(frames.flatMap(\.bytes)) == bytes)
        for frame in frames {
            #expect(throws: Never.self) { try TSPMessage.output(frame).encodedFrame() }
        }
    }

    @Test func handlesSlicesEmptyInputAndOverflow() throws {
        let base = Data([9, 9, 1, 2, 3])
        let frames = try DataChunker.frames(sessionID: MessageSamples.sid, startSeq: 0, bytes: base[2...], maxChunk: 2)
        #expect(frames.map(\.bytes) == [Data([1, 2]), Data([3])])
        #expect(try DataChunker.frames(sessionID: MessageSamples.sid, startSeq: 0, bytes: Data()).isEmpty)
        #expect(throws: TetherError.sequenceOverflow) {
            try DataChunker.frames(sessionID: MessageSamples.sid, startSeq: .max, bytes: Data([1]))
        }
    }
}

@Suite struct Base64URLTests {
    @Test func knownVectors() {
        #expect(Base64URL.encode([UInt8]()) == "")
        #expect(Base64URL.encode(Array("f".utf8)) == "Zg")
        #expect(Base64URL.encode(Array("fo".utf8)) == "Zm8")
        #expect(Base64URL.encode(Array("foo".utf8)) == "Zm9v")
        #expect(Base64URL.encode([0xFB, 0xFF]) == "-_8")
        #expect(Base64URL.decode("-_8") == Data([0xFB, 0xFF]))
    }

    @Test func roundTripsAndRejectsJunk() {
        var rng = SplitMix64(seed: 5)
        for n in 0..<100 {
            let bytes = (0..<n).map { _ in UInt8.random(in: 0...255, using: &rng) }
            let text = Base64URL.encode(bytes)
            #expect(!text.contains("=") && !text.contains("+") && !text.contains("/"))
            #expect(Base64URL.decode(text) == Data(bytes))
        }
        for junk in ["Zg==", "Z", "Zm9v!", "Zh", "Zm+v"] {
            #expect(Base64URL.decode(junk) == nil, "\(junk)")
        }
    }
}

@Suite struct WireIDTests {
    @Test func bytesAndStringsRoundTrip() throws {
        let id = MessageSamples.sid
        #expect(id.bytes.count == 16)
        #expect(WireID(bytes: id.bytes) == id)
        #expect(WireID(string: id.string) == id)
        #expect(id.string == "0190f3a2-7b4c-7d10-8e2f-3a4b5c6d7e8f")
        #expect(WireID(bytes: [UInt8](repeating: 0, count: 15)) == nil)
        #expect(WireID(string: "nope") == nil)
    }
}
