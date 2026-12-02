import SwiftUI
import TetherClient
import UIKit
import TetherUI

@main
struct TetheriOSApp: App {
    @State private var app = AppModel.live()
    /// APNs callbacks (E03 story 4).
    @UIApplicationDelegateAdaptor(TetherAppDelegate.self) private var delegate
    /// The app's phase across all its windows (story 2.6): one window going to the background must not close the
    /// links while another is still on screen.
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // DESIGN.md `inbox-badge`: the Inbox count is approval orange, not the system red. The item's own
        // `badgeColor` is not read by the tab bar SwiftUI's TabView builds, so the bar's item appearances carry it.
        let orange = UIColor(SessionStatus.Tone.approval.color)
        UITabBarItem.appearance().badgeColor = orange
        let item = UITabBarItemAppearance()
        for state in [item.normal, item.selected, item.focused, item.disabled] {
            state.badgeBackgroundColor = orange
            state.badgeTextAttributes = [.foregroundColor: UIColor.onStatusApproval]
        }
        let bar = UITabBarAppearance()
        bar.configureWithDefaultBackground()
        bar.stackedLayoutAppearance = item
        bar.inlineLayoutAppearance = item
        bar.compactInlineLayoutAppearance = item
        UITabBar.appearance().standardAppearance = bar
        UITabBar.appearance().scrollEdgeAppearance = bar
    }

    var body: some Scene {
        WindowGroup {
            RootView(app: app)
                .tint(.tetherTeal)
                .task { app.push.start(app: app) }
        }
        .commands { TetherCommands(app: app) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: Task { await app.becameActive() }
            case .inactive: app.resignedActive()
            case .background:
                // Started now, not inside the task: iOS may suspend the app before the task first runs.
                let token = UIApplication.shared.beginBackgroundTask(withName: "Close Tether links")
                Task {
                    await app.enteredBackground()
                    if token != .invalid { UIApplication.shared.endBackgroundTask(token) }
                }
            default: break
            }
        }
    }
}

extension Color {
    /// DESIGN.md "Tether teal": `{colors.accent}` / `{colors.accent-dark}`.
    static let tetherTeal = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x3C / 255, green: 0xCF / 255, blue: 0xC2 / 255, alpha: 1)
            : UIColor(red: 0x0B / 255, green: 0x6F / 255, blue: 0x68 / 255, alpha: 1)
    })
}
