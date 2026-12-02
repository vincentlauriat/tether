import AppKit
import SwiftUI
import TetherClient
import TetherCore
import TetherUI

/// Tether.app (story 1.6): a menu bar extra over tetherd, which it registers as a LaunchAgent. Quitting the app
/// leaves tetherd and its sessions running (AD-3).
@main
struct TetherMacApp: App {
    @State private var controller = AppController()
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel(controller: controller)
        } label: {
            MenuBarLabel(controller: controller, delegate: delegate)
        }
        .menuBarExtraStyle(.window)

        Window("New Session", id: "new-session") {
            NewSessionView(controller: controller)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .commands {
            CommandGroup(replacing: .newItem) {
                NewSessionCommand()
                Button("New Tab") { controller.newSessionTab() }
                    .keyboardShortcut("t")
                    .disabled(controller.link == nil)
                OpenSessionCommand(controller: controller)
            }
            TerminalCommands(windows: controller.terminals)
        }

        Window("Open Session", id: "open-session") {
            OpenSessionView(controller: controller)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            SettingsView(controller: controller)
        }

        Window("Cockpit", id: "cockpit") {
            CockpitView(controller: controller)
        }
        .defaultSize(width: 920, height: 640)
        .defaultLaunchBehavior(.suppressed)
        .keyboardShortcut("0")
    }
}

private struct NewSessionCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Session…") { openWindow(id: "new-session") }
            .keyboardShortcut("n")
    }
}

/// ⌘O: the cockpit's selected session opens in its terminal window; elsewhere, the Open Session picker.
private struct OpenSessionCommand: View {
    let controller: AppController
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.cockpitSession) private var cockpitSession

    var body: some View {
        Button(cockpitSession == nil ? "Open Session…" : "Open Terminal") {
            if let cockpitSession {
                controller.openTerminal(cockpitSession)
            } else {
                NSApp.activate()
                openWindow(id: "open-session")
            }
        }
        .keyboardShortcut("o")
    }
}

/// The menu bar glyph. Always alive, so it launches the controller and lends it SwiftUI's `openWindow` (Dock
/// reopen and `-TetherOpenOnLaunch cockpit` open the cockpit through it).
private struct MenuBarLabel: View {
    let controller: AppController
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Image(nsImage: MenuBarGlyph.image(controller.model.glyph))
            .task {
                controller.openWindowAction = { openWindow(id: $0) }
                controller.openSettingsAction = { openSettings() }
                delegate.onReopen = { [controller] in controller.openCockpit() }
                controller.launch()
            }
    }
}

/// Clicking the Dock icon with no window open shows the cockpit (EXPERIENCE.md#mac).
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor var onReopen: (@MainActor () -> Void)?

    @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { onReopen?() }
        return true
    }
}

/// Terminal.app conventions for the key terminal window: ⌘K, ⌘+/⌘−, Option as Meta per window (R7 AC4).
/// ⌘C/⌘V reach the grid through the standard Edit menu (copy:/paste: on the responder chain).
private struct TerminalCommands: Commands {
    let windows: TerminalWindows

    var body: some Commands {
        CommandMenu("Terminal") {
            Button("Clear Screen") { windows.key?.clearLocalView() }
                .keyboardShortcut("k")
                .disabled(windows.key == nil)
            Divider()
            Button("Bigger") { windows.key?.biggerFont() }
                .keyboardShortcut("+")
                .disabled(windows.key == nil)
            Button("Smaller") { windows.key?.smallerFont() }
                .keyboardShortcut("-")
                .disabled(windows.key == nil)
            Divider()
            Toggle("Use Option as Meta Key", isOn: Binding(
                get: { windows.key?.optionAsMeta ?? true },
                set: { windows.key?.optionAsMeta = $0 }))
                .disabled(windows.key == nil)
        }
    }
}
