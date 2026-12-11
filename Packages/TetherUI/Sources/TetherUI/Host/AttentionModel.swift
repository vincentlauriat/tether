import Foundation
import Observation
import TetherClient
import TetherCore

/// What needs the owner across every paired host, and what he has already looked at (epic-remote-mac-client
/// story 2): Tether Remote's tab marks, the ring on the shown pane, the notification panel, ⌘⇧U and the local
/// notifications all read it.
///
/// Attention is derived from the links' **current** state, never from replayed `Event`s:
/// - one item per open approval card (key: the `request_id`; date: when the host raised it);
/// - one item per session in Waiting for input, or in Needs approval with no card to answer (the agent's own prompt
///   on the host). Its key is the session plus the start of that episode (the session's last activity when this
///   model first saw it in that status), so a session that leaves and waits again is unread again.
///
/// Reading is focus: the app calls `markRead(hostID:sessionID:)` when the owner selects the session or works in its
/// pane. Answering an approval removes its item (the card is no longer open).
@MainActor @Observable
public final class AttentionModel {
    public struct Item: Identifiable, Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// An open approval card (`requestID`).
            case approval
            /// The session waits for an answer to a question.
            case waitingForInput
            /// The session is in Needs approval with no card here: its agent's prompt is showing on the host.
            case needsApproval
        }

        public let key: String
        public let kind: Kind
        public let hostID: String
        public let hostName: String
        public let sessionID: WireID
        /// The session's current record, while the host lists it.
        public let session: SessionInfo?
        /// The tab's title (`HostSidebar.title(of:)`), else the name the approval carried.
        public let sessionTitle: String
        /// `{agent}`.
        public let agentName: String
        /// The card, for `.approval`.
        public let requestID: WireID?
        public let date: Date

        public var id: String { key }

        /// The session to select, while the host lists it.
        public var route: SessionRoute? {
            session.map { SessionRoute(hostID: hostID, session: $0) }
        }

        /// "{agent} needs approval", "{agent} is waiting for input" (the panel row and the notification title).
        public var title: String {
            kind == .waitingForInput ? "\(agentName) is waiting for input" : "\(agentName) needs approval"
        }

        /// "{session} on {host}". Never the approval's summary or the tool's input.
        public var detail: String { "\(sessionTitle) on \(hostName)" }
    }

    /// An approval that left pending while this model watched it: the panel's Answered section keeps its card
    /// (`inbox.card(requestID)`) until Clear.
    public struct Answered: Identifiable, Equatable, Sendable {
        public let hostID: String
        public let requestID: WireID
        public let sessionID: WireID
        /// When this model saw it leave pending.
        public let date: Date
        public var id: String { "\(hostID)|\(requestID.string)" }
    }

    /// Everything that needs the owner now, newest first.
    public private(set) var items: [Item] = []
    /// Answered approvals, the most recently answered first.
    public private(set) var answered: [Answered] = []
    private var read: Set<String> = []
    @ObservationIgnored private var seen: Set<String> = []

    /// A session in Needs approval or Waiting for input, from the first update that saw it there.
    private struct Episode {
        var status: SessionStatus
        /// The session's last activity when first seen: the date and the key of its item.
        var start: Date
        /// When this model first saw it (local time, compared with `resolvedSeenAt`).
        var seenAt: Date
        var key: String
        /// Its no-card Needs approval item was shown: a card arriving later in the episode is the same request.
        var hadNeedsApprovalItem = false
    }

    @ObservationIgnored private var episodes: [String: Episode] = [:]
    /// Approvals pending at the last update, by `"{host}|{request}"`.
    @ObservationIgnored private var lastPending: [String: (hostID: String, requestID: WireID, sessionID: WireID)] = [:]
    /// When this model first saw each card no longer open.
    @ObservationIgnored private var resolvedSeenAt: [WireID: Date] = [:]
    /// Hosts seen live during this model's life: only their sessions are current state (a host's sessions seeded from
    /// the launch cache are not, until its `Welcome`). A host that drops afterwards keeps its items.
    @ObservationIgnored private var liveHosts: Set<String> = []

    public init() {}

    // MARK: - Reading

    public var unreadCount: Int { items.count { !read.contains($0.key) } }

    /// The newest unread item that has a session to select (⌘⇧U).
    public var mostRecentUnread: Item? { items.first { !read.contains($0.key) && $0.route != nil } }

    /// Open approvals across every host: the toolbar bell's count (EXPERIENCE.md: badges count pending approvals
    /// only).
    public var pendingApprovalCount: Int { items.count { $0.kind == .approval } }

    public func isUnread(_ item: Item) -> Bool { !read.contains(item.key) }

    /// The session has an unread item: its tab is marked and, when shown, its pane ringed.
    public func isUnread(_ route: SessionRoute) -> Bool {
        isUnread(hostID: route.hostID, sessionID: route.session.sessionID)
    }

    public func isUnread(hostID: String, sessionID: WireID) -> Bool {
        items.contains { $0.hostID == hostID && $0.sessionID == sessionID && !read.contains($0.key) }
    }

    // MARK: - Changes

    /// The owner focused the session: its items are read (and stay read until it needs him again).
    public func markRead(hostID: String, sessionID: WireID) {
        for item in items where item.hostID == hostID && item.sessionID == sessionID {
            read.insert(item.key)
        }
        if let episode = episodes[Self.sessionKey(hostID, sessionID)] { read.insert(episode.key) }
    }

    /// Clear in the panel's Answered section.
    public func clearAnswered() {
        answered = []
    }

    /// Recomputes the items from the links (in sidebar order) at `now`; returns the items seen for the first time
    /// that are unread (one local notification each). A reconnect that brings back what was already known returns
    /// nothing and keeps the read state.
    @discardableResult
    public func update(links: [RemoteHostLink], now: Date) -> [Item] {
        var next: [Item] = []
        var liveEpisodes: Set<String> = []
        var pendingNow: [String: (hostID: String, requestID: WireID, sessionID: WireID)] = [:]
        var inherited: [String: String] = [:]  // card key -> the episode key it continues

        for link in links {
            if link.isLive { liveHosts.insert(link.hostID) }
            let pending = link.inbox.pending
            for card in link.inbox.cards where !card.card.isOpen && resolvedSeenAt[card.id] == nil {
                resolvedSeenAt[card.id] = now
            }
            // Sessions that need the owner: track their episode.
            for session in liveHosts.contains(link.hostID) ? link.sessions : [] {
                let status = SessionStatus.of(session)
                let sessionKey = Self.sessionKey(link.hostID, session.sessionID)
                guard status.needsYou else { continue }
                liveEpisodes.insert(sessionKey)
                if episodes[sessionKey]?.status != status {
                    let start = link.lastActivity(of: session)
                    episodes[sessionKey] = Episode(status: status, start: start, seenAt: now,
                                                   key: Self.episodeKey(link.hostID, session.sessionID, status, start))
                }
                guard let episode = episodes[sessionKey] else { continue }
                let hasOpenCard = pending.contains { $0.card.request.sessionID == session.sessionID }
                if status == .needsApproval {
                    if hasOpenCard || answeredHere(link, session.sessionID, since: episode.seenAt) { continue }
                    episodes[sessionKey]?.hadNeedsApprovalItem = true
                }
                next.append(Item(key: episode.key, kind: status == .needsApproval ? .needsApproval : .waitingForInput,
                                 hostID: link.hostID, hostName: link.name, sessionID: session.sessionID,
                                 session: session, sessionTitle: HostSidebar.title(of: session),
                                 agentName: session.agentName, requestID: nil, date: episode.start))
            }
            for card in pending {
                let request = card.card.request
                let session = link.session(request.sessionID)
                let key = Self.approvalKey(link.hostID, request.requestID)
                pendingNow[key] = (link.hostID, request.requestID, request.sessionID)
                if let episode = episodes[Self.sessionKey(link.hostID, request.sessionID)],
                   episode.hadNeedsApprovalItem {
                    inherited[key] = episode.key
                }
                next.append(Item(key: key, kind: .approval, hostID: link.hostID, hostName: link.name,
                                 sessionID: request.sessionID, session: session,
                                 sessionTitle: session.map(HostSidebar.title(of:)) ?? request.sessionName ?? "a session",
                                 agentName: session?.agentName ?? card.card.agentName, requestID: request.requestID,
                                 date: Date(timeIntervalSince1970: TimeInterval(request.createdAt) / 1000)))
            }
        }
        episodes = episodes.filter { liveEpisodes.contains($0.key) }

        // A card for a request whose Needs approval was already shown continues that item: no second notification,
        // and the owner's read carries over.
        for (cardKey, episodeKey) in inherited where !seen.contains(cardKey) && seen.contains(episodeKey) {
            seen.insert(cardKey)
            if read.contains(episodeKey) { read.insert(cardKey) }
        }

        // Approvals that left pending while watched: the Answered section.
        for (key, entry) in lastPending where pendingNow[key] == nil {
            guard let link = links.first(where: { $0.hostID == entry.hostID }),
                  let card = link.inbox.card(entry.requestID), !card.card.isOpen,
                  !answered.contains(where: { $0.hostID == entry.hostID && $0.requestID == entry.requestID })
            else { continue }
            answered.insert(Answered(hostID: entry.hostID, requestID: entry.requestID, sessionID: entry.sessionID,
                                     date: now), at: 0)
        }
        lastPending = pendingNow
        let liveCards = Set(links.flatMap { $0.inbox.cards.map(\.id) })
        resolvedSeenAt = resolvedSeenAt.filter { liveCards.contains($0.key) }

        next.sort { $0.date != $1.date ? $0.date > $1.date : $0.key < $1.key }
        let fresh = next.filter { !seen.contains($0.key) && !read.contains($0.key) }
        let relevant = Set(next.map(\.key)).union(episodes.values.map(\.key))
        seen = seen.union(next.map(\.key)).intersection(relevant)
        read = read.intersection(relevant)
        if items != next { items = next }
        return fresh
    }

    /// A card of the session was approved or denied (here or elsewhere) since the episode began: the session's Needs
    /// approval is that request on its way out (the host's `SessionUpdate{working}` follows), not a new prompt.
    /// Expired or cancelled cards do not count: the agent's own prompt is then showing on the host.
    private func answeredHere(_ link: RemoteHostLink, _ sessionID: WireID, since start: Date) -> Bool {
        link.inbox.cards.contains { card in
            guard card.card.request.sessionID == sessionID,
                  case .resolved(let outcome, _, _, _) = card.card.phase,
                  outcome == .approved || outcome == .denied,
                  let seenAt = resolvedSeenAt[card.id] else { return false }
            return seenAt >= start
        }
    }

    private static func sessionKey(_ hostID: String, _ sessionID: WireID) -> String {
        "\(hostID)|\(sessionID.string)"
    }

    private static func episodeKey(_ hostID: String, _ sessionID: WireID, _ status: SessionStatus,
                                   _ start: Date) -> String {
        let millis = Int64((start.timeIntervalSince1970 * 1000).rounded())
        return "session|\(hostID)|\(sessionID.string)|\(status == .needsApproval ? "approval" : "input")|\(millis)"
    }

    private static func approvalKey(_ hostID: String, _ requestID: WireID) -> String {
        "approval|\(hostID)|\(requestID.string)"
    }
}
