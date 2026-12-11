import SwiftUI
import TetherClient
import TetherCore
import TetherUI

/// The one window: a cmux-style vertical sidebar (each host a group with its connection dot, its sessions as tabs)
/// and the selected session's live terminal in the main area.
struct RemoteWindow: View {
    @Bindable var app: RemoteAppModel

    var body: some View {
        content
            // The identity is read after the window is up (a Keychain prompt must not hold it back).
            .task { await app.load() }
    }

    @ViewBuilder private var content: some View {
        if let error = app.startupError {
            ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
        } else if let hosts = app.hosts, let pairing = app.pairing {
            NavigationSplitView {
                RemoteSidebar(hosts: hosts, selection: $app.selection)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
            } detail: {
                detail(hosts)
            }
            .sheet(isPresented: $app.isAddingHost) {
                AddHostView(app: app, pairing: pairing)
            }
            .onChange(of: app.selection, initial: true) { _, route in
                app.pane.show(route, hosts: hosts)
            }
        } else {
            ProgressView("Opening Tether Remote…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func detail(_ hosts: PairedHostsModel) -> some View {
        if hosts.isEmpty {
            ContentUnavailableView {
                Label("No hosts yet", systemImage: "desktopcomputer")
            } description: {
                Text("Pair with a Mac or a server that runs tetherd: run tetherd pair there, then paste its link.")
            } actions: {
                Button("Add Host") { app.addHost() }
                    .buttonStyle(.borderedProminent)
            }
        } else if let route = app.pane.route, let model = app.pane.model, let link = hosts.link(route.hostID) {
            RemoteTerminalPane(model: model, link: link, retry: { app.retry(route.hostID) })
                .id(route)
        } else {
            ContentUnavailableView("Select a session", systemImage: "terminal",
                                   description: Text("Pick a session in the sidebar to open its terminal."))
        }
    }
}

/// Hosts as groups, sessions as tabs. A host that is not live shows its state line under its name ("Connecting to
/// {host}…", "Updated {age}", "Last seen {age}") and its last known sessions greyed.
struct RemoteSidebar: View {
    let hosts: PairedHostsModel
    @Binding var selection: SessionRoute?

    var body: some View {
        List(selection: $selection) {
            ForEach(HostSidebar.groups(rows: hosts.rows, links: hosts.links)) { group in
                let link = hosts.link(group.hostID)
                Section {
                    if let link, link.isLive, group.tabs.isEmpty {
                        Text(link.emptyTitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(group.tabs) { tab in
                        SidebarTabRow(tab: tab, stale: link?.isLive != true)
                            .tag(tab.route)
                    }
                } header: {
                    SidebarHostHeader(group: group, status: hosts.rows.first { $0.id == group.hostID }?.status,
                                      link: link)
                }
            }
        }
        .listStyle(.sidebar)
    }
}

/// A host's name, its connection dot (with a label for VoiceOver) and, while not live, its state line.
struct SidebarHostHeader: View {
    let group: HostSidebar.Group
    let status: HostStatus?
    let link: RemoteHostLink?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    // DESIGN.md: a status colour always comes with its own symbol, never colour alone.
                    Image(systemName: symbol)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(color)
                        .accessibilityHidden(true)
                    Text(group.name)
                        .font(.headline)
                }
                if let status, let header = link?.header(status, now: context.date) {
                    HStack(spacing: 4) {
                        if let symbol = header.symbol {
                            Image(systemName: symbol)
                        }
                        Text(header.text)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText(now: context.date))
        }
    }

    /// "{host}, {state}", then the state line when there is one ("Last seen …", "Connecting to …").
    private func accessibilityText(now: Date) -> String {
        var parts = [group.name, group.dot.label]
        if let status, let header = link?.header(status, now: now) { parts.append(header.text) }
        return parts.joined(separator: ", ")
    }

    private var symbol: String {
        switch group.dot {
        case .connected: "checkmark.circle.fill"
        case .connecting: "arrow.triangle.2.circlepath"
        case .offline: "moon.zzz"
        case .revoked: "xmark.circle"
        }
    }

    private var color: Color {
        switch group.dot {
        case .connected: .green
        case .connecting: .yellow
        case .offline: .gray
        case .revoked: .red
        }
    }
}

/// One session: its title and its folder; greyed while its host is not live.
struct SidebarTabRow: View {
    let tab: HostSidebar.Tab
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(tab.title)
                .lineLimit(1)
            if let folder = tab.folder {
                Text(folder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .opacity(stale ? 0.55 : 1)
    }
}
