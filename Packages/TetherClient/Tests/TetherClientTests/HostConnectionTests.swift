import Testing
import TetherCore
@testable import TetherClient

@Suite struct HostConnectionTests {
    @Test func dialsTheTSPPortByDefault() async {
        let connection = HostConnection()
        #expect(connection.port == TetherConstants.tspPort)
        #expect(await connection.transportIdentity.port == 7341)
    }
}
