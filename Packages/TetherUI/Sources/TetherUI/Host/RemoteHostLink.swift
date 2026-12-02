import Foundation
import Observation
import TetherClient
import TetherCore

/// One paired host as the iPhone sees it once connected (E02 story 2.2): its sessions, kept current by `Welcome`,
/// `SessionList` and `SessionUpdate`, and the open terminal, routed over the host's one mutual-TLS
/// `HostConnection` (AD-5). The iOS counterpart of the Mac's `HostLink`; it only attaches, never creates (UXD-10).
@MainActor @Observable
public final class RemoteHostLink {
    public let hostID: String
    /// The host's display name ("Connecting to {name}…", "No sessions on {name}").
    public internal(set) var name: String
    /// The host's sessions, live ones first, newest first.
    public private(set) var sessions: [SessionInfo] = []
    /// True between a `Welcome` and the connection's end.
    public private(set) var isLive = false

    @ObservationIgnored private var connection: HostConnection?
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var terminals: [WireID: TerminalSessionModel] = [:]
    /// Calls to the connection in the order the terminal made them (input bytes must not reorder).
    @ObservationIgnored private let commands: AsyncStream<@Sendable (HostConnection) async -> Void>
    @ObservationIgnored private let commandsContinuation: AsyncStream<@Sendable (HostConnection) async -> Void>.Continuation
    @ObservationIgnored private var commandTask: Task<Void, Never>?

    /// The connection ended (host closed it, network, background).
    @ObservationIgnored public var onDisconnected: (@MainActor (String) -> Void)?

    public init(hostID: String, name: String) {
        self.hostID = hostID
        self.name = name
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

    /// A terminal for `session` on this host. The view calls `open()`/`close()` on appear/disappear.
    public func terminal(for session: SessionInfo, surface: any TerminalSurface) -> TerminalSessionModel {
        TerminalSessionModel(session: self.session(session.sessionID) ?? session, surface: surface, control: self,
                             hostName: name)
    }

    // MARK: - Connection

    /// Takes over a connection that just completed `Hello`/`Welcome`: reads its events from the start (the
    /// `Welcome` included, which fills the list and re-attaches an open terminal from offset 0).
    public func adopt(_ connection: HostConnection) {
        guard self.connection !== connection else { return }
        pump?.cancel()
        self.connection = connection
        startCommands()
        let events = connection.events
        pump = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                self.route(event)
                if case .disconnected = event { return }
            }
        }
    }

    /// The app dropped the connection (background, Remove): terminals keep their screen and wait.
    public func dropped() {
        pump?.cancel()
        pump = nil
        connection = nil
        guard isLive else { return }
        isLive = false
        for terminal in terminals.values { terminal.connectionLost() }
    }

    /// One event of the adopted connection (internal for tests).
    func route(_ event: ClientEvent) {
        switch event {
        case .welcome(let welcome):
            isLive = true
            if let hostName = welcome.hostName { name = hostName }
            sessions = HostMenuModel.ordered(welcome.sessions)
            reattachTerminals()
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
            connection = nil
            isLive = false
            for terminal in terminals.values { terminal.connectionLost() }
            onDisconnected?(hostID)
        default:
            break
        }
    }

    /// After a `Welcome`, an open terminal starts over from offset 0 on the new connection.
    private func reattachTerminals() {
        for (id, terminal) in terminals {
            let info = session(id)
            terminal.refresh(info)
            guard info != nil else { continue }
            terminal.willAttach()
            enqueue { try? await $0.attach(id, from: 0) }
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

    private func enqueue(_ command: @escaping @Sendable (HostConnection) async -> Void) {
        guard connection != nil else { return }
        commandsContinuation.yield(command)
    }
}

extension RemoteHostLink: TerminalSessionControl {
    public func attach(_ terminal: TerminalSessionModel) {
        let id = terminal.sessionID
        terminals[id] = terminal
        terminal.willAttach()
        // Not live yet: the terminal shows "Connecting to {host}…" and attaches on the next Welcome.
        guard isLive else { return }
        enqueue { try? await $0.attach(id, from: 0) }
    }

    public func detach(_ terminal: TerminalSessionModel) {
        let id = terminal.sessionID
        guard terminals[id] === terminal else { return }
        terminals[id] = nil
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
