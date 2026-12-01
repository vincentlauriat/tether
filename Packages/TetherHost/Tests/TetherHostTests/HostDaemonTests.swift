import Testing
@testable import TetherHost

@Suite struct HostDaemonTests {
    @Test func bootReturns() {
        HostDaemon.boot()
        #expect(HostDaemon.logCategory == "host")
        #expect(HostDaemon.hookHTTPVersion == .http1_1)
    }

    @Test func screenModelDefaultsToEightyByTwentyFour() {
        let model = SwiftTermScreenModel()
        #expect(model.terminalOptions.cols == 80)
        #expect(model.terminalOptions.rows == 24)
    }
}
