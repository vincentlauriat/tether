import AppKit
import SwiftUI
import TetherUI
import UserNotifications

/// Tether Remote (epic-remote-mac-client): a Mac with no host of its own drives remote tetherd hosts, cmux-style.
/// Several windows, each with its own panes; the layout (windows, splits, fractions, sessions) is Tether Remote's own
/// and comes back at launch, so SwiftUI's window restoration is off (it would open the windows twice).
///
/// File: New Window (⌘N), New Session… (⌘T) on a host that lists it, Add Host… (⌘⇧N), Close Pane (⌘W), Close
/// Window (⌘⇧W). Pane: Split Right (⌘D), Split Down (⌘⇧D), Focus Left/Right/Up/Down (⌘⌥ arrows). View: Notifications
/// (⌘⇧I), Go to Latest Unread (⌘⇧U).
@main
struct TetherRemoteApp: App {
    @NSApplicationDelegateAdaptor(RemoteAppDelegate.self) private var delegate
    private let app = RemoteAppModel.shared

    var body: some Scene {
        WindowGroup("Tether Remote", id: "main", for: UUID.self) { $windowID in
            RemoteWindow(app: app, windowID: $windowID)
                .frame(minWidth: 720, minHeight: 420)
        }
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .newItem) {
                FileCommands(app: app)
            }
            CommandGroup(replacing: .saveItem) {
                CloseCommands(app: app)
            }
            CommandMenu("Pane") {
                PaneCommands(app: app)
            }
            CommandGroup(after: .sidebar) {
                AttentionCommands(app: app)
            }
        }
    }
}

/// ⌘N a new window; ⌘T New Session on the focused pane's host, else the first host that lists `session.create` (off
/// when none does); ⌘⇧N Add Host.
private struct FileCommands: View {
    let app: RemoteAppModel
    @FocusedValue(\.remoteWindowID) private var windowID
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Window") { openWindow(id: "main", value: app.newWindow()) }
            .keyboardShortcut("n", modifiers: .command)
        Button("New Session…") { app.newSession(in: windowID) }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(app.newSessionTarget(in: windowID) == nil)
        Button("Add Host…") { app.addHost(in: windowID) }
            .keyboardShortcut("n", modifiers: [.command, .shift])
    }
}

/// ⌘W closes the focused pane (the window's only pane: the window); ⌘⇧W closes the window. Neither ends a session.
private struct CloseCommands: View {
    let app: RemoteAppModel
    @FocusedValue(\.remoteWindowID) private var windowID

    var body: some View {
        Button("Close Pane") { app.closePane(in: windowID) }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(windowID == nil)
        Button("Close Window") { app.closeWindow(windowID) }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(windowID == nil)
    }
}

/// ⌘D / ⌘⇧D split the focused pane; ⌘⌥ arrows move the focus to the nearest pane in that direction.
private struct PaneCommands: View {
    let app: RemoteAppModel
    @FocusedValue(\.remoteWindowID) private var windowID

    var body: some View {
        Button("Split Right") { app.split(.horizontal, in: windowID) }
            .keyboardShortcut("d", modifiers: .command)
        Button("Split Down") { app.split(.vertical, in: windowID) }
            .keyboardShortcut("d", modifiers: [.command, .shift])
        Divider()
        Button("Focus Left") { app.moveFocus(.left, in: windowID) }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
        Button("Focus Right") { app.moveFocus(.right, in: windowID) }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
        Button("Focus Up") { app.moveFocus(.up, in: windowID) }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
        Button("Focus Down") { app.moveFocus(.down, in: windowID) }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
    }
}

/// ⌘⇧I toggles the window's notification panel; ⌘⇧U selects the most recent unread item's session.
private struct AttentionCommands: View {
    let app: RemoteAppModel
    @FocusedValue(\.remoteWindowID) private var windowID

    var body: some View {
        let shown = app.isPanelShown(in: windowID)
        Button(shown ? "Hide Notifications" : "Show Notifications") { app.setPanel(!shown, in: windowID) }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(app.hosts == nil)
        Button("Go to Latest Unread") { app.jumpToMostRecentUnread(in: windowID) }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(!app.canJumpToUnread)
    }
}

/// Quitting saves the session cache and the layout (every window comes back); closing the last window quits (there
/// is nothing to keep running without it) and keeps that window's panes for the next launch. A clicked notification
/// selects its session.
final class RemoteAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Before launch finishes, so a click that launched the app is delivered too.
    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    /// From here on, windows closing because the app quits keep their layout.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        RemoteAppModel.shared.prepareToTerminate()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        RemoteAppModel.shared.saveSessionCache()
        RemoteAppModel.shared.saveLayout()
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
