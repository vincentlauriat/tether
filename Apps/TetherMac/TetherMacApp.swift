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
            }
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
