import AppKit
import SwiftUI
import TetherClient
import TetherUI

/// Tether.app (story 1.6): a menu bar extra over tetherd, which it registers as a LaunchAgent. Quitting the app
/// leaves tetherd and its sessions running (AD-3).
@main
struct TetherMacApp: App {
    @State private var controller = AppController()

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel(controller: controller)
        } label: {
            Image(nsImage: MenuBarGlyph.image(controller.model.glyph))
                .task { controller.launch() }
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
                OpenSessionCommand()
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

private struct OpenSessionCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Session…") {
            NSApp.activate()
            openWindow(id: "open-session")
        }
        .keyboardShortcut("o")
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
