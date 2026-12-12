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
///
/// Cockpit (epic-multi-agent-cockpit story 3): sessions in the attention order the Mac uses (`SessionActivity`,
/// `CockpitLists`), the host's approvals in `inbox` (answered with this device's TLS id, history rebuilt from the
/// replayed approval events, `Hello.ev_ack`), and `lastSeen` for the offline and reconnecting headers.
@MainActor @Observable
public final class RemoteHostLink {
    public let hostID: String
    /// The host's display name ("Connecting to {name}…", "No sessions on {name}").
    public internal(set) var name: String {
        didSet { inbox.setHostName(name) }
    }
    /// The host's sessions in attention order (Needs approval, Waiting for input, Error, Running, Idle/Shell, Done;
    /// most recent activity first in a group). While the link is down: the last known list.
    public private(set) var sessions: [SessionInfo] = []
    /// The host's approvals as this device sees them.
    public let inbox: ApprovalInboxModel
    /// When the host was last seen live (`nil` while never): "Last seen {age}" offline, "Updated {age}" while
    /// reconnecting.
    public private(set) var lastSeen: Date?
    /// Called when a session moves into Needs approval, Waiting for input or Error (VoiceOver announcement).
    @ObservationIgnored public var announce: (@MainActor (String) -> Void)?
    @ObservationIgnored private var activity = SessionActivity()
    @ObservationIgnored private let now: @MainActor () -> Date
    /// True between a `Welcome` and the connection's end.
    public private(set) var isLive = false
    /// The host did not answer after retries ("{host} is asleep or offline").
    public private(set) var isUnreachable = false
    /// What the host listed in its last `Welcome.features` (empty for an older host).
    public private(set) var features: Set<String> = []
    /// Restart (run the command again) is offered: the link is live and the host accepts `SessionRestart`.
    public var canRestartSessions: Bool { isLive && features.contains(HostFeature.sessionRestart) }
    /// New Session is offered: the link is live and the host accepts `SessionCreate` from this device.
    public var canCreateSessions: Bool { isLive && features.contains(HostFeature.sessionCreate) }
    /// Delete is offered: the link is live and the host accepts `SessionRemove`.
    public var canRemoveSessions: Bool { isLive && features.contains(HostFeature.sessionRemove) }
    /// The New Session folder picker is offered: the link is live and the host answers `FolderList`.
    public var canListFolders: Bool { isLive && features.contains(HostFeature.folderList) }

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
    /// A `Welcome` arrived: the link is live (the app then tidies delivered alerts).
    @ObservationIgnored public var onLive: (@MainActor (String) -> Void)?
    /// This device's APNs token, sent after every `Welcome` and at once when it changes while live (E03 story 4).
    @ObservationIgnored public var pushRegistration: PushRegister? {
        didSet {
            guard pushRegistration != oldValue, isLive else { return }
            sendPushRegistration()
        }
    }

    public init(hostID: String, name: String, metrics: ClientMetrics? = nil,
                now: @escaping @MainActor () -> Date = { Date() }) {
        self.hostID = hostID
        self.name = name
        self.metrics = metrics
        self.now = now
        let relay = RemoteApprovalRelay()
        inbox = ApprovalInboxModel(deviceID: "", hostName: name, sender: relay, connected: false)
        (commands, commandsContinuation) = AsyncStream.makeStream()
        relay.link = self
    }

    /// The last known sessions of a host not connected yet (the app's session cache): shown greyed and dated until
    /// the first `Welcome`.
    public func seed(sessions cached: [SessionInfo], seenAt: Date) {
        guard !isLive, sessions.isEmpty else { return }
        sessions = activity.ordered(cached)
        lastSeen = seenAt
    }

    /// What the session cache keeps for this host: the sessions and when they were last true.
    public var cacheSnapshot: (sessions: [SessionInfo], seenAt: Date)? {
        guard let seen = isLive ? now() : lastSeen else { return nil }
        return (sessions, seen)
    }

    /// When this device last saw the session change status (the row's elapsed time).
    public func lastActivity(of session: SessionInfo) -> Date {
        activity.last(of: session)
    }

    /// Each listed session's latest agent event that has a line (`AgentEventLine`), the newest `at` winning; kept
    /// only while the host lists the session.
    public private(set) var lastEvents: [WireID: EventMessage] = [:]

    /// The session's latest agent event with a line (Tether Remote's tab), if this device has seen one.
    public func lastEvent(of session: WireID) -> EventMessage? {
        lastEvents[session]
    }

    private func noteLastEvent(_ message: EventMessage) {
        guard let id = message.sessionID, session(id) != nil, AgentEventLine.text(message) != nil else { return }
        if let current = lastEvents[id], current.at > message.at { return }
        lastEvents[id] = message
    }

    /// The pending approval the Review button opens for `session` (the oldest), if any.
    public func pendingApproval(for session: WireID) -> ApprovalCardModel? {
        inbox.pending(for: session).first
    }

    /// This device holds a terminal for the session (open in a window): "Copy last output" is offered. Cheap enough
    /// for every row render; the text itself is read only when the action runs.
    public func holdsTerminal(_ session: WireID) -> Bool {
        terminals[session] != nil
    }

    /// The text of this session's terminal on this device (open, or kept for a relaunch), last lines first trimmed;
    /// `nil` when this device holds no terminal for it ("Copy last output" is then not offered).
    public func lastOutput(of session: WireID, lines: Int = 200) -> String? {
        guard let terminal = terminals[session] else { return nil }
        let text = terminal.outputText().split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(lines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// `SessionRestart`: the host ends the session if it runs and launches its command again, in its directory and
    /// under its name, at the session's current size. Returns the new session (the old one is removed); throws
    /// `.rejected` with `session.launch_failed` when the command could not run again.
    public func restartSession(_ id: WireID) async throws -> SessionInfo {
        guard canRestartSessions, let connection else { throw HostConnectionError.notConnected }
        let size = session(id).map { ($0.cols, $0.rows) } ?? (80, 24)
        return try await connection.restartSession(id, cols: size.0, rows: size.1)
    }

    /// `SessionCreate` from a preset (the host runs it through the owner's login shell, in `directory` or the home
    /// folder). The terminal sends its real size when it attaches. Throws `rejected(session.launch_failed)` when
    /// the folder or program is not there; returns `nil` for an empty custom command (nothing to run).
    public func createSession(_ preset: SessionPreset, customCommand: String = "",
                              directory: String? = nil) async throws -> SessionInfo? {
        guard canCreateSessions, let connection else { throw HostConnectionError.notConnected }
        guard let argv = preset.argv(customCommand: customCommand) else { return nil }
        let folder = directory?.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await connection.createSession(argv: argv, cwd: folder?.isEmpty == false ? folder : nil,
                                                  name: preset.sessionName(customCommand: customCommand))
    }

    /// `FolderList`: the sub-folders of a host path (`nil` or `~` is the home folder). Throws
    /// `rejected(folder.unreadable)` for a missing or unreadable folder.
    public func listFolders(_ path: String?) async throws -> FolderListing {
        guard canListFolders, let connection else { throw HostConnectionError.notConnected }
        return try await connection.listFolders(path)
    }

    /// `SessionRemove`: the host ends the session if it runs and deletes it; the list drops it on
    /// `SessionUpdate{removed}`. Returns once the host confirms (or says it was already gone); throws when the
    /// connection ends or the host does not answer, so the caller can say Delete failed.
    public func removeSession(_ id: WireID) async throws {
        guard canRemoveSessions, let connection else { throw HostConnectionError.notConnected }
        try await connection.removeSession(id)
    }

    /// The owner's answer, straight to the connection (not the command queue, which drops calls while the link is
    /// down): a failure throws, so the card offers Retry.
    func sendApprovalAnswer(_ answer: ApprovalAnswer) async throws {
        guard isLive, let connection else { throw HostConnectionError.notConnected }
        try await connection.answerApproval(answer)
    }

    /// "No sessions on {host}" / "Start one from the Tether menu on your Mac." (EXPERIENCE.md, empty states).
    public var emptyTitle: String { "No sessions on \(name)" }
    public var emptyMessage: String {
        canCreateSessions ? "Tap + to start one." : "Start one from the Tether menu on your Mac."
    }
    /// The capsule while the link is not up (story 2.2 AC8).
    public var connectingText: String { "Connecting to \(name)…" }

    /// A host header's state line (EXPERIENCE.md, connection states): nothing while connected; "Connecting to {name}…"
    /// on a first connect, "Updated {age}" while reconnecting with the last known rows, "Last seen {age}" with
    /// `moon.zzz` when the host does not answer.
    public struct Header: Equatable, Sendable {
        public var text: String
        /// `nil`: a spinner.
        public var symbol: String?
    }

    public func header(_ status: HostStatus, now: Date) -> Header? {
        func age(_ date: Date) -> String { "\(SessionRowText.elapsed(since: date, now: now)) ago" }
        switch status {
        case .connected where isLive: return nil
        case .connecting, .connected:
            if let lastSeen, !sessions.isEmpty { return Header(text: "Updated \(age(lastSeen))", symbol: nil) }
            return Header(text: connectingText, symbol: nil)
        case .offline:
            if let lastSeen { return Header(text: "Last seen \(age(lastSeen))", symbol: "moon.zzz") }
            return Header(text: "\(name) is asleep or offline.", symbol: "moon.zzz")
        case .revoked:
            return Header(text: "Removed this device", symbol: "link.badge.plus")
        }
    }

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
        inbox.setDeviceID(connection.deviceID)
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
        inbox.receive(.disconnected)
        guard isLive else { return }
        isLive = false
        lastSeen = now()
        for terminal in terminals.values { terminal.connectionLost() }
    }

    /// The host stopped answering (true), or is answering again / being retried at once (false).
    public func setUnreachable(_ unreachable: Bool) {
        guard isUnreachable != unreachable else { return }
        isUnreachable = unreachable
        if unreachable { inbox.hostUnavailable() }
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
            lastSeen = now()
            setUnreachable(false)
            if let hostName = welcome.hostName { name = hostName }
            inbox.receive(event)
            features = Set(welcome.features ?? [])
            replace(welcome.sessions)
            resumeTerminals()
            sendPushRegistration()
            onLive?(hostID)
        case .sessionList(let list):
            replace(list)
            for (id, terminal) in terminals { terminal.refresh(session(id)) }
        case .sessionCreated(let created):
            sessions.removeAll { $0.sessionID == created.session.sessionID }
            activity.touch(created.session.sessionID, at: now())
            sessions = activity.ordered(sessions + [created.session])
        case .sessionUpdate(let update):
            if update.removed == true {
                sessions.removeAll { $0.sessionID == update.sessionID }
                activity.remove(update.sessionID)
                lastEvents[update.sessionID] = nil
            } else if let index = sessions.firstIndex(where: { $0.sessionID == update.sessionID }) {
                let old = sessions[index], new = old.applying(update)
                if let change = activity.noteUpdate(from: old, to: new, at: now()),
                   let text = SessionRowText.announcement(from: change.old, to: change.new, session: new) {
                    announce?(text)
                }
                sessions[index] = new
                sessions = activity.ordered(sessions)
            }
            terminals[update.sessionID]?.receive(event)
        case .event(let message):
            if activity.noteEvent(message, in: sessions) { sessions = activity.ordered(sessions) }
            noteLastEvent(message)
            inbox.receive(event)
        case .approvalRequest, .approvalResolved:
            inbox.receive(event)
        case .replay(let id, _, _), .output(let id, _, _), .snapshotChunk(let id, _):
            terminals[id]?.receive(event)
        case .snapshotBegin(let begin):
            terminals[begin.sessionID]?.receive(event)
        case .error(let error):
            inbox.receive(event)
            if let ref = error.ref, let id = WireID(string: ref) { terminals[id]?.receive(event) }
        case .disconnected:
            if isLive { lastSeen = now() }
            isLive = false
            inbox.receive(event)
            for terminal in terminals.values { terminal.connectionLost() }
            onDisconnected?(hostID)
        default:
            break
        }
    }

    /// `PushRegister` on this connection, if the device has a token. The host keeps it per device in `devices.json`.
    private func sendPushRegistration() {
        guard let registration = pushRegistration else { return }
        enqueue { try? await $0.registerPush(token: registration.token, environment: registration.environment,
                                              bundleID: registration.bundleID) }
    }

    private func replace(_ list: [SessionInfo]) {
        let ids = Set(list.map(\.sessionID))
        activity.retain(ids)
        lastEvents = lastEvents.filter { ids.contains($0.key) }
        sessions = activity.ordered(list)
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

/// Hands the inbox's answers to the link (the inbox exists before the link finishes initialising).
@MainActor
final class RemoteApprovalRelay: ApprovalAnswering {
    weak var link: RemoteHostLink?

    nonisolated func sendApprovalAnswer(_ answer: ApprovalAnswer) async throws {
        try await send(answer)
    }

    private func send(_ answer: ApprovalAnswer) async throws {
        guard let link else { throw HostConnectionError.notConnected }
        try await link.sendApprovalAnswer(answer)
    }
}
