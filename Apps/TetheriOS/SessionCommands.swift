import SwiftUI
import TetherClient
import TetherCore
import TetherUI

/// Restart and Delete from the iPhone or iPad (a running session is confirmed first): the session list's swipe and
/// context menu, and the exited-session footer. The command, its sentences and its dialogs are TetherUI's
/// `SessionCommand`, shared with Tether Remote; this is the iOS navigation around them.
extension SessionCommand {
    /// Runs the command on `link`. A restarted session that is open (or `follow`) is replaced by the new one; a
    /// deleted session that is open closes. Returns the message to show when it fails; `nil` also when the session
    /// is already gone (another device or window removed or restarted it).
    @MainActor
    func run(on link: RemoteHostLink, navigation: WindowNavigation, follow: Bool = false) async -> String? {
        let isOpen = navigation.selected?.session.sessionID == session.sessionID
        switch await perform(on: link) {
        case .restarted(let fresh):
            if follow || isOpen { navigation.select(SessionRoute(hostID: link.hostID, session: fresh)) }
            return nil
        case .deleted:
            if isOpen { navigation.path = [] }
            return nil
        case .gone:
            return nil
        case .failed(let text):
            return text
        }
    }
}
