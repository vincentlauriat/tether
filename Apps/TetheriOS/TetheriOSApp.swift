import SwiftUI
import TetherClient
import TetherUI

@main
struct TetheriOSApp: App {
    @State private var app = AppModel.live()

    var body: some Scene {
        WindowGroup {
            RootView(app: app)
                .tint(.tetherTeal)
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
