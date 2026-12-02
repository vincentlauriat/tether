import Testing
import TetherCore
@testable import TetherTransport

@Suite struct TransportIdentityTests {
    @Test func defaultsToTheTSPPort() {
        #expect(TransportIdentity().port == TetherConstants.tspPort)
    }

    @Test func issuesVersion3Certificates() {
        #expect(TransportIdentity.certificateVersion == .v3)
    }
}
