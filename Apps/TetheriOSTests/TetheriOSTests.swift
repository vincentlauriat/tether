import Foundation
import Testing
@testable import TetheriOS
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

/// epic-multi-agent-cockpit story 3: ⌘I and ⌘⇧A reach the Inbox on both shells; "Open in New Window" can carry its
/// session in a user activity.
@MainActor @Suite struct CockpitNavigationTests {
    @Test func theInboxShortcutsHaveTheirCommands() {
        #expect(WindowCommand(debugName: "inbox") == .inbox)
        #expect(WindowCommand(debugName: "oldest-approval") == .oldestApproval)
    }

    @Test func theInboxOpensAsATabOnTheStackAndInTheSidebarOnTheSplitView() {
        let route = ApprovalRoute(hostID: "h1", requestID: .makeV7())
        let stack = WindowNavigation()
        stack.openApproval(route)
        #expect(stack.tab == .inbox && stack.inboxPath == [route] && !stack.showsInbox)

        let split = WindowNavigation()
        split.shownLayout = WindowLayout(shell: .split)
        split.showsSettings = true
        split.openApproval(route)
        #expect(split.showsInbox && !split.showsSettings && split.inboxPath == [route] && split.path.isEmpty)
        split.review(route)
        #expect(split.reviewSheet == route, "Review: the card as a sheet")
    }

    @Test func openInNewWindowIsADeclaredActivity() {
        let types = Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String]
        #expect(types?.contains(SessionWindowActivity.type) == true)
    }
}
