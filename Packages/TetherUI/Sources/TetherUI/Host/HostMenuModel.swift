import Foundation
import Observation
import TetherClient
import TetherCore

/// The menu bar glyph variants of DESIGN.md (`menu-bar-glyph`).
public enum MenuBarGlyphVariant: Sendable, Equatable {
    case normal
    /// Orange dot: an Approval is pending.
    case attention
    /// Slashed: the host daemon is not running.
    case notRunning
}

/// What the app does after connecting when its build differs from the daemon's (AD-4).
public enum HostUpdateDecision: Sendable, Equatable {
    /// Same build: nothing to do.
    case upToDate
    /// No session runs: re-register the agent (unregister → register) without asking.
    case reregisterSilently
    /// Sessions run: keep the old daemon (TSP version negotiation) and offer "Restart host: N sessions will end".
    case offerRestart(runningSessions: Int)

    public static func decide(hostVersion: String, appVersion: String, runningSessions: Int) -> HostUpdateDecision {
        guard hostVersion != appVersion else { return .upToDate }
        return runningSessions == 0 ? .reregisterSilently : .offerRestart(runningSessions: runningSessions)
    }

    /// The menu row of `.offerRestart`.
    public var restartTitle: String? {
        guard case .offerRestart(let count) = self else { return nil }
        return "Restart host: \(HostMenuModel.sessionCount(count)) will end"
    }
}

/// The host as the menu bar extra sees it.
public enum HostState: Sendable, Equatable {
    case connecting
    case running(hostID: String, hostVersion: String)
    /// Not reachable; `reason` is launchd's or the Login Items state when one is known.
    case notRunning(reason: String?)
}

/// The menu bar extra (story 1.6) and the Mac cockpit (epic-multi-agent-cockpit story 1): host line, the sessions
/// with their display status sorted by attention, the "Finished" section. Fed by `HostConnection` events; the host
/// owns the sessions (AD-3), this model only keeps what the client observed (last activity, dismissed rows).
@MainActor @Observable
public final class HostMenuModel {
    /// Most sessions listed in the menu; the cockpit shows the rest.
    public static let menuLimit = 8
    public static let notRunningTitle = "The Tether host isn't running."

    public private(set) var state: HostState = .connecting
    /// Every session the host reported, sorted by attention (`CockpitLists`), Finished ones included.
    public private(set) var sessions: [SessionInfo] = []
    /// `nil` until `host.device_list` answers.
    public var pairedDeviceCount: Int?
    /// `Welcome.host_name`, when the host sent one.
    public private(set) var hostName: String?
    /// When this client last saw each session change status, or the host's time of its last agent event; seeded with
    /// `created_at`. Kept across reconnects for sessions the host still lists.
    public private(set) var activity: [WireID: Date] = [:]
    /// Finished sessions the owner dismissed (this app run only).
    public private(set) var dismissed: Set<WireID> = []
    /// Called when a session moves into Needs approval, Waiting for input or Error, with the text to announce.
    @ObservationIgnored public var announce: (@MainActor (String) -> Void)?
    @ObservationIgnored private let now: @MainActor () -> Date

    public init(now: @escaping @MainActor () -> Date = { Date() }) {
        self.now = now
    }

    // MARK: - Derived

    /// Whether an Approval is pending on the host (the Mac's inbox); the glyph's orange dot shows while it is.
    @ObservationIgnored public var approvalsPending: (@MainActor () -> Bool)?

    public var glyph: MenuBarGlyphVariant {
        guard case .running = state else { return .notRunning }
        if approvalsPending?() == true { return .attention }
        return sessions.contains { SessionStatus.of($0) == .needsApproval } ? .attention : .normal
    }

    /// The cockpit's Sessions and Finished sections at `now`.
    public func lists(at date: Date) -> CockpitLists {
        CockpitLists.arrange(sessions, activity: activity, dismissed: dismissed, now: date)
    }

    public func lastActivity(of session: SessionInfo) -> Date {
        activity[session.sessionID] ?? Date(timeIntervalSince1970: Double(session.createdAt) / 1000)
    }

    /// Removes a Finished session from the cockpit and the menu.
    public func dismiss(_ id: WireID) {
        dismissed.insert(id)
    }

    public var hostLine: String {
        switch state {
        case .connecting: return "Connecting to the host…"
        case .notRunning: return Self.notRunningTitle
        case .running:
            guard let count = pairedDeviceCount else { return "Host running" }
            return "Host running · \(count) paired \(count == 1 ? "device" : "devices")"
        }
    }

    public var notRunningReason: String? {
        if case .notRunning(let reason) = state { return reason }
        return nil
    }

    /// The menu's sessions: the cockpit's order (Sessions, then Finished), at most `menuLimit`.
    public var menuSessions: [SessionInfo] { Array(lists(at: now()).all.prefix(Self.menuLimit)) }
    /// Listed sessions beyond the menu's limit ("Show all in Cockpit").
    public var hiddenSessionCount: Int { max(lists(at: now()).all.count - Self.menuLimit, 0) }
    /// Sessions whose PTY is alive.
    public var runningSessionCount: Int { sessions.count { $0.state != .exited } }

    /// Quit Host's confirmation, or `nil` when no session would end (quit at once).
    public var quitConfirmation: String? {
        let count = runningSessionCount
        guard count > 0 else { return nil }
        return "\(Self.sessionCount(count)) will end."
    }

    public func updateDecision(appVersion: String) -> HostUpdateDecision {
        guard case .running(_, let hostVersion) = state else { return .upToDate }
        return .decide(hostVersion: hostVersion, appVersion: appVersion, runningSessions: runningSessionCount)
    }

    nonisolated static func sessionCount(_ count: Int) -> String {
        count == 1 ? "1 session" : "\(count) sessions"
    }

    // MARK: - Input

    public func hostUnavailable(reason: String?) {
        state = .notRunning(reason: reason)
        sessions = []
        pairedDeviceCount = nil
    }

    public func receive(_ event: ClientEvent) {
        switch event {
        case .welcome(let welcome):
            state = .running(hostID: welcome.hostID, hostVersion: welcome.hostVersion)
            if let name = welcome.hostName { hostName = name }
            replace(welcome.sessions)
        case .sessionList(let list):
            replace(list)
        case .sessionCreated(let created):
            upsert(created.session)
        case .sessionUpdate(let update):
            apply(update)
        case .event(let event):
            noteEvent(event)
        case .disconnected:
            if case .running = state { state = .connecting }
        default:
            break
        }
    }

    private func replace(_ list: [SessionInfo]) {
        let ids = Set(list.map(\.sessionID))
        activity = activity.filter { ids.contains($0.key) }
        dismissed = dismissed.intersection(ids)
        sessions = attentionOrdered(list)
    }

    private func upsert(_ session: SessionInfo) {
        sessions.removeAll { $0.sessionID == session.sessionID }
        activity[session.sessionID] = now()
        sessions = attentionOrdered(sessions + [session])
    }

    private func apply(_ update: SessionUpdate) {
        if update.removed == true {
            sessions.removeAll { $0.sessionID == update.sessionID }
            activity[update.sessionID] = nil
            dismissed.remove(update.sessionID)
            return
        }
        guard let index = sessions.firstIndex(where: { $0.sessionID == update.sessionID }) else { return }
        let old = sessions[index]
        let new = old.applying(update)
        let oldStatus = SessionStatus.of(old), newStatus = SessionStatus.of(new)
        if oldStatus != newStatus || old.state != new.state {
            activity[update.sessionID] = now()
            if let text = SessionRowText.announcement(from: oldStatus, to: newStatus, session: new) {
                announce?(text)
            }
        }
        sessions[index] = new
        sessions = attentionOrdered(sessions)
    }

    /// An agent event is activity at the host's time (both apps then order a group the same way).
    private func noteEvent(_ event: EventMessage) {
        guard let id = event.sessionID, let session = sessions.first(where: { $0.sessionID == id }) else { return }
        let at = Date(timeIntervalSince1970: Double(event.at) / 1000)
        if at > lastActivity(of: session) {
            activity[id] = at
            sessions = attentionOrdered(sessions)
        }
    }

    private func attentionOrdered(_ list: [SessionInfo]) -> [SessionInfo] {
        CockpitLists.arrange(list, activity: activity, now: .distantPast).all
    }

    /// Live first, newest first: the iOS session list's order until its cockpit (epic-multi-agent-cockpit story 3)
    /// moves it to `CockpitLists`.
    static func ordered(_ list: [SessionInfo]) -> [SessionInfo] {
        list.sorted { lhs, rhs in
            let lhsLive = lhs.state != .exited
            let rhsLive = rhs.state != .exited
            if lhsLive != rhsLive { return lhsLive }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.sessionID.string < rhs.sessionID.string
        }
    }
}

/// The New Session sheet's command presets (EXPERIENCE.md#mac).
public enum SessionPreset: String, CaseIterable, Sendable, Identifiable {
    case claudeCode, codex, openCode, shell, custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .openCode: "OpenCode"
        case .shell: "Shell"
        case .custom: "Custom command"
        }
    }

    /// `SessionCreate.argv` (the host runs it through the login shell); `nil` for an empty custom command.
    public func argv(customCommand: String = "") -> [String]? {
        switch self {
        case .claudeCode: return ["claude"]
        case .codex: return ["codex"]
        case .openCode: return ["opencode"]
        case .shell: return []
        case .custom:
            let command = customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            return command.isEmpty ? nil : ["/bin/sh", "-c", command]
        }
    }

    /// The listed name until the program sets a title.
    public func sessionName(customCommand: String = "") -> String {
        guard self == .custom else { return title }
        let command = customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(command.prefix(40))
    }
}
