import SwiftUI
import TetherClient
import TetherCore
import TetherUI
import UIKit

/// One Approval of one host: what the Inbox stack pushes and the Review sheet shows.
struct ApprovalRoute: Hashable, Identifiable {
    let hostID: String
    let requestID: WireID

    var id: String { "\(hostID)/\(requestID.string)" }

    static func == (lhs: ApprovalRoute, rhs: ApprovalRoute) -> Bool {
        lhs.hostID == rhs.hostID && lhs.requestID == rhs.requestID
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(hostID)
        hasher.combine(requestID.string)
    }
}

// MARK: - Session row

/// A cockpit row (DESIGN.md `session-row`, EXPERIENCE.md component patterns): status badge, agent + project, cwd tail
/// and host, elapsed time; rows that need the owner get the orange leading rule, and a Review button when the host has
/// a pending Approval for that session. One VoiceOver element with the custom actions Open, Review approval and Copy
/// last output. At accessibility sizes the badge sits above the title. Greyed while its host is not live.
struct CockpitSessionRow: View {
    let session: SessionInfo
    let hostName: String
    let elapsed: String
    /// The host is not live: the last known status, greyed.
    let stale: Bool
    /// Opens the session's approval card (nil: no pending Approval, no Review button).
    let review: (() -> Void)?
    let open: () -> Void
    /// Copy last output (nil when this device holds no terminal for the session).
    let copyLastOutput: (() -> Void)?
    /// The split view's sidebar (iPad, iPhone Duo inner display): too narrow for one line, so the title and the status
    /// get the full width and wrap, and the time and Review go underneath; the host is the section header already.
    var sidebar = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let status = SessionStatus.of(session)
        Group {
            if sidebar, !typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 8) {
                    rule(status)
                    StatusBadge(status: status, showsLabel: false)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(session.rowTitle).font(.headline).lineLimit(2)
                        Text([status.label, session.cwdBasename].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        HStack(spacing: 8) {
                            Text(elapsed).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            reviewButton
                        }
                    }
                }
                .padding(.vertical, 2)
            } else if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    StatusBadge(status: status)
                    titles(status)
                    Text(elapsed).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    reviewButton
                }
                .padding(.leading, 8)
                .overlay(alignment: .leading) { rule(status) }
            } else {
                HStack(spacing: 10) {
                    rule(status)
                    StatusBadge(status: status, showsLabel: false)
                    titles(status)
                    Spacer(minLength: 4)
                    Text(elapsed).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    reviewButton
                }
            }
        }
        .frame(minHeight: 44)
        .opacity(stale ? 0.5 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SessionRowText.accessibilityLabel(session, host: hostName, elapsed: elapsed))
        .accessibilityAction(named: "Open", open)
        .modifier(OptionalAction(name: "Review approval", action: review))
        .modifier(OptionalAction(name: "Copy last output", action: copyLastOutput))
    }

    private func titles(_ status: SessionStatus) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session.rowTitle).font(.headline).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            Text(subtitle(status)).font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1).truncationMode(.middle)
        }
    }

    /// Status label (the row shows only the symbol), cwd tail and host.
    private func subtitle(_ status: SessionStatus) -> String {
        [status.label, session.cwdBasename, hostName].compactMap { $0 }.joined(separator: " · ")
    }

    private func rule(_ status: SessionStatus) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(status.needsYou ? SessionStatus.Tone.approval.color : .clear)
            .frame(width: 4)
    }

    @ViewBuilder private var reviewButton: some View {
        if let review {
            Button("Review", action: review)
                .buttonStyle(.borderedProminent)
                .tint(SessionStatus.Tone.approval.color)
                .controlSize(.small)
        }
    }
}

/// An accessibility custom action that exists only when its action does.
private struct OptionalAction: ViewModifier {
    let name: String
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action {
            content.accessibilityAction(named: Text(name), action)
        } else {
            content
        }
    }
}

// MARK: - Inbox

/// The Inbox (EXPERIENCE.md component patterns, empty states): pending approvals first, oldest first, across every
/// host, each opening its card; then the last 24 h greyed with who answered where. "Nothing needs you." when nothing is
/// pending, above any history. Never a decision from a row.
struct InboxList: View {
    let hosts: PairedHostsModel
    /// The split view's Inbox detail opens a card through this (no path-bound stack there); `nil`: rows push.
    var open: ((ApprovalRoute) -> Void)?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let inbox = hosts.inbox(now: context.date)
            List {
                NotificationsOffRow(push: PushCoordinator.shared)
                if inbox.pending.isEmpty {
                    Section {
                        ContentUnavailableView("Nothing needs you.", systemImage: "tray")
                    }
                } else {
                    Section("Pending") {
                        ForEach(inbox.pending) { item in
                            let route = ApprovalRoute(hostID: item.hostID, requestID: item.id)
                            if let open {
                                Button { open(route) } label: { InboxPendingRow(model: item.card) }
                                    .buttonStyle(.plain)
                            } else {
                                NavigationLink(value: route) { InboxPendingRow(model: item.card) }
                            }
                        }
                    }
                }
                if !inbox.history.isEmpty {
                    Section("Last 24 hours") {
                        ForEach(inbox.history) { item in
                            InboxHistoryRow(item: item)
                        }
                    }
                }
            }
            .navigationTitle("Inbox")
            .refreshable { await hosts.connectAll() }
        }
    }
}

/// A pending approval: the orange rule, tool and summary, agent, session and host, age.
struct InboxPendingRow: View {
    let model: ApprovalCardModel

    var body: some View {
        let request = model.card.request
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(SessionStatus.Tone.approval.color).frame(width: 4)
            Image(systemName: "hand.raised.fill")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(SessionStatus.Tone.approval.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(request.tool): \(request.summary)").font(.headline).lineLimit(1)
                Text(verbatim: "\(model.card.agentName) · \(request.sessionName ?? "Session") on \(model.card.hostName)")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(Date(timeIntervalSince1970: TimeInterval(request.createdAt) / 1000), style: .relative)
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(model.card.agentName) needs approval, \(request.tool), "
                                 + "\(request.sessionName ?? "session") on \(model.card.hostName)"))
    }
}

/// An answered, expired or cancelled approval (greyed), with who answered on which device.
struct InboxHistoryRow: View {
    let item: CockpitInbox.History

    static let time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }

    var body: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 4)
            Image(systemName: symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(item.record.tool ?? "Tool") · \(item.sessionName ?? "Session") on \(item.hostName)")
                    .lineLimit(1)
                Text(item.record.statusText(time: Self.time)).font(.caption).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch item.record.outcome {
        case .approved?: "checkmark.circle"
        case .denied?: "xmark.circle"
        case .expired?: "clock"
        default: "minus.circle"
        }
    }
}

/// One approval card full-screen (the approval detail): the shared card, which stays with its result after an answer.
/// Success haptic once the host confirms the answer, warning haptic when it could not be sent.
struct ApprovalDetail: View {
    let hosts: PairedHostsModel
    let route: ApprovalRoute

    var body: some View {
        if let model = hosts.link(route.hostID)?.inbox.card(route.requestID) {
            ScrollView {
                ApprovalCardView(model: model, keyboardShortcuts: true, focusOnAppear: true)
                    .padding()
            }
            .navigationTitle("Approval")
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.success, trigger: Self.answeredHere(model.card.phase)) { was, now in !was && now }
            .sensoryFeedback(.warning, trigger: model.card.buttons.retry) { _, retry in retry }
        } else if let link = hosts.link(route.hostID), !link.isLive {
            // A tapped alert on a cold launch: the card arrives with the host's pending requests.
            ProgressView(link.connectingText)
        } else if let record = hosts.link(route.hostID)?.inbox.history(now: Date())
            .first(where: { $0.requestID == route.requestID }) {
            // Answered (or expired) while the alert waited: its result (story 4 AC6).
            ContentUnavailableView(record.statusText(time: InboxHistoryRow.time), systemImage: "checkmark.circle")
        } else {
            ContentUnavailableView("This request is no longer listed.", systemImage: "tray")
        }
    }

    /// The host confirmed this device's answer (not an answer from elsewhere, not an expiry).
    static func answeredHere(_ phase: ApprovalCard.Phase) -> Bool {
        if case .resolved(_, true, _, _) = phase { return true }
        return false
    }
}

/// The selected session's pending approval, at the top of its terminal (EXPERIENCE.md, iPad): who asks and for what,
/// with Review, which opens the full card as a sheet. No decision from the banner.
struct ApprovalBanner: View {
    let model: ApprovalCardModel
    let review: () -> Void

    var body: some View {
        let request = model.card.request
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(SessionStatus.Tone.approval.color)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(model.card.agentName) needs approval").font(.subheadline.weight(.semibold))
                Text(verbatim: "\(request.tool): \(request.summary)").font(.caption).lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button("Review", action: review)
                .buttonStyle(.borderedProminent)
                .tint(SessionStatus.Tone.approval.color)
                .controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Window activity

/// "Open in new window" (iPad context menu): the new window's scene carries the session in a user activity.
enum SessionWindowActivity {
    static let type = "fr.lauriat.tether.session"

    @MainActor static func open(_ route: SessionRoute) {
        let activity = NSUserActivity(activityType: type)
        activity.userInfo = ["host_id": route.hostID, "session_id": route.session.sessionID.string]
        activity.targetContentIdentifier = route.session.sessionID.string
        UIApplication.shared.activateSceneSession(
            for: UISceneSessionActivationRequest(role: .windowApplication, userActivity: activity), errorHandler: nil)
    }

    /// The host and session a window activity names.
    static func target(_ activity: NSUserActivity) -> (hostID: String, sessionID: WireID)? {
        guard let host = activity.userInfo?["host_id"] as? String,
              let session = (activity.userInfo?["session_id"] as? String).flatMap(WireID.init(string:)) else { return nil }
        return (host, session)
    }
}

// MARK: - Copy

/// Copy cwd and Copy last output. DEBUG e2es with `tmp/tether-copy.on` in the app container get the text in
/// `tmp/tether-copied.txt` instead of the pasteboard (a simulator's pasteboard can sync with the Mac's).
enum Copier {
    @MainActor static func copy(_ text: String) {
        #if DEBUG
        let directory = FileManager.default.temporaryDirectory
        if FileManager.default.fileExists(atPath: directory.appending(path: "tether-copy.on").path()) {
            try? Data(text.utf8).write(to: directory.appending(path: "tether-copied.txt"), options: [.atomic])
            return
        }
        #endif
        UIPasteboard.general.string = text
    }
}

/// The Inbox's first row while notifications are denied (EXPERIENCE.md#permission-states): persistent but
/// dismissible, with a link to the system settings.
struct NotificationsOffRow: View {
    let push: PushCoordinator

    var body: some View {
        if push.permission == .denied, !push.deniedRowDismissed {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "bell.slash").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(PushCoordinator.deniedText).font(.subheadline)
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                    }
                    Spacer(minLength: 0)
                    Button("Dismiss", systemImage: "xmark") { push.deniedRowDismissed = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
