import Foundation
import TetherCore

/// The one display status of a session (EXPERIENCE.md#agent-and-session-status-vocabulary), mapped only from host
/// fields of `SessionInfo`, never from terminal bytes (AD-12). Both apps use `SessionStatus.of(_:)`.
public enum SessionStatus: Sendable, Hashable, CaseIterable {
    case needsApproval, waitingForInput, error, running, idle, done, shell, starting

    /// A colour token of DESIGN.md: the light value and its `-dark` pair, as 0xRRGGBB.
    public struct ColorToken: Sendable, Hashable {
        public var name: String
        public var light: UInt32
        public var dark: UInt32
    }

    public enum Tone: Sendable, Hashable {
        case approval, error, running, idle, done

        /// `status-*` in DESIGN.md `colors`.
        public var token: ColorToken {
            switch self {
            case .running: ColorToken(name: "status-running", light: 0x1F7A35, dark: 0x30D158)
            case .approval: ColorToken(name: "status-approval", light: 0xB33A00, dark: 0xFF9F0A)
            case .idle: ColorToken(name: "status-idle", light: 0x5C6066, dark: 0x98989F)
            case .done: ColorToken(name: "status-done", light: 0x0060C7, dark: 0x409CFF)
            case .error: ColorToken(name: "status-error", light: 0xC4161C, dark: 0xFF6961)
            }
        }
    }

    /// The host's session state while the PTY is being set up (open wire value; current hosts go straight to
    /// `running`).
    public static let startingState = SessionStateName(rawValue: "starting")

    public static func of(_ session: SessionInfo) -> SessionStatus {
        if session.state == .exited {
            return session.exitCode == 0 ? .done : .error
        }
        if session.state == startingState { return .starting }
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

    public var label: String {
        switch self {
        case .needsApproval: "Needs approval"
        case .waitingForInput: "Waiting for input"
        case .error: "Error"
        case .running: "Running"
        case .idle: "Idle"
        case .done: "Done"
        case .shell: "Shell"
        case .starting: "Starting"
        }
    }

    /// SF Symbol name; `nil` for Starting, which shows a system progress indicator.
    public var symbol: String? {
        switch self {
        case .needsApproval: "hand.raised.fill"
        case .waitingForInput: "questionmark.bubble.fill"
        case .error: "exclamationmark.triangle.fill"
        case .running: "waveform"
        case .idle: "pause.circle"
        case .done: "checkmark.circle.fill"
        case .shell: "terminal"
        case .starting: nil
        }
    }

    public var tone: Tone {
        switch self {
        case .needsApproval, .waitingForInput: .approval
        case .error: .error
        case .running: .running
        case .idle, .shell, .starting: .idle
        case .done: .done
        }
    }

    /// The owner is needed: the orange leading rule on the row.
    public var needsYou: Bool { self == .needsApproval || self == .waitingForInput }

    /// VoiceOver announces a change only into these (EXPERIENCE.md#accessibility-floor).
    public var announcesChange: Bool { self == .needsApproval || self == .waitingForInput || self == .error }

    /// Attention group (EXPERIENCE.md sort order): Needs approval, Waiting for input, Error, Running, then the live
    /// sessions that do not need you (Idle, Shell, Starting), then Done.
    public var attentionRank: Int {
        switch self {
        case .needsApproval: 0
        case .waitingForInput: 1
        case .error: 2
        case .running: 3
        case .idle, .shell, .starting: 4
        case .done: 5
        }
    }
}

extension SessionInfo {
    /// `{agent}` of the microcopy: the detected agent, else the session's title.
    public var agentName: String {
        switch agentKind {
        case .claudeCode?: "Claude Code"
        case .codex?: "Codex"
        default: name ?? "Shell"
        }
    }

    /// `{project}`: the working directory's last component, else the title.
    public var projectName: String { cwdBasename ?? displayTitle }

    /// Row title (DESIGN.md session row): agent name + project.
    public var rowTitle: String {
        let project = projectName
        return agentName == project ? project : "\(agentName), \(project)"
    }
}

/// The cockpit's lists (EXPERIENCE.md sort order): active sessions by attention, most recent activity first in a
/// group, and the "Finished" section for sessions Done for over an hour, kept until dismissed.
public struct CockpitLists: Sendable, Equatable {
    public static let finishedAfter: TimeInterval = 3600

    public var active: [SessionInfo]
    public var finished: [SessionInfo]

    public var all: [SessionInfo] { active + finished }

    /// - Parameters:
    ///   - activity: last activity per session; a session missing here uses its `created_at`.
    ///   - dismissed: sessions removed from Finished by the owner.
    public static func arrange(_ sessions: [SessionInfo], activity: [WireID: Date], dismissed: Set<WireID> = [],
                               now: Date) -> CockpitLists {
        func lastActivity(_ session: SessionInfo) -> Date {
            activity[session.sessionID] ?? Date(timeIntervalSince1970: Double(session.createdAt) / 1000)
        }
        let sorted = sessions.sorted { lhs, rhs in
            let l = SessionStatus.of(lhs).attentionRank, r = SessionStatus.of(rhs).attentionRank
            if l != r { return l < r }
            let la = lastActivity(lhs), ra = lastActivity(rhs)
            if la != ra { return la > ra }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.sessionID.string < rhs.sessionID.string
        }
        var lists = CockpitLists(active: [], finished: [])
        for session in sorted {
            let isFinished = SessionStatus.of(session) == .done
                && now.timeIntervalSince(lastActivity(session)) >= finishedAfter
            if !isFinished {
                lists.active.append(session)
            } else if !dismissed.contains(session.sessionID) {
                lists.finished.append(session)
            }
        }
        return lists
    }
}

/// When a client last saw each session change status (or the host's time of its last agent event), seeded with
/// `created_at`: the "most recent activity first" of the attention order, shared by the Mac's `HostMenuModel` and the
/// iOS `RemoteHostLink` so both cockpits order a group alike.
public struct SessionActivity: Sendable, Equatable {
    public private(set) var dates: [WireID: Date] = [:]

    public init() {}

    public func last(of session: SessionInfo) -> Date {
        dates[session.sessionID] ?? Date(timeIntervalSince1970: Double(session.createdAt) / 1000)
    }

    /// Keeps the sessions the host still lists.
    public mutating func retain(_ ids: Set<WireID>) {
        dates = dates.filter { ids.contains($0.key) }
    }

    public mutating func touch(_ id: WireID, at date: Date) {
        dates[id] = date
    }

    public mutating func remove(_ id: WireID) {
        dates[id] = nil
    }

    /// A `SessionUpdate` turned `old` into `new`: a change of display status or session state is activity at `date`.
    /// Returns the display status change, when there is one (for the announcement).
    @discardableResult
    public mutating func noteUpdate(from old: SessionInfo, to new: SessionInfo,
                                    at date: Date) -> (old: SessionStatus, new: SessionStatus)? {
        let oldStatus = SessionStatus.of(old), newStatus = SessionStatus.of(new)
        guard oldStatus != newStatus || old.state != new.state else { return nil }
        dates[new.sessionID] = date
        return oldStatus != newStatus ? (oldStatus, newStatus) : nil
    }

    /// An agent event is activity at the host's time; true when it moved the session's last activity.
    public mutating func noteEvent(_ event: EventMessage, in sessions: [SessionInfo]) -> Bool {
        guard let id = event.sessionID, let session = sessions.first(where: { $0.sessionID == id }) else { return false }
        let at = Date(timeIntervalSince1970: Double(event.at) / 1000)
        guard at > last(of: session) else { return false }
        dates[id] = at
        return true
    }

    /// Every session in attention order (Finished ones not split off).
    public func ordered(_ sessions: [SessionInfo]) -> [SessionInfo] {
        CockpitLists.arrange(sessions, activity: dates, now: .distantPast).all
    }
}

/// Text of a session row for VoiceOver and the elapsed column.
public enum SessionRowText {
    /// "5 s", "3 min", "2 h", "4 d" (`monospacedDigit` in the view).
    public static func elapsed(since date: Date, now: Date) -> String {
        let seconds = max(Int(now.timeIntervalSince(date)), 0)
        switch seconds {
        case ..<60: return "\(seconds) s"
        case ..<3600: return "\(seconds / 60) min"
        case ..<86_400: return "\(seconds / 3600) h"
        default: return "\(seconds / 86_400) d"
        }
    }

    /// "{agent}, {project} on {host}, {status}, {elapsed}" (EXPERIENCE.md#accessibility-floor).
    public static func accessibilityLabel(_ session: SessionInfo, host: String, elapsed: String) -> String {
        "\(session.agentName), \(session.projectName) on \(host), \(SessionStatus.of(session).label), \(elapsed)"
    }

    /// The polite announcement when a session moves into a status that needs the owner, else `nil`.
    public static func announcement(from old: SessionStatus, to new: SessionStatus, session: SessionInfo) -> String? {
        guard old != new, new.announcesChange else { return nil }
        return "\(session.agentName), \(session.projectName): \(new.label)"
    }
}
