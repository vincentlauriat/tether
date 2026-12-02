import Foundation
import TetherCore

extension SessionInfo {
    /// The record after `update` (TSP `SessionUpdate`: only the fields it carries change). The one merge every client
    /// list and terminal uses; `removed` is the caller's business.
    public func applying(_ update: SessionUpdate) -> SessionInfo {
        var session = self
        if let state = update.state { session.state = state }
        if let name = update.name { session.name = name }
        if let cwd = update.cwd { session.cwd = cwd }
        if let kind = update.agentKind { session.agentKind = kind }
        if let agentState = update.agentState { session.agentState = agentState }
        if let cols = update.cols { session.cols = cols }
        if let rows = update.rows { session.rows = rows }
        if let owner = update.sizeOwner { session.sizeOwner = owner }
        if let exitReason = update.exitReason { session.exitReason = exitReason }
        if let exitCode = update.exitCode { session.exitCode = exitCode }
        if let hookSilent = update.hookSilent { session.hookSilent = hookSilent }
        return session
    }

    /// The row title: the session's name, else its working directory's last component.
    public var displayTitle: String {
        name ?? cwd.map { ($0 as NSString).lastPathComponent } ?? "Session"
    }

    /// The working directory's last component ("~" for the home folder is the host's business).
    public var cwdBasename: String? {
        cwd.map { ($0 as NSString).lastPathComponent }
    }
}
