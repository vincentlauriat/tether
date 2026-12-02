import Testing
@testable import TetherCore

@Suite struct TetherConstantsTests {
    @Test func identifiersMatchTheSpine() {
        #expect(TetherConstants.bundlePrefix == "fr.lauriat.tether")
        #expect(TetherConstants.logSubsystem == "fr.lauriat.tether")
        #expect(TetherConstants.bonjourServiceType == "_tether._tcp")
    }

    @Test func portsMatchTheSpine() {
        #expect(TetherConstants.tspPort == 7341)
        #expect(TetherConstants.hookPort == 7342)
    }
}
