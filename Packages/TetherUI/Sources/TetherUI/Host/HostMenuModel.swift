import Foundation
import Observation
import TetherClient
import TetherCore

/// The status badge of one session in the menu bar extra (EXPERIENCE.md, status vocabulary).
///
/// Minimal mapping for story 1.6: session states plus the agent states E03 story 1 already reports. The shared
/// display-status mapping and attention sort belong to epic-multi-agent-cockpit story 1, which replaces this.
public struct SessionBadge: Sendable, Equatable {
    public enum Tone: Sendable, Equatable {
        case approval, error, running, idle, done
    }

    public var label: String
    /// SF Symbol name.
    public var symbol: String
    public var tone: Tone

    public static let needsApproval = SessionBadge(label: "Needs approval", symbol: "hand.raised.fill", tone: .approval)
    public static let waitingForInput = SessionBadge(label: "Waiting for input", symbol: "questionmark.bubble.fill",
                                                     tone: .approval)
    public static let error = SessionBadge(label: "Error", symbol: "exclamationmark.triangle.fill", tone: .error)
    public static let running = SessionBadge(label: "Running", symbol: "waveform", tone: .running)
    public static let idle = SessionBadge(label: "Idle", symbol: "pause.circle", tone: .idle)
    public static let done = SessionBadge(label: "Done", symbol: "checkmark.circle.fill", tone: .done)
    public static let shell = SessionBadge(label: "Shell", symbol: "terminal", tone: .idle)

    public static func of(_ session: SessionInfo) -> SessionBadge {
        if session.state == .exited {
            return session.exitCode == 0 ? .done : .error
        }
        if session.hookSilent == true { return .error }
        switch session.agentState {
        case .working?: return .running
        case .waitingForApproval?: return .needsApproval
        case .waitingForInput?: return .waitingForInput
        case .idle?: return .idle
        case .done?: return .done
        default: return .shell
        }
    }
}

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

/// The menu bar extra (story 1.6, EXPERIENCE.md#mac): host line, up to 8 sessions with their badges, then New
/// Session, Open Cockpit and Quit Host. Fed by `HostConnection` events; holds no session state of its own (AD-3).
@MainActor @Observable
public final class HostMenuModel {
    /// Most sessions listed in the menu; the cockpit shows the rest.
    public static let menuLimit = 8
    public static let notRunningTitle = "The Tether host isn't running."

    public private(set) var state: HostState = .connecting
    /// Every session the host reported, live ones first, newest first.
    public private(set) var sessions: [SessionInfo] = []
    /// `nil` until `host.device_list` answers.
    public var pairedDeviceCount: Int?

    public init() {}

    // MARK: - Derived

    public var glyph: MenuBarGlyphVariant {
        guard case .running = state else { return .notRunning }
        return sessions.contains { $0.state != .exited && $0.agentState == .waitingForApproval } ? .attention : .normal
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

    public var menuSessions: [SessionInfo] { Array(sessions.prefix(Self.menuLimit)) }
    public var hiddenSessionCount: Int { max(sessions.count - Self.menuLimit, 0) }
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
            replace(welcome.sessions)
        case .sessionList(let list):
            replace(list)
        case .sessionCreated(let created):
            upsert(created.session)
        case .sessionUpdate(let update):
            apply(update)
        case .disconnected:
            if case .running = state { state = .connecting }
        default:
            break
        }
    }

    private func replace(_ list: [SessionInfo]) {
        sessions = Self.ordered(list)
    }

    private func upsert(_ session: SessionInfo) {
        sessions.removeAll { $0.sessionID == session.sessionID }
        sessions = Self.ordered(sessions + [session])
    }

    private func apply(_ update: SessionUpdate) {
        if update.removed == true {
            sessions.removeAll { $0.sessionID == update.sessionID }
            return
        }
        guard let index = sessions.firstIndex(where: { $0.sessionID == update.sessionID }) else { return }
        var session = sessions[index]
        if let state = update.state { session.state = state }
        if let name = update.name { session.name = name }
        if let cwd = update.cwd { session.cwd = cwd }
        if let kind = update.agentKind { session.agentKind = kind }
        if let agentState = update.agentState { session.agentState = agentState }
        if let exitReason = update.exitReason { session.exitReason = exitReason }
        if let exitCode = update.exitCode { session.exitCode = exitCode }
        if let hookSilent = update.hookSilent { session.hookSilent = hookSilent }
        sessions[index] = session
        sessions = Self.ordered(sessions)
    }

    private static func ordered(_ list: [SessionInfo]) -> [SessionInfo] {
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
