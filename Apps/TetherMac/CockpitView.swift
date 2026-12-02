import SwiftUI
import TetherCore
import TetherUI

/// The cockpit window (⌘0, menu bar Open Cockpit, Dock icon; EXPERIENCE.md#mac): a split view with Inbox, Sessions,
/// Finished and Devices in the sidebar and the approval card or the session inspector in the detail. Statuses come
/// from `SessionStatus.of(_:)` (host fields only, AD-12) and the order from `CockpitLists`; approvals from the
/// link's `ApprovalInboxModel` (epic-multi-agent-cockpit story 2).
struct CockpitView: View {
    let controller: AppController
    @Environment(\.openWindow) private var openWindow
    @State private var selection: CockpitItem?

    private var model: HostMenuModel { controller.model }

    var body: some View {
        Group {
            switch model.state {
            case .notRunning(let reason):
                ContentUnavailableView {
                    Label(HostMenuModel.notRunningTitle, systemImage: "bolt.horizontal.circle")
                } description: {
                    if let reason { Text(reason) }
                } actions: {
                    Button("Start host") { controller.registerHost() }
                }
            case .connecting:
                ProgressView(model.hostLine)
            case .running:
                // Re-evaluates elapsed times and the one-hour Finished rule every minute.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    split(model.lists(at: context.date), now: context.date)
                }
            }
        }
        .frame(minWidth: 640, minHeight: 360)
        .onAppear { controller.cockpitOpen = true }
        .onDisappear { controller.cockpitOpen = false }
    }

    private func split(_ lists: CockpitLists, now: Date) -> some View {
        NavigationSplitView {
            List(selection: $selection) {
                inboxSection(now: now)
                Section("Sessions") {
                    ForEach(lists.active, id: \.sessionID) { row($0, now: now) }
                }
                if !lists.finished.isEmpty {
                    Section("Finished") {
                        ForEach(lists.finished, id: \.sessionID) { row($0, now: now) }
                    }
                }
                Section {
                    Label("Devices", systemImage: "iphone")
                        .tag(CockpitItem.devices)
                }
            }
            .contextMenu(forSelectionType: CockpitItem.self) { items in
                if let session = session(items.first) {
                    rowMenu(session, finished: lists.finished.contains { $0.sessionID == session.sessionID })
                }
            } primaryAction: { items in
                // Return / double-click open a session's terminal; on an approval they do nothing (only ⌘⏎ / ⌘⌫ on
                // the focused card answer it).
                if let session = session(items.first) { controller.openTerminal(session) }
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 300)
        } detail: {
            detail(lists, now: now)
        }
        .focusedSceneValue(\.cockpitSession, session(selection))
        .onAppear {
            // Opening the cockpit selects what most needs the owner: the oldest pending approval, else the first
            // session (so ⌘O / Return act on it).
            if takeRequestedApproval() { return }
            if selection == nil, let first = controller.inbox?.pending.first {
                selection = .approval(first.id)
            } else if selection == nil, let first = lists.active.first {
                selection = .session(first.sessionID)
            }
        }
        .onChange(of: controller.requestedApproval) { _, _ in _ = takeRequestedApproval() }
        .toolbar {
            ToolbarItem {
                Button("New Session", systemImage: "plus") { newSession() }
                    .help("New Session (⌘N)")
            }
        }
    }

    private func row(_ session: SessionInfo, now: Date) -> some View {
        let review = controller.inbox?.pending(for: session.sessionID).first
        return CockpitSessionRow(session: session, host: controller.hostDisplayName,
                                 elapsed: SessionRowText.elapsed(since: model.lastActivity(of: session), now: now))
            .tag(CockpitItem.session(session.sessionID))
            .accessibilityAction(named: "Open") { controller.openTerminal(session) }
            .accessibilityActions {
                if let review {
                    Button("Review approval") { selection = .approval(review.id) }
                }
            }
    }

    /// Inbox: pending approvals first (oldest first), then the last 24 h greyed; the header counts pending only.
    @ViewBuilder private func inboxSection(now: Date) -> some View {
        if let inbox = controller.inbox {
            let items = inbox.items(now: now)
            Section {
                ForEach(items.pending) { card in
                    ApprovalInboxRow(model: card).tag(CockpitItem.approval(card.id))
                }
                if items.pending.isEmpty {
                    Label("Nothing needs you.", systemImage: "tray").foregroundStyle(.secondary)
                }
                ForEach(items.history) { record in
                    ApprovalHistoryRow(record: record, session: sessionTitle(record.sessionID, card: record.requestID))
                        .tag(CockpitItem.approval(record.requestID))
                }
            } header: {
                HStack {
                    Text("Inbox")
                    Spacer()
                    InboxBadge(count: inbox.pendingCount)
                }
            }
        }
    }

    /// The session's row title, else the name the request carried, else "Ended session".
    private func sessionTitle(_ sessionID: WireID?, card requestID: WireID) -> String {
        if let sessionID, let session = model.sessions.first(where: { $0.sessionID == sessionID }) {
            return session.rowTitle
        }
        return controller.inbox?.card(requestID)?.card.request.sessionName ?? "Ended session"
    }

    /// Selects the approval a notification click or Review asked for.
    private func takeRequestedApproval() -> Bool {
        guard let id = controller.requestedApproval else { return false }
        controller.requestedApproval = nil
        selection = .approval(id)
        return true
    }

    @ViewBuilder private func rowMenu(_ session: SessionInfo, finished: Bool) -> some View {
        if let review = controller.inbox?.pending(for: session.sessionID).first {
            Button("Review Approval") { selection = .approval(review.id) }
            Divider()
        }
        Button("Open in New Window") { controller.openTerminal(session) }
        Button("Copy cwd") { controller.copyWorkingDirectory(of: session) }
            .disabled(session.cwd == nil)
        Divider()
        Button("Terminate Session…", role: .destructive) { controller.terminate(session) }
            .disabled(session.state == .exited)
        if finished {
            Button("Dismiss") { model.dismiss(session.sessionID) }
        }
    }

    @ViewBuilder private func detail(_ lists: CockpitLists, now: Date) -> some View {
        switch selection {
        case .devices?:
            DevicesSettingsView(controller: controller)
        case .approval(let id)?:
            approvalDetail(id)
        case .session?:
            if let session = session(selection) {
                SessionInspector(controller: controller, session: session, now: now)
            } else {
                placeholder(lists)
            }
        case nil:
            placeholder(lists)
        }
    }

    /// The approval card, focused so ⌘⏎ / ⌘⌫ act on it; a history row this Mac never saw as a card shows what the
    /// host's events say.
    @ViewBuilder private func approvalDetail(_ id: WireID) -> some View {
        if let card = controller.inbox?.card(id) {
            ScrollView {
                ApprovalCardView(model: card, keyboardShortcuts: true, focusOnAppear: true)
                    .id(id)
                    .padding(20)
                    .frame(maxWidth: 720)
            }
        } else if let record = controller.inbox?.records[id] {
            ApprovalHistoryDetail(record: record, session: sessionTitle(record.sessionID, card: id))
        } else {
            ContentUnavailableView("This request is no longer listed", systemImage: "tray")
        }
    }

    @ViewBuilder private func placeholder(_ lists: CockpitLists) -> some View {
        if model.sessions.isEmpty {
            ContentUnavailableView {
                Label("No sessions on \(controller.hostDisplayName)", systemImage: "terminal")
            } description: {
                Text("Start one with New Session (⌘N).")
            } actions: {
                Button("New Session") { newSession() }
            }
        } else {
            ContentUnavailableView("Select a session", systemImage: "sidebar.left",
                                   description: Text("\(lists.all.count) sessions on \(controller.hostDisplayName)."))
        }
    }

    private func session(_ item: CockpitItem?) -> SessionInfo? {
        guard case .session(let id)? = item else { return nil }
        return model.sessions.first { $0.sessionID == id }
    }

    private func newSession() {
        NSApp.activate()
        openWindow(id: "new-session")
    }
}

enum CockpitItem: Hashable {
    case approval(WireID)
    case session(WireID)
    case devices
}

extension FocusedValues {
    /// The cockpit's selected session: ⌘O opens its terminal window.
    @Entry var cockpitSession: SessionInfo?
}

/// A cockpit row (DESIGN.md `session-row`): badge, agent + project, cwd tail and host, elapsed time; sessions that
/// need the owner get the orange leading rule. VoiceOver reads it as one element.
struct CockpitSessionRow: View {
    let session: SessionInfo
    let host: String
    let elapsed: String

    var body: some View {
        let status = SessionStatus.of(session)
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(status.needsYou ? SessionStatus.Tone.approval.color : .clear)
                .frame(width: 4)
            StatusBadge(status: status, showsLabel: false)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.rowTitle).font(.headline).lineLimit(1)
                Text(subtitle(status)).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Text(elapsed).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SessionRowText.accessibilityLabel(session, host: host, elapsed: elapsed))
    }

    /// Status label (the dense row shows only the symbol) and host; the project is already in the title.
    private func subtitle(_ status: SessionStatus) -> String {
        "\(status.label) · \(host)"
    }
}

/// The detail pane: status, agent, cwd, command, last activity, Open Terminal (EXPERIENCE.md#mac).
struct SessionInspector: View {
    let controller: AppController
    let session: SessionInfo
    let now: Date

    var body: some View {
        let status = SessionStatus.of(session)
        Form {
            // The session's pending approvals, on the shared card (each answers only while it has focus).
            ForEach(controller.inbox?.pending(for: session.sessionID) ?? []) { card in
                Section {
                    ApprovalCardView(model: card, keyboardShortcuts: true)
                }
            }
            Section {
                LabeledContent("Status") { StatusBadge(status: status) }
                if session.hookSilent == true, session.state != .exited {
                    Text("No events from \(session.agentName) for a while. Open the terminal to check on it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if session.state == .exited {
                    LabeledContent("Exit", value: exitText)
                }
                LabeledContent("Agent", value: session.agentName)
                LabeledContent("Directory") {
                    Text(session.cwd ?? "—").font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                }
                LabeledContent("Command") {
                    Text(controller.command(for: session)).font(.system(.callout, design: .monospaced))
                        .lineLimit(2).truncationMode(.middle)
                }
                LabeledContent("Last activity") {
                    let last = controller.model.lastActivity(of: session)
                    Text("\(last.formatted(date: .omitted, time: .shortened)) · "
                         + "\(SessionRowText.elapsed(since: last, now: now)) ago")
                        .monospacedDigit()
                }
                LabeledContent("Host", value: controller.hostDisplayName)
            } header: {
                Text(session.rowTitle).font(.title3)
            }
            Section {
                HStack {
                    Button("Open Terminal") { controller.openTerminal(session) }
                        .buttonStyle(.borderedProminent)
                        .help("Open Terminal (⌘O)")
                    Spacer()
                    Button("Terminate Session…", role: .destructive) { controller.terminate(session) }
                        .disabled(session.state == .exited)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var exitText: String {
        if let code = session.exitCode { return "Exited with status \(code)" }
        return session.exitReason == .hostRestarted ? "Ended when the host restarted" : "Exited"
    }
}
