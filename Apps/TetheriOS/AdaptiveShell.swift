import SwiftUI
import TetherClient
import TetherUI

/// A sidebar row of the split view.
enum SidebarItem: Hashable {
    case session(SessionRoute)
    case settings
}

/// The window's shell, chosen from its size class by `ShellLayoutPolicy` (story 2.6; reused by later layouts): the
/// split view at regular width, the iPhone tab-and-stack shell otherwise. Both read the window's `WindowNavigation`,
/// so switching between them (Slide Over, a narrow split) keeps the selected session and its attached terminal.
struct AdaptiveShell: View {
    let app: AppModel
    let hosts: PairedHostsModel
    let navigation: WindowNavigation
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let layout = ShellLayoutPolicy.shell(width: widthClass)
        navigation.shownLayout = layout
        return Group {
            switch layout {
            case .stack: MainTabs(app: app, hosts: hosts, navigation: navigation)
            case .split: SplitShell(app: app, hosts: hosts, navigation: navigation)
            }
        }
    }

    private var widthClass: WidthClass {
        #if DEBUG
        if let forced = navigation.forcedWidth { return forced }
        #endif
        return switch sizeClass {
        case .regular: .regular
        case .compact: .compact
        default: .unspecified
        }
    }
}

/// iPad regular width (EXPERIENCE.md#ipad-regular-width): sessions grouped by host, then Settings, in the sidebar;
/// the selected session's terminal (or Settings) as detail.
struct SplitShell: View {
    let app: AppModel
    let hosts: PairedHostsModel
    let navigation: WindowNavigation
    /// Sidebar and detail side by side (EXPERIENCE.md), also in portrait; the owner can still hide the sidebar.
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: selection) {
                ForEach(hosts.rows) { row in
                    if let link = hosts.link(row.id) {
                        HostSection(row: row, link: link, selectable: true)
                    }
                }
                Section {
                    Label("Settings", systemImage: "gearshape").tag(SidebarItem.settings)
                }
            }
            .navigationTitle("Sessions")
            .refreshable { await hosts.connectAll() }
        } detail: {
            if navigation.showsSettings {
                SettingsView(app: app, hosts: hosts)
            } else if let route = navigation.selected, let link = hosts.link(route.hostID),
                      let screen = navigation.screen {
                NavigationStack {
                    TerminalScreen(app: app, link: link, route: route, screen: screen, navigation: navigation)
                }
                .id(route)
            } else {
                ContentUnavailableView("Select a session", systemImage: "terminal",
                                       description: Text("Choose a session in the sidebar, or press ⌘1."))
            }
        }
    }

    private var selection: Binding<SidebarItem?> {
        Binding(
            get: { navigation.showsSettings ? .settings : navigation.selected.map(SidebarItem.session) },
            set: { item in
                switch item {
                case .settings: navigation.selectSettings()
                case .session(let route): navigation.select(route)
                case nil: break
                }
            })
    }
}
