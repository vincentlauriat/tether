import TetherCore

/// A session a client shell can select or push: its host and id, plus the record the row showed. Two routes are the
/// same when they name the same session on the same host, whatever the record (a refreshed status keeps the
/// selection). The iPhone/iPad stack and Tether Remote's sidebar select by it.
public struct SessionRoute: Hashable, Sendable {
    public let hostID: String
    public let session: SessionInfo

    public init(hostID: String, session: SessionInfo) {
        self.hostID = hostID
        self.session = session
    }

    public static func == (lhs: SessionRoute, rhs: SessionRoute) -> Bool {
        lhs.hostID == rhs.hostID && lhs.session.sessionID == rhs.session.sessionID
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(hostID)
        hasher.combine(session.sessionID.string)
    }
}
