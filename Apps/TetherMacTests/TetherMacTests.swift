import Foundation
import Testing

@Suite struct TetherMacTests {
    @Test func hostAppHasTheMacBundleIdentifier() {
        #expect(Bundle.main.bundleIdentifier == "fr.lauriat.tether.mac")
    }

    @Test func hostAppEmbedsTheDaemon() {
        let daemon = Bundle.main.bundleURL.appending(path: "Contents/MacOS/tetherd")
        #expect(FileManager.default.isExecutableFile(atPath: daemon.path))
    }
}
