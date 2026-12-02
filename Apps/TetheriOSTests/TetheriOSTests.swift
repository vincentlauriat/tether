import Foundation
import Testing
import TetherUI
import UIKit

@Suite struct TetheriOSTests {
    @Test func hostAppHasTheiOSBundleIdentifier() {
        #expect(Bundle.main.bundleIdentifier == "fr.lauriat.tether.ios")
    }

    @Test func hostAppDeclaresTheBonjourService() {
        let services = Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String]
        #expect(services == ["_tether._tcp"])
    }
}

@Suite struct TetheriOSPrivacyKeysTests {
    @Test func cameraAndFaceIDPromptsAreExplained() {
        for key in ["NSCameraUsageDescription", "NSFaceIDUsageDescription", "NSLocalNetworkUsageDescription"] {
            let text = Bundle.main.object(forInfoDictionaryKey: key) as? String
            #expect(text?.isEmpty == false, "\(key) missing")
        }
    }
}

/// Story 2.4: CJK input goes through the system marked-text interface; only committed text reaches the session.
@MainActor @Suite struct TerminalIMETests {
    @Test func markedTextIsNotSentAndCommittedTextIsSentOnce() async throws {
        let surface = SwiftTermSurface()
        var sent: [UInt8] = []
        surface.onInput = { sent += $0 }
        let input = try #require(surface.view as? UITextInput)
        input.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        input.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
        try await Task.sleep(for: .milliseconds(200))
        #expect(sent.isEmpty, "composing text stays on the device")

        input.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0))
        input.unmarkText()
        try await Task.sleep(for: .milliseconds(200))
        #expect(sent == Array("日本".utf8))
    }
}
