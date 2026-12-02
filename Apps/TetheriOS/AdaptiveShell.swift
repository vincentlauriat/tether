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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            // The whole window, safe areas and the keyboard included: the keyboard sliding up must not turn a portrait
            // window "landscape" and flip the fold axis.
            let layout = layout(window: CGSize(
                width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom))
            shell(layout)
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: layout)
                // A fold or a posture change: the app keeps its links through a brief `inactive` (story 2.7).
                .onChange(of: layout) { _, _ in app.noteDisplayTransition() }
        }
        .background { HingeObserver { navigation.hinge = $0 } }
        .onChange(of: navigation.hinge) { _, _ in app.noteDisplayTransition() }
    }

    @ViewBuilder private func shell(_ layout: WindowLayout) -> some View {
        let _ = (navigation.shownLayout = layout)
        if layout.tabletop, let route = navigation.selected, let link = hosts.link(route.hostID),
           let screen = navigation.screen {
            // Tabletop (story 2.7): the terminal alone, above the hinge; the keyboard area below it.
            NavigationStack {
                TerminalScreen(app: app, link: link, route: route, screen: screen, navigation: navigation,
                               tabletop: true)
            }
        } else {
            switch layout.shell {
            case .stack: MainTabs(app: app, hosts: hosts, navigation: navigation)
            case .split: SplitShell(app: app, hosts: hosts, navigation: navigation)
            }
        }
    }

    /// The policy's inputs: size class, hinge, and the fold's axis across the window. UIKit gives no fold geometry;
    /// the inner display is taken to fold like a book, so the fold runs horizontally when the window is landscape.
    private func layout(window: CGSize) -> WindowLayout {
        var hinge = navigation.hinge
        var fold: FoldAxis = window.width > window.height ? .horizontal : .vertical
        #if DEBUG
        if let forced = navigation.forcedHinge { hinge = forced }
        if let forced = navigation.forcedFold { fold = forced }
        #endif
        return ShellLayoutPolicy.layout(width: widthClass, hinge: hinge, fold: fold)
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
