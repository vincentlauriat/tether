import Foundation
import TetherClient
import TetherCore

/// Tether Remote's sidebar (epic-remote-mac-client story 1), cmux-style: each paired host is a group header with a
/// connection dot, its sessions are the tabs under it, in the attention order the link keeps. Built from the same
/// `PairedHostsModel` rows and `RemoteHostLink`s the iPhone/iPad cockpit reads, so `swift test` covers the mapping.
@MainActor
public enum HostSidebar {
    /// The host's connection, as the dot beside its name shows it. Always paired with a label (DESIGN.md: never
    /// colour alone).
    public enum Dot: Equatable, Sendable {
        case connected
        case connecting
        case offline
        case revoked

        public var label: String {
            switch self {
            case .connected: "Connected"
            case .connecting: "Connecting"
            case .offline: "Offline"
            case .revoked: "Removed this device"
            }
        }
    }

    /// One session under its host.
    public struct Tab: Equatable, Identifiable {
        public var route: SessionRoute
        /// The session's name, else agent and project (`rowTitle`).
        public var title: String
        /// The session's working directory on the host.
        public var folder: String?
        /// The display status (symbol, label and colour of the status vocabulary).
        public var status: SessionStatus
        /// The latest agent event, as one line (`AgentEventLine`); `nil` until the session has one.
        public var eventLine: String?
        public var id: SessionRoute { route }
    }

    /// One paired host and its sessions.
    public struct Group: Equatable, Identifiable {
        public var hostID: String
        public var name: String
        public var dot: Dot
        public var tabs: [Tab]
        public var id: String { hostID }
    }

    /// The dot of a host: connected only once its link is live (a dial can succeed before the `Welcome` lands).
    public static func dot(_ status: HostStatus, isLive: Bool) -> Dot {
        switch status {
        case .connected: isLive ? .connected : .connecting
        case .connecting: .connecting
        case .offline: .offline
        case .revoked: .revoked
        }
    }

    /// The groups in pairing order (the order of `rows`); a host without a link yet has no tabs. Tabs keep the link's
    /// attention order.
    public static func groups(rows: [PairedHostsModel.Row], links: [String: RemoteHostLink]) -> [Group] {
        rows.map { row in
            let link = links[row.id]
            let tabs = (link?.sessions ?? []).map { session in
                Tab(route: SessionRoute(hostID: row.id, session: session), title: title(of: session),
                    folder: session.cwd, status: SessionStatus.of(session),
                    eventLine: link?.lastEvent(of: session.sessionID).flatMap(AgentEventLine.text))
            }
            return Group(hostID: row.id, name: link?.name ?? row.host.name,
                         dot: dot(row.status, isLive: link?.isLive == true), tabs: tabs)
        }
    }

    /// A named session shows its name (`displayTitle`); an unnamed one shows agent and project (`rowTitle`).
    public static func title(of session: SessionInfo) -> String {
        session.name == nil ? session.rowTitle : session.displayTitle
    }
}

extension PairedHostsModel {
    /// A pairing just stored a host ("Continue"): every host is dialled once and adopted, then, in the foreground,
    /// each one's reconnect loop runs so a later loss resumes at once.
    public func hostPaired() async {
        await connectAll()
        if isForeground { enterForeground() }
    }

    /// Launch: each host's last session list from the cache at `url`, shown greyed and dated until its `Welcome`.
    public func seedSessions(from url: URL) {
        let cache = HostSessionCache.load(from: url)
        for (hostID, entry) in cache.hosts {
            link(hostID)?.seed(sessions: entry.sessions, seenAt: entry.seenDate)
        }
    }

    /// Every host's last sessions and when they were true, for the next launch; hosts no longer paired are dropped.
    public func saveSessionCache(to url: URL) throws {
        var cache = HostSessionCache.load(from: url)
        for (hostID, link) in links {
            if let snapshot = link.cacheSnapshot {
                cache.record(hostID, sessions: snapshot.sessions, seenAt: snapshot.seenAt)
            }
        }
        cache.retain(Set(rows.map(\.id)))
        try cache.save(to: url)
    }
}
