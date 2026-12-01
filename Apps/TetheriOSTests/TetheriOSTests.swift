import Foundation
import Testing

@Suite struct TetheriOSTests {
    @Test func hostAppHasTheiOSBundleIdentifier() {
        #expect(Bundle.main.bundleIdentifier == "fr.lauriat.tether.ios")
    }

    @Test func hostAppDeclaresTheBonjourService() {
        let services = Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String]
        #expect(services == ["_tether._tcp"])
    }
}
