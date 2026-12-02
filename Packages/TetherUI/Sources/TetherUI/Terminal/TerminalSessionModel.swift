import Foundation
import Observation
import TetherClient
import TetherCore

/// What a terminal window asks of the host. `HostLink` implements it over its one `HostConnection` (AD-3): the
/// Mac app is a TSP client of tetherd like any other.
@MainActor
public protocol TerminalSessionControl: AnyObject {
    /// Registers the window for its session's events and sends `Attach` from offset 0 (a new window has no grid).
    func attach(_ terminal: TerminalSessionModel)
    /// Sends `Detach` and forgets the window. The session keeps running.
    func detach(_ terminal: TerminalSessionModel)
    func sendInput(_ bytes: [UInt8], to sessionID: WireID)
    func resize(_ sessionID: WireID, columns: Int, rows: Int)
}

/// One terminal window's state (R7): feeds the surface from the session's `Replay`/`Output`/snapshot, sends what
/// the owner types, sends the window's size (AD-8: resizing and focusing count as activity), and shows the
/// connection capsule and the exited footer (EXPERIENCE.md#connection-and-resume, #empty-and-error-states).
@MainActor @Observable
public final class TerminalSessionModel {
    public enum LinkState: Equatable, Sendable {
        /// Attached, waiting for the first `Replay`.
        case connecting
        case live
        /// The connection to the host dropped; the screen stays.
        case reconnecting
    }

    /// The session's end, as the footer shows it.
    public struct Exit: Equatable, Sendable {
        public var code: Int32?
        public var at: Date

        public init(code: Int32?, at: Date) {
            self.code = code
            self.at = at
        }
    }

    /// Most bytes held while the link is not live (EXPERIENCE.md, connection states: input is held). Story 2.3 shows
    /// the queue and refuses over the cap with a haptic; here the excess is dropped.
    public static let heldInputLimit = 256

    public let sessionID: WireID
    /// The host's display name, for "Connecting to {host}…".
    public let hostName: String
    public private(set) var session: SessionInfo
    public private(set) var link: LinkState = .connecting
    public private(set) var exit: Exit?
    @ObservationIgnored public let surface: any TerminalSurface

    @ObservationIgnored private weak var control: (any TerminalSessionControl)?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var isOpen = false
    /// The size the host last got from this window, to skip repeats of the same size.
    @ObservationIgnored private var sentSize: (columns: Int, rows: Int)?
    /// Typed while the link was not live; sent, in order, once it is.
    @ObservationIgnored private var heldInput: [UInt8] = []

    public init(session: SessionInfo, surface: any TerminalSurface, control: any TerminalSessionControl,
                hostName: String = "the host", now: @escaping @MainActor () -> Date = { Date() }) {
        sessionID = session.sessionID
        self.hostName = hostName
        self.session = session
        self.surface = surface
        self.control = control
        self.now = now
        if session.state == .exited {
            exit = Exit(code: session.exitCode, at: now())
        }
    }

    /// The window title: the session's name, else its working directory.
    public var title: String {
        session.displayTitle
    }

    /// "Exited with status 1 at 14:02" once the session has ended.
    public var footerText: String? {
        guard let exit else { return nil }
        let time = exit.at.formatted(date: .omitted, time: .shortened)
        if let code = exit.code {
            return "Exited with status \(code) at \(time)"
        }
        return "Exited at \(time)"
    }

    /// The capsule over the terminal's top edge; `nil` when the link is normal (EXPERIENCE.md: normal means no
    /// chrome at all).
    public var capsuleText: String? {
        switch link {
        case .live: nil
        case .connecting: "Connecting to \(hostName)…"
        case .reconnecting: "Reconnecting…"
        }
    }

    // MARK: - Window lifecycle

    /// The window opened: wire the surface and attach.
    public func open() {
        guard !isOpen else { return }
        isOpen = true
        surface.onInput = { [weak self] bytes in self?.typed(bytes) }
        surface.onResize = { [weak self] columns, rows in self?.sendSize(columns: columns, rows: rows, force: false) }
        control?.attach(self)
    }

    /// The window closed: detach; the session keeps running (R7 AC3).
    public func close() {
        guard isOpen else { return }
        isOpen = false
        heldInput = []
        surface.onInput = nil
        surface.onResize = nil
        control?.detach(self)
    }

    /// The window became key: focusing counts as activity, so the host gets this window's size again (AD-8).
    public func focused() {
        guard link == .live else { return }
        let size = surface.size
        sendSize(columns: size.columns, rows: size.rows, force: true)
    }

    /// ⌘K: clears the local view only.
    public func clearLocalView() {
        surface.clearLocalView()
    }

    /// Copy output: the scrollback and the screen as text.
    public func outputText() -> String {
        surface.text()
    }

    // MARK: - From the host link

    /// The link is about to send `Attach` from 0 again (first attach, or after a reconnect): the grid restarts.
    public func willAttach() {
        surface.reset()
        sentSize = nil
        link = .connecting
    }

    /// The connection to the host dropped.
    public func connectionLost() {
        link = .reconnecting
    }

    /// The host's current record of the session (from `Welcome` or `SessionList`); `nil` when it is gone.
    public func refresh(_ info: SessionInfo?) {
        guard let info else {
            if exit == nil { exit = Exit(code: nil, at: now()) }
            return
        }
        session = info
        if info.state == .exited, exit == nil {
            exit = Exit(code: info.exitCode, at: now())
        }
    }

    /// One event of this session.
    public func receive(_ event: ClientEvent) {
        switch event {
        case .replay(let id, _, let bytes) where id == sessionID:
            surface.feedHistory(Array(bytes))
            becameLive()
        case .output(let id, _, let bytes) where id == sessionID:
            surface.feed(Array(bytes))
            becameLive()
        case .snapshotBegin(let begin) where begin.sessionID == sessionID:
            // The grid restarts; the view keeps its own size and sends it once the stream is live.
            surface.reset()
        case .snapshotChunk(let id, let bytes) where id == sessionID:
            surface.feedHistory(Array(bytes))
        case .sessionUpdate(let update) where update.sessionID == sessionID:
            apply(update)
        case .error(let error) where error.ref == sessionID.string && error.code == TetherError.sessionNotFound.wireCode:
            refresh(nil)
        default:
            break
        }
    }

    // MARK: - Private

    private func becameLive() {
        guard link != .live else { return }
        link = .live
        let size = surface.size
        sendSize(columns: size.columns, rows: size.rows, force: true)
        if !heldInput.isEmpty {
            let held = heldInput
            heldInput = []
            control?.sendInput(held, to: sessionID)
        }
    }

    private func typed(_ bytes: [UInt8]) {
        guard exit == nil, !bytes.isEmpty else { return }
        guard link == .live else {
            // Held until the link is live, so nothing typed during Connecting/Reconnecting reorders or is lost.
            heldInput += bytes.prefix(max(Self.heldInputLimit - heldInput.count, 0))
            return
        }
        control?.sendInput(bytes, to: sessionID)
    }

    private func sendSize(columns: Int, rows: Int, force: Bool) {
        guard link == .live, exit == nil, columns > 0, rows > 0 else { return }
        if !force, let sentSize, sentSize == (columns, rows) { return }
        sentSize = (columns, rows)
        control?.resize(sessionID, columns: columns, rows: rows)
    }

    private func apply(_ update: SessionUpdate) {
        if update.removed == true {
            refresh(nil)
            return
        }
        session = session.applying(update)
        guard session.state == .exited else { return }
        if exit == nil {
            exit = Exit(code: session.exitCode, at: now())
        } else if exit?.code == nil {
            exit?.code = session.exitCode
        }
    }
}
