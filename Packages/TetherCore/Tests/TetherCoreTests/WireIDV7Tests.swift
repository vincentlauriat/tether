import Foundation
import Testing
@testable import TetherCore

@Suite struct WireIDV7Tests {
    @Test func layoutFollowsRFC9562() {
        let now = Date(timeIntervalSince1970: 1_764_547_200.123)
        let id = WireID.makeV7(now: now)
        let b = id.bytes
        #expect(b[6] >> 4 == 7, "version nibble")
        #expect(b[8] >> 6 == 0b10, "variant bits")
        let millis = b[0..<6].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        #expect(millis == 1_764_547_200_123)
        #expect(id.string == id.string.lowercased())
        #expect(id.string.count == 36)
        #expect(Array(id.string)[14] == "7")
    }

    @Test func idsAreUniqueAndSortByMillisecond() {
        let ids = (0..<1_000).map { _ in WireID.makeV7() }
        #expect(Set(ids).count == ids.count)
        let early = WireID.makeV7(now: Date(timeIntervalSince1970: 1_000))
        let late = WireID.makeV7(now: Date(timeIntervalSince1970: 1_001))
        #expect(early.string < late.string)
    }

    @Test func roundTripsThroughString() {
        let id = WireID.makeV7()
        #expect(WireID(string: id.string) == id)
    }
}
