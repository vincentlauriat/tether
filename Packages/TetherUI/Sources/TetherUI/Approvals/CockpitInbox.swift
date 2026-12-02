import Foundation
import TetherCore

/// The iOS Inbox across every paired host (epic-multi-agent-cockpit story 3; EXPERIENCE.md, Inbox): pending approvals
/// first, oldest first, then the last 24 h of answered, expired and cancelled ones, newest first, greyed, with who
/// answered where. The badge counts pending approvals only.
@MainActor
public struct CockpitInbox {
    /// A pending approval and the host it came from.
    public struct Pending: Identifiable {
        public let hostID: String
        public let card: ApprovalCardModel
        public var id: WireID { card.id }
    }

    /// A history row: the record the host's events tell, with the names to show.
    public struct History: Identifiable, Equatable {
        public let hostID: String
        public let hostName: String
        public let record: ApprovalRecord
        /// The session's name when this device still knows it.
        public let sessionName: String?
        public var id: WireID { record.requestID }
    }

    public let pending: [Pending]
    public let history: [History]

    /// The tab and sidebar badge.
    public var badge: Int { pending.count }

    /// The oldest pending approval (⌘⇧A).
    public var oldest: Pending? { pending.first }

    public func pending(_ requestID: WireID) -> Pending? {
        pending.first { $0.id == requestID }
    }

    /// - Parameter links: the paired hosts' links, in the sidebar's host order.
    public init(links: [RemoteHostLink], now: Date) {
        pending = links.flatMap { link in link.inbox.pending.map { Pending(hostID: link.hostID, card: $0) } }
            .sorted { lhs, rhs in
                let l = lhs.card.card.request.createdAt, r = rhs.card.card.request.createdAt
                return l != r ? l < r : lhs.id.string < rhs.id.string
            }
        history = links.flatMap { link in
            link.inbox.history(now: now).map { record in
                let name = record.sessionID.flatMap { link.session($0)?.displayTitle }
                    ?? link.inbox.card(record.requestID)?.card.request.sessionName
                return History(hostID: link.hostID, hostName: link.name, record: record, sessionName: name)
            }
        }
        .sorted { lhs, rhs in
            let l = lhs.record.lastChange, r = rhs.record.lastChange
            return l != r ? l > r : lhs.id.string > rhs.id.string
        }
    }
}

extension PairedHostsModel {
    /// The Inbox at `now`, across the hosts in their listed order.
    public func inbox(now: Date) -> CockpitInbox {
        CockpitInbox(links: rows.compactMap { links[$0.id] }, now: now)
    }
}
