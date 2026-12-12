import AppKit
import SwiftUI
import TetherUI
import UserNotifications

/// Tether Remote (epic-remote-mac-client): a Mac with no host of its own drives remote tetherd hosts, cmux-style.
/// One window. File → New Session (⌘N) on a host that lists it, Add Host… (⌘⇧N) pairs a host from a pasted link;
/// View → Notifications (⌘⇧I) opens the panel, Go to Latest Unread (⌘⇧U) selects the newest session that needs you.
@main
struct TetherRemoteApp: App {
    @NSApplicationDelegateAdaptor(RemoteAppDelegate.self) private var delegate
    private let app = RemoteAppModel.shared

    var body: some Scene {
        Window("Tether Remote", id: "main") {
            RemoteWindow(app: app)
                .frame(minWidth: 720, minHeight: 420)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                NewSessionCommand(app: app)
                Button("Add Host…") { app.addHost() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(after: .sidebar) {
                AttentionCommands(app: app)
            }
        }
    }
}

/// ⌘N: New Session on the shown session's host, else the first host that lists `session.create`; off when none does.
private struct NewSessionCommand: View {
    let app: RemoteAppModel

    var body: some View {
        Button("New Session…") { app.newSession() }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(app.newSessionTarget == nil)
    }
}

/// ⌘⇧I toggles the notification panel; ⌘⇧U selects the most recent unread item's session.
private struct AttentionCommands: View {
    let app: RemoteAppModel

    var body: some View {
        Button(app.isPanelShown ? "Hide Notifications" : "Show Notifications") { app.isPanelShown.toggle() }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(app.hosts == nil)
        Button("Go to Latest Unread") { app.jumpToMostRecentUnread() }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(!app.canJumpToUnread)
    }
}

/// Quitting saves the session cache; closing the window quits (there is nothing to keep running without it). A
/// clicked notification selects its session.
final class RemoteAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Before launch finishes, so a click that launched the app is delivered too.
    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    func applicationWillTerminate(_ notification: Notification) {
        RemoteAppModel.shared.saveSessionCache()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Notifications are posted only while the app is not active; one that lands as it becomes active stays quiet.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let hostID = info["hostID"] as? String, let sessionID = info["sessionID"] as? String else { return }
        await MainActor.run {
            RemoteAppModel.shared.openNotification(hostID: hostID, sessionID: sessionID)
        }
    }
}
