import Foundation
import Testing
@testable import TetheriOS
import TetherCore
import TetherUI
import SwiftUI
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

/// E03 story 4: delivered alerts that no longer point at something waiting are tidied after a live Welcome; the
/// pre-prompt and the denied row read as EXPERIENCE.md writes them.
@MainActor @Suite struct PushTests {
    @Test func staleAlertsAreThoseNoLongerWaiting() {
        let link = RemoteHostLink(hostID: "h1", name: "Mac")
        let waiting = SessionInfo(sessionID: .makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 1,
                                  name: "docs", agentState: .waitingForInput)
        let working = SessionInfo(sessionID: .makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 2,
                                  name: "web", agentState: .working)
        link.seed(sessions: [waiting, working], seenAt: Date())
        #expect(!PushCoordinator.isStale(PushRoute(hostID: "h1", kind: .input, sessionID: waiting.sessionID), link: link))
        #expect(PushCoordinator.isStale(PushRoute(hostID: "h1", kind: .input, sessionID: working.sessionID), link: link))
        #expect(PushCoordinator.isStale(PushRoute(hostID: "h1", kind: .input, sessionID: .makeV7()), link: link),
                "a session the host no longer lists")
        #expect(PushCoordinator.isStale(PushRoute(hostID: "h1", kind: .approval, sessionID: waiting.sessionID,
                                                  requestID: .makeV7()), link: link), "no open card for the request")
    }

    @Test func theCopyIsEXPERIENCEs() {
        #expect(PushCoordinator.prePrompt == "Get approval requests even when Tether is closed")
        #expect(PushCoordinator.deniedText == "Notifications are off. You'll only see approvals while Tether is open.")
        #expect(NotificationSettingsSection.kinds.map(\.on) == [true, true, true, false, false])
    }
}

/// Tabletop: the accessory bar sits on the keys, whole on the bottom screen (measured on the iPhone Duo, iOS 27.3).
@Suite struct TabletopBarTests {
    @Test @MainActor func theBarEndsOnTheKeysBelowTheHinge() {
        // The 951 pt window with a 82 pt top inset: the hinge is at 393.5 in the layout, the keys at 473.5.
        let fold: CGFloat = 951 / 2 - 82
        let top = TabletopLayout<EmptyView>.barTop(fold: fold)
        // Keys at 555 pt, read off a screenshot (±1 pt).
        #expect(abs(top + AccessoryBarView.height - (555 - 82)) <= 1, "the bar's bottom edge is the keys' top")
        #expect(top > fold, "the whole bar is on the bottom screen, clear of the hinge")
    }
}
