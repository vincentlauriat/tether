import SwiftUI
import TetherCore
import TetherUI

/// The notification panel (inspector, ⌘⇧I or the toolbar bell; epic-remote-mac-client story 2): everything that
/// needs the owner across the hosts, newest first. Approvals are answered on the shared approval card (⌘⏎ / ⌘⌫ while
/// a card has focus); sessions that wait are rows with Show. Approvals that left pending while the app watched stay
/// under Answered with their card ("Already approved on iPhone at 14:02") until Clear.
struct NotificationPanel: View {
    let app: RemoteAppModel
    let hosts: PairedHostsModel
    /// The window the panel is in: Show selects there.
    let windowID: UUID

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Needs you")
                    .font(.headline)
                if app.attention.items.isEmpty {
                    ContentUnavailableView("Nothing needs you.", systemImage: "tray")
                        .frame(maxWidth: .infinity)
                }
                ForEach(app.attention.items) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        PanelItemHeader(title: item.title, detail: item.detail, kind: item.kind,
                                        unread: app.attention.isUnread(item),
                                        show: item.route.map { route in { app.select(route, in: windowID) } })
                        if item.kind == .approval, let id = item.requestID,
                           let card = hosts.link(item.hostID)?.inbox.card(id) {
                            ApprovalCardView(model: card, keyboardShortcuts: true, requestMaxHeight: 240)
                        }
                    }
                }
                if !answered.isEmpty {
                    Divider()
                    HStack {
                        Text("Answered")
                            .font(.headline)
                        Spacer()
                        Button("Clear") { app.attention.clearAnswered() }
                    }
                    ForEach(answered, id: \.entry.id) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: row.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ApprovalCardView(model: row.card, requestMaxHeight: 160)
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    /// Answered approvals whose card the host's inbox still keeps (a pruned one is skipped).
    private var answered: [(entry: AttentionModel.Answered, card: ApprovalCardModel, detail: String)] {
        app.attention.answered.compactMap { entry in
            guard let link = hosts.link(entry.hostID), let card = link.inbox.card(entry.requestID) else { return nil }
            let session = link.session(entry.sessionID).map(HostSidebar.title(of:))
                ?? card.card.request.sessionName ?? "a session"
            return (entry, card, "\(session) on \(link.name)")
        }
    }
}

/// One panel item's line: its symbol, "{agent} needs approval" / "{agent} is waiting for input", "{session} on
/// {host}", the unread dot and Show (selects the session).
struct PanelItemHeader: View {
    let title: String
    let detail: String
    let kind: AttentionModel.Item.Kind
    let unread: Bool
    let show: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: kind == .waitingForInput ? "questionmark.bubble.fill" : "hand.raised.fill")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(SessionStatus.Tone.approval.color)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            if unread {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(SessionStatus.Tone.approval.color)
                    .padding(.top, 5)
                    .accessibilityLabel("Unread")
            }
            if let show {
                Button("Show", action: show)
                    .controlSize(.small)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
