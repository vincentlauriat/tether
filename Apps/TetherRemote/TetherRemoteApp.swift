import AppKit
import SwiftUI

/// Tether Remote (epic-remote-mac-client): a Mac with no host of its own drives remote tetherd hosts, cmux-style.
/// One window; File → Add Host… (⌘⇧N) pairs a host from a pasted link.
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
                Button("Add Host…") { app.addHost() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }
    }
}

/// Quitting saves the session cache; closing the window quits (there is nothing to keep running without it).
final class RemoteAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        RemoteAppModel.shared.saveSessionCache()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
