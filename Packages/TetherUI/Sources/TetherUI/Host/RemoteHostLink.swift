import Foundation
import Observation
import TetherClient
import TetherCore

/// One paired host as the iPhone sees it once connected (E02 story 2.2): its sessions, kept current by `Welcome`,
/// `SessionList` and `SessionUpdate`, and the open terminal, routed over the host's one mutual-TLS
/// `HostConnection` (AD-5). The iOS counterpart of the Mac's `HostLink`; it only attaches, never creates (UXD-10).
///
/// Resume (story 2.3): the link keeps the same `HostConnection` across drops. A terminal attached on it rides the
/// next `Hello.resume` (no `Attach`, no reset: the replay continues its grid); only a terminal not attached yet (opened
/// while the link was down, or restored from the relaunch cache) sends `Attach`, from its cursor.
@MainActor @Observable
public final class RemoteHostLink {
    public let hostID: String
    /// The host's display name ("Connecting to {name}…", "No sessions on {name}").
    public internal(set) var name: String
    /// The host's sessions, live ones first, newest first.
    public private(set) var sessions: [SessionInfo] = []
    /// True between a `Welcome` and the connection's end.
    public private(set) var isLive = false
    /// The host did not answer after retries ("{host} is asleep or offline").
    public private(set) var isUnreachable = false

    @ObservationIgnored private var connection: HostConnection?
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var terminals: [WireID: TerminalSessionModel] = [:]
    /// Sessions attached on `connection` (they ride its `Hello.resume`).
    @ObservationIgnored private var attached: Set<WireID> = []
    /// Calls to the connection in the order the terminal made them (input bytes must not reorder).
    @ObservationIgnored private let commands: AsyncStream<@Sendable (HostConnection) async -> Void>
    @ObservationIgnored private let commandsContinuation: AsyncStream<@Sendable (HostConnection) async -> Void>.Continuation
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private let metrics: ClientMetrics?
    @ObservationIgnored private var pendingResume: ClientMetrics.Interval?

    /// The connection ended (host closed it, network, background).
    @ObservationIgnored public var onDisconnected: (@MainActor (String) -> Void)?

    public init(hostID: String, name: String, metrics: ClientMetrics? = nil) {
        self.hostID = hostID
        self.name = name
        self.metrics = metrics
        (commands, commandsContinuation) = AsyncStream.makeStream()
    }

    /// "No sessions on {host}" / "Start one from the Tether menu on your Mac." (EXPERIENCE.md, empty states).
    public var emptyTitle: String { "No sessions on \(name)" }
    public static let emptyMessage = "Start one from the Tether menu on your Mac."
    /// The capsule while the link is not up (story 2.2 AC8).
    public var connectingText: String { "Connecting to \(name)…" }

    /// The session's current record, if the host still lists it.
    public func session(_ id: WireID) -> SessionInfo? {
        sessions.first { $0.sessionID == id }
    }

    /// A terminal for `session` on this host, optionally on the screen cached before the app was relaunched. The view
    /// calls `open()`/`close()` on appear/disappear.
    public func terminal(for session: SessionInfo, surface: any TerminalSurface,
                         cached: TerminalScreenCache? = nil) -> TerminalSessionModel {
        let terminal = TerminalSessionModel(session: self.session(session.sessionID) ?? session, surface: surface,
                                            control: self, hostName: name,
                                            cached: cached?.hostID == hostID ? cached : nil)
        terminal.onFirstFrame = { [weak self] path, replayed in self?.firstFrame(path: path, replayed: replayed) }
        return terminal
    }

    /// The open terminals (the relaunch cache keeps the screen of the one on display).
    public var openTerminals: [TerminalSessionModel] { Array(terminals.values) }

    // MARK: - Connection

    /// Takes over the host's connection (the same object for the app's lifetime): reads its events from the start,
    /// the `Welcome` included.
    public func adopt(_ connection: HostConnection) {
        guard self.connection !== connection else { return }
        pump?.cancel()
        self.connection = connection
        attached = []
        startCommands()
        let events = connection.events
        pump = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                self.route(event)
            }
        }
    }

    /// The app went to the background (the connector closes the link): terminals keep their screen and wait.
    public func dropped() {
        abandonResume()
        guard isLive else { return }
        isLive = false
        for terminal in terminals.values { terminal.connectionLost() }
    }

    /// The host stopped answering (true), or is answering again / being retried at once (false).
    public func setUnreachable(_ unreachable: Bool) {
        guard isUnreachable != unreachable else { return }
        isUnreachable = unreachable
        for terminal in terminals.values { terminal.hostUnreachable(unreachable) }
    }

    /// `resume.start` (OKR-2): foreground, network change, or the link lost while visible. A resume already pending
    /// keeps its earlier start.
    public func beginResume(_ trigger: ClientMetrics.Trigger) {
        guard pendingResume == nil, let metrics else { return }
        pendingResume = metrics.begin(trigger)
    }

    private func abandonResume() {
        if let pendingResume { metrics?.abandon(pendingResume) }
        pendingResume = nil
    }

    /// `first.frame`: the open terminal drew its first frame after the resume.
    private func firstFrame(path: ClientMetrics.Path, replayed: Int) {
        guard isLive, let interval = pendingResume, let metrics else { return }
        pendingResume = nil
        let endedAt = ContinuousClock.now
        let connection = connection
        Task {
            let kind = await connection?.addressKind ?? .lan
            metrics.end(interval, at: endedAt, kind: kind, path: path, replayedBytes: replayed)
        }
    }

    /// One event of the adopted connection (internal for tests).
    func route(_ event: ClientEvent) {
        switch event {
        case .welcome(let welcome):
            isLive = true
            setUnreachable(false)
            if let hostName = welcome.hostName { name = hostName }
            sessions = HostMenuModel.ordered(welcome.sessions)
            resumeTerminals()
        case .sessionList(let list):
            sessions = HostMenuModel.ordered(list)
            for (id, terminal) in terminals { terminal.refresh(session(id)) }
        case .sessionCreated(let created):
            sessions.removeAll { $0.sessionID == created.session.sessionID }
            sessions = HostMenuModel.ordered(sessions + [created.session])
        case .sessionUpdate(let update):
            if update.removed == true {
                sessions.removeAll { $0.sessionID == update.sessionID }
            } else if let index = sessions.firstIndex(where: { $0.sessionID == update.sessionID }) {
                sessions[index] = sessions[index].applying(update)
                sessions = HostMenuModel.ordered(sessions)
            }
            terminals[update.sessionID]?.receive(event)
        case .replay(let id, _, _), .output(let id, _, _), .snapshotChunk(let id, _):
            terminals[id]?.receive(event)
        case .snapshotBegin(let begin):
            terminals[begin.sessionID]?.receive(event)
        case .error(let error):
            if let ref = error.ref, let id = WireID(string: ref) { terminals[id]?.receive(event) }
        case .disconnected:
            isLive = false
            for terminal in terminals.values { terminal.connectionLost() }
            onDisconnected?(hostID)
        default:
            break
        }
    }

    /// After a `Welcome`: a terminal attached on this connection is resumed by `Hello.resume` (its grid stays); any
    /// other open terminal attaches now, from its cached cursor or from 0. No terminal open: nothing to time.
    private func resumeTerminals() {
        if terminals.isEmpty { abandonResume() }
        for (id, terminal) in terminals {
            let info = session(id)
            terminal.refresh(info)
            guard info != nil else {
                attached.remove(id)
                continue
            }
            if attached.contains(id) {
                terminal.resuming()
            } else {
                attachNow(terminal)
            }
        }
    }

    private func attachNow(_ terminal: TerminalSessionModel) {
        let id = terminal.sessionID
        let cursor = terminal.restoredCursor
        attached.insert(id)
        terminal.willAttach(from: cursor)
        enqueue { connection in
            if let cursor { await connection.restore(id, outNext: cursor) }
            try? await connection.attach(id, from: cursor ?? 0)
        }
    }

    private func startCommands() {
        guard commandTask == nil else { return }
        let commands = commands
        commandTask = Task { [weak self] in
            for await command in commands {
                guard let connection = self?.connection else { continue }
                await command(connection)
            }
        }
    }

    /// Queues a call on the host's connection. Kept in order even while the link is down: the connection numbers
    /// input and resends what the host has not acked after the resume (TSP §8).
    private func enqueue(_ command: @escaping @Sendable (HostConnection) async -> Void) {
        guard connection != nil else { return }
        commandsContinuation.yield(command)
    }
}

extension RemoteHostLink: TerminalSessionControl {
    /// The id this device's `Hello` carries (its TLS identity), as `size_owner` names it; `nil` before a connection.
    public var deviceID: String? { connection?.deviceID }

    public func attach(_ terminal: TerminalSessionModel) {
        let id = terminal.sessionID
        terminals[id] = terminal
        // Not live yet: the terminal shows "Connecting to {host}…" and attaches on the next Welcome.
        guard isLive else {
            // The grid (a cached screen, if any) stays until the attach on the next Welcome.
            if isUnreachable { terminal.hostUnreachable(true) }
            return
        }
        attachNow(terminal)
    }

    public func detach(_ terminal: TerminalSessionModel) {
        let id = terminal.sessionID
        guard terminals[id] === terminal else { return }
        terminals[id] = nil
        attached.remove(id)
        enqueue { try? await $0.detach(id) }
    }

    public func sendInput(_ bytes: [UInt8], to sessionID: WireID) {
        let data = Data(bytes)
        enqueue { await $0.send(input: data, to: sessionID) }
    }

    public func resize(_ sessionID: WireID, columns: Int, rows: Int) {
        let cols = UInt16(clamping: columns), rows = UInt16(clamping: rows)
        enqueue { try? await $0.resize(sessionID, cols: cols, rows: rows) }
    }
}
