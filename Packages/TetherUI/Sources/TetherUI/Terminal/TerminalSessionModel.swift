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
    /// This client's device id as the host names it in `size_owner` (AD-8); `nil` when unknown (never pinned).
    var deviceID: String? { get }
}

extension TerminalSessionControl {
    public var deviceID: String? { nil }
}

/// One terminal window's state (R7): feeds the surface from the session's `Replay`/`Output`/snapshot, sends what
/// the owner types, sends the window's size (AD-8: resizing and focusing count as activity), and shows the
/// connection capsule and the exited footer (EXPERIENCE.md#connection-and-resume, #empty-and-error-states).
///
/// Size ownership (story 2.5, AD-8): while another device owns the session's size, the surface shows the owner's grid
/// pinned (letter-boxed, not reflowed) and this window sends no size; a keystroke or (Mac) focusing the window claims
/// the size first — `Resize` with the fitting size, then the input — so an idle or resuming client never takes it.
///
/// Resume (story 2.3): a lost link keeps the grid; after a 1 s grace the capsule says "Reconnecting…" with the
/// keystrokes queued meanwhile (256 bytes at most, Cancel discards them); the resumed stream continues the grid at
/// its offset and the queue is sent once, then input is live. Output the host could no longer replay is marked in
/// the grid ("── {n} lines not available ──"), never dropped silently.
@MainActor @Observable
public final class TerminalSessionModel {
    public enum LinkState: Equatable, Sendable {
        /// Attached, waiting for the first `Replay` (first open, or an app relaunch on its cached screen).
        case connecting
        case live
        /// The connection to the host dropped; the screen stays and keystrokes queue.
        case reconnecting
        /// The host does not answer after retries; the screen stays, input is off, the app keeps retrying.
        case offline
    }

    /// A transient capsule after a resume (2 s).
    public enum Notice: Equatable, Sendable {
        case resumed
        case trimmed

        public var text: String {
            switch self {
            case .resumed: "Resumed. Nothing was lost."
            case .trimmed: "Resumed. Some older output was trimmed."
            }
        }
    }

    /// The session's end, as the footer shows it.
    public struct Exit: Equatable, Sendable {
        public var code: Int32?
        /// When this device saw the session end; `nil` when it was already ended when first listed (TSP carries no
        /// `ended_at`, so the time is unknown rather than the moment this device learned it).
        public var at: Date?

        public init(code: Int32?, at: Date?) {
            self.code = code
            self.at = at
        }
    }

    /// UX timings (EXPERIENCE.md, connection and resume); tests shorten them.
    public struct Timing: Sendable {
        /// "Reconnecting…" shows only after this grace.
        public var grace: Duration
        /// How long a "Resumed…" capsule stays.
        public var notice: Duration
        /// A gap longer than this earns "Resumed. Nothing was lost." even with nothing replayed.
        public var longGap: TimeInterval

        public init(grace: Duration = .seconds(1), notice: Duration = .seconds(2), longGap: TimeInterval = 10) {
            self.grace = grace
            self.notice = notice
            self.longGap = longGap
        }

        public static let standard = Timing()
    }

    /// Most bytes queued while the link is not live (EXPERIENCE.md: queue capped at 256 bytes).
    public static let heldInputLimit = 256

    public let sessionID: WireID
    /// The host's display name, for "Connecting to {host}…".
    public let hostName: String
    public private(set) var session: SessionInfo
    public private(set) var link: LinkState = .connecting
    public private(set) var exit: Exit?
    /// The transient "Resumed…" capsule, if one is showing.
    public private(set) var notice: Notice?
    /// The 1 s grace passed: "Reconnecting…" may show.
    public private(set) var reconnectingVisible = false
    /// Keystrokes waiting for the link ("3 keys queued").
    public private(set) var queuedKeys = 0
    /// The grid shows a cached screen from before the app was relaunched (dimmed until live).
    public private(set) var showsCachedScreen = false
    /// A paste of more than 5 lines waiting for the owner's confirmation (story 2.4).
    public private(set) var pendingPaste: PasteText?
    /// Output arrived while the owner was scrolled up: the "↓ New output" pill shows.
    public private(set) var newOutputBelow = false
    /// The last line the owner submitted that the screen echoed (the VoiceOver summary); memory only.
    public private(set) var lastCommand: String?
    @ObservationIgnored public let surface: any TerminalSurface
    /// Input was refused (queue full, or the host offline): the app plays a warning haptic.
    @ObservationIgnored public var onInputRefused: (@MainActor () -> Void)?
    /// Every host byte the terminal draws, with its offset; a `SnapshotBegin` reports its `snap_seq` with no bytes
    /// (DEBUG transcript in the iOS e2e).
    @ObservationIgnored public var onHostBytes: (@MainActor (_ seq: UInt64, _ bytes: Data, _ snapshot: Bool) -> Void)?
    /// The first frame after a (re)attach: `(path, replayed bytes)`, for the resume metrics.
    @ObservationIgnored public var onFirstFrame: (@MainActor (ClientMetrics.Path, Int) -> Void)?

    @ObservationIgnored private weak var control: (any TerminalSessionControl)?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private var isOpen = false
    /// The size the host last got from this window, to skip repeats of the same size.
    @ObservationIgnored private var sentSize: (columns: Int, rows: Int)?
    /// Story 2.7: a display change (a fold, an unfold, the hinge posture) resizes the view several times in a row; with
    /// a settle interval the size goes to the host once, that long after the last change. `nil` (the Mac) sends each
    /// change at once.
    @ObservationIgnored public var resizeSettle: Duration?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    /// Until when a pending size waits past the settle: the software keyboard hides during a display swap and comes
    /// back later than the settle, so the keyboard-less grid would reach the PTY and then the old one again.
    @ObservationIgnored private var holdUntil: ContinuousClock.Instant?
    /// Typed while the link was not live; sent, in order, once it is.
    @ObservationIgnored private var heldInput: [UInt8] = []
    @ObservationIgnored private var lostAt: Date?
    @ObservationIgnored private var graceTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    /// A gap was marked during the resume in progress.
    @ObservationIgnored private var trimmedThisResume = false
    @ObservationIgnored private var snapshotThisResume = false
    @ObservationIgnored private var replayedThisResume = 0
    /// Waiting for the first frame of a (re)attach.
    @ObservationIgnored private var awaitingFirstFrame = false
    /// Output since the owner's last input ("Read new output"); memory only.
    @ObservationIgnored private var outputSinceInput = TerminalOutputLog()
    @ObservationIgnored private var typedLine = TypedLine()
    /// Exclusive offset of the host output drawn so far.
    @ObservationIgnored public private(set) var offset: UInt64 = 0
    /// Line feeds in the output below `offset`.
    @ObservationIgnored public private(set) var lineFeeds: UInt64 = 0
    /// Bytes drawn since the last reset point, for the relaunch cache (`TerminalScreenCache`).
    @ObservationIgnored private var drawn = Data()
    @ObservationIgnored private var drawnExact = true
    /// The cache this window was restored from (cursor to attach from), until the first frame.
    @ObservationIgnored public private(set) var restoredCursor: UInt64?

    public init(session: SessionInfo, surface: any TerminalSurface, control: any TerminalSessionControl,
                hostName: String = "the host", cached: TerminalScreenCache? = nil, timing: Timing = .standard,
                now: @escaping @MainActor () -> Date = { Date() }) {
        sessionID = session.sessionID
        self.hostName = hostName
        self.session = session
        self.surface = surface
        self.control = control
        self.timing = timing
        self.now = now
        if session.state == .exited {
            exit = Exit(code: session.exitCode, at: nil)
        }
        syncGrid()
        if let cached, cached.session.sessionID == session.sessionID {
            // The last screen at once, dimmed under "Connecting to {host}…" (AC7).
            surface.feedHistory(Array(cached.bytes))
            showsCachedScreen = true
            drawn = cached.bytes
            drawnExact = cached.exact
            if cached.exact {
                offset = cached.cursor
                lineFeeds = cached.lineFeeds
                restoredCursor = cached.cursor
            }
        }
    }

    /// The window title: the session's name, else its working directory.
    public var title: String {
        session.displayTitle
    }

    /// "Exited with status 1 at 14:02" once the session has ended.
    /// The host no longer holds this ended session's output (`session.not_found` on `Attach`, after a host restart):
    /// one sentence for the empty terminal, instead of a blank grid. `nil` while the output is (or may be) replayed.
    public private(set) var unavailableOutputText: String?

    public var footerText: String? {
        guard let exit else { return nil }
        guard let at = exit.at else {
            if let code = exit.code { return "Exited with status \(code)" }
            return session.exitReason == .hostRestarted ? "Ended when \(hostName) restarted" : "Exited"
        }
        let time = at.formatted(date: .omitted, time: .shortened)
        if let code = exit.code {
            return "Exited with status \(code) at \(time)"
        }
        return "Exited at \(time)"
    }

    /// The capsule over the terminal's top edge; `nil` when the link is normal (EXPERIENCE.md: normal means no
    /// chrome at all).
    public var capsuleText: String? {
        switch link {
        case .live: notice?.text
        case .connecting: "Connecting to \(hostName)…"
        case .reconnecting: reconnectingVisible ? "Reconnecting…" : nil
        case .offline: "\(hostName) is asleep or offline. Tether reconnects when it's back."
        }
    }

    /// "3 keys queued", while keystrokes wait for the link.
    public var queuedText: String? {
        guard queuedKeys > 0, link != .live else { return nil }
        return queuedKeys == 1 ? "1 key queued" : "\(queuedKeys) keys queued"
    }

    // MARK: - Window lifecycle

    /// The window opened: wire the surface and attach.
    public func open() {
        guard !isOpen else { return }
        isOpen = true
        surface.onInput = { [weak self] bytes in self?.typed(bytes) }
        surface.onResize = { [weak self] columns, rows in self?.viewResized(columns: columns, rows: rows) }
        surface.onPasteRequest = { [weak self] text in self?.requestPaste(text) }
        surface.onScrolledAwayChange = { [weak self] away in
            if !away { self?.newOutputBelow = false }
        }
        control?.attach(self)
    }

    /// The window closed: detach; the session keeps running (R7 AC3).
    public func close() {
        guard isOpen else { return }
        isOpen = false
        clearQueue()
        surface.onInput = nil
        surface.onResize = nil
        surface.onPasteRequest = nil
        surface.onScrolledAwayChange = nil
        pendingPaste = nil
        graceTask?.cancel()
        noticeTask?.cancel()
        settleTask?.cancel()
        settleTask = nil
        control?.detach(self)
    }

    /// The window became key: focusing counts as activity, so the host gets this window's size again (AD-8).
    public func focused() {
        guard link == .live else { return }
        claimSize()
    }

    /// This client owns the session's size: nobody does yet, the host named this device, or the device is unknown.
    public var isSizeOwner: Bool {
        guard let me = control?.deviceID, let owner = session.sizeOwner else { return true }
        return owner == me
    }

    /// ⌘K: clears the local view only.
    public func clearLocalView() {
        surface.clearLocalView()
    }

    /// Copy output: the scrollback and the screen as text.
    public func outputText() -> String {
        surface.text()
    }

    // MARK: - Paste and scrolling (story 2.4)

    /// The owner pasted `text` (accessory bar, edit menu, ⌘V): more than 5 lines wait for `confirmPaste()`; the rest
    /// is sent at once, bracketed when the program asked for it, through the same path as typing (queued while the
    /// link is down, within the queue's cap).
    public func requestPaste(_ text: String) {
        guard exit == nil else { return }
        let paste = PasteText(text)
        guard paste.lineCount > 0 else { return }
        if paste.needsConfirmation {
            pendingPaste = paste
        } else {
            surface.paste(text: paste.text)
        }
    }

    /// "Paste" in the confirmation.
    public func confirmPaste() {
        guard let paste = pendingPaste else { return }
        pendingPaste = nil
        surface.paste(text: paste.text)
    }

    /// "Cancel" in the confirmation: nothing is sent.
    public func cancelPaste() {
        pendingPaste = nil
    }

    /// The "↓ New output" pill: back to the live bottom.
    public func jumpToLive() {
        surface.scrollToLive()
        newOutputBelow = false
    }

    // MARK: - VoiceOver (EXPERIENCE.md#accessibility-floor)

    /// "{session}, {status}, last command {command}".
    public var accessibilitySummary: String {
        var parts = [title, statusText]
        if let lastCommand { parts.append("last command \(lastCommand)") }
        return parts.joined(separator: ", ")
    }

    private var statusText: String {
        if let exit { return exit.code.map { "exited with status \($0)" } ?? "exited" }
        switch link {
        case .live: return "running"
        case .connecting: return "connecting"
        case .reconnecting: return "reconnecting"
        case .offline: return "\(hostName) offline"
        }
    }

    /// "Read new output": the output since the owner's last input, at most 40 lines, with what was skipped.
    public var newOutputReadout: String {
        outputSinceInput.announcement
    }

    /// The screen and scrollback as plain lines (the Lines rotor).
    public func screenLines() -> [String] {
        TerminalPlainText.lines(Array(surface.text().utf8))
    }

    /// "Read screen": the visible rows.
    public var screenReadout: String {
        let lines = screenLines().suffix(max(surface.size.rows, 1))
        return lines.isEmpty ? "The screen is empty." : lines.joined(separator: "\n")
    }

    /// Cancel in the capsule: the queued keystrokes are discarded.
    public func cancelQueue() {
        clearQueue()
    }

    /// The screen to keep on disk while the app is in the background (`nil` before anything was drawn).
    public func cacheRecord(hostID: String) -> TerminalScreenCache? {
        guard !drawn.isEmpty else { return nil }
        return TerminalScreenCache(hostID: hostID, session: session, cursor: offset, lineFeeds: lineFeeds,
                                   exact: drawnExact, bytes: drawn)
    }

    // MARK: - From the host link

    /// The link is about to send `Attach` from 0 again (first attach, or the Mac's reattach): the grid restarts.
    public func willAttach() {
        willAttach(from: nil)
    }

    /// The link is about to send `Attach` from `cursor` (an exact cached screen) or from 0 (`nil`: the grid restarts).
    public func willAttach(from cursor: UInt64?) {
        if cursor == nil {
            surface.reset()
            offset = 0
            lineFeeds = 0
            drawn = Data()
            drawnExact = true
            restoredCursor = nil
        }
        sentSize = nil
        if link != .reconnecting && link != .offline { link = .connecting }
        awaitingFirstFrame = true
    }

    /// The connection came back and this terminal rides `Hello.resume`: the grid stays; the replay continues it.
    public func resuming() {
        awaitingFirstFrame = true
    }

    /// The connection to the host dropped: the screen stays, keystrokes queue, the capsule waits out the grace.
    public func connectionLost() {
        guard link != .reconnecting, link != .offline else { return }
        link = .reconnecting
        lostAt = now()
        trimmedThisResume = false
        snapshotThisResume = false
        replayedThisResume = 0
        notice = nil
        startGrace()
    }

    /// The host stopped answering (true) or is being retried again (false).
    public func hostUnreachable(_ unreachable: Bool) {
        if unreachable {
            guard link != .live else { return }
            if lostAt == nil { lostAt = now() }
            link = .offline
            // Input is off while the host is away; what was queued would be stale by the time it answers.
            clearQueue()
        } else if link == .offline {
            link = .reconnecting
        }
    }

    /// The host's current record of the session (from `Welcome` or `SessionList`); `nil` when it is gone.
    public func refresh(_ info: SessionInfo?) {
        guard let info else {
            if exit == nil { exit = Exit(code: nil, at: now()) }
            hostAnsweredForEndedSession()
            return
        }
        session = info
        syncGrid()
        if info.state == .exited {
            // Listed as ended: when it ended is unknown here.
            if exit == nil { exit = Exit(code: info.exitCode, at: nil) }
            hostAnsweredForEndedSession()
        }
    }

    /// The host answered (this record came in `Welcome` or `SessionList`) for a session that has ended: no output
    /// will ever make the link live, so "Reconnecting…" or "offline" ends here, under the "Exited" footer.
    /// Only a lost link: `.connecting` (first open, relaunch) still has its attach to come, which may resume from the
    /// cached screen's cursor; `includingConnecting` once the host has refused that attach (`session.not_found`).
    private func hostAnsweredForEndedSession(includingConnecting: Bool = false) {
        guard link == .reconnecting || link == .offline || (includingConnecting && link == .connecting) else { return }
        link = .live
        graceTask?.cancel()
        reconnectingVisible = false
        lostAt = nil
        // An ended session takes no input: what was queued while away is dropped.
        clearQueue()
    }

    /// One event of this session.
    public func receive(_ event: ClientEvent) {
        switch event {
        case .replay(let id, let seq, let bytes) where id == sessionID:
            replayedThisResume += bytes.count
            draw(seq: seq, bytes: bytes, history: true)
            becameLive(path: snapshotThisResume ? .snapshot : .replay)
        case .output(let id, let seq, let bytes) where id == sessionID:
            draw(seq: seq, bytes: bytes, history: false)
            becameLive(path: snapshotThisResume ? .snapshot : .replay)
        case .snapshotBegin(let begin) where begin.sessionID == sessionID:
            snapshotBegan(begin)
        case .snapshotChunk(let id, let bytes) where id == sessionID:
            surface.feedHistory(Array(bytes))
            keep(bytes)
        case .sessionUpdate(let update) where update.sessionID == sessionID:
            apply(update)
        case .error(let error) where error.ref == sessionID.string && error.code == TetherError.sessionNotFound.wireCode:
            // The host refused the attach: it answered, and no output will ever come, `.connecting` included.
            if exit == nil { exit = Exit(code: nil, at: now()) }
            if session.state == .exited, offset == 0 {
                unavailableOutputText = session.exitReason == .hostRestarted
                    ? "This session ended when \(hostName) restarted; its output is no longer available."
                    : "This session's output is no longer available on \(hostName)."
            }
            hostAnsweredForEndedSession(includingConnecting: true)
        default:
            break
        }
    }

    // MARK: - Private

    private func draw(seq: UInt64, bytes: Data, history: Bool) {
        guard !bytes.isEmpty else { return }
        if surface.isScrolledAway { newOutputBelow = true }
        if history { surface.feedHistory(Array(bytes)) } else { surface.feed(Array(bytes)) }
        outputSinceInput.append(bytes)
        onHostBytes?(seq, bytes, false)
        offset = seq + UInt64(bytes.count)
        lineFeeds += UInt64(bytes.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) })
        keep(bytes)
    }

    /// Keeps what was drawn for the relaunch cache; past the limit only a tail stays (shown, not resumed from).
    private func keep(_ bytes: Data) {
        drawn.append(bytes)
        if drawn.count > TerminalScreenCache.limit {
            drawnExact = false
            var tail = drawn.suffix(TerminalScreenCache.limit / 2)
            if let newline = tail.firstIndex(of: 0x0A) { tail = tail[(newline + 1)...] }
            drawn = Data(tail)
        }
    }

    /// A repaint replaces what this window has not seen. A window that already shows output keeps it and gets a gap
    /// marker first; a fresh window simply resets.
    private func snapshotBegan(_ begin: SnapshotBegin) {
        onHostBytes?(begin.snapSeq, Data(), true)
        snapshotThisResume = true
        if drawn.isEmpty {
            surface.reset()
        } else {
            let missing = begin.lineFeeds.flatMap { $0 > lineFeeds ? $0 - lineFeeds : nil }
            let marker = Self.gapMarker(lines: missing)
            // Back to the normal screen, the marker on its own line, then enough new lines to push the visible rows
            // into the scrollback: the repaint clears the screen, the marker stays just above it.
            var bytes = Array("\u{1b}[?1049l\u{1b}[r\u{1b}[0m\r\n\u{1b}[2m\(marker)\u{1b}[0m\r\n".utf8)
            bytes += Array(repeating: 0x0A, count: max(surface.size.rows, 1))
            surface.feedHistory(bytes)
            trimmedThisResume = true
        }
        drawn = Data()
        drawnExact = true
        offset = begin.snapSeq
        if let total = begin.lineFeeds { lineFeeds = total }
    }

    /// "── {n} lines not available ──"; without a count (an older host, or a host that restarted), a plain marker.
    public static func gapMarker(lines: UInt64?) -> String {
        guard let lines, lines > 0 else { return "── Earlier output not available ──" }
        return lines == 1 ? "── 1 line not available ──" : "── \(lines) lines not available ──"
    }

    private func becameLive(path: ClientMetrics.Path) {
        if awaitingFirstFrame {
            awaitingFirstFrame = false
            onFirstFrame?(path, replayedThisResume)
        }
        guard link != .live else { return }
        let wasDown = link == .reconnecting || link == .offline
        link = .live
        showsCachedScreen = false
        restoredCursor = nil
        graceTask?.cancel()
        reconnectingVisible = false
        if wasDown {
            let gap = lostAt.map { now().timeIntervalSince($0) } ?? 0
            if trimmedThisResume {
                show(.trimmed)
            } else if replayedThisResume > 0 || gap > timing.longGap {
                show(.resumed)
            }
        }
        lostAt = nil
        replayedThisResume = 0
        snapshotThisResume = false
        // Another device's size stays until this one acts: resuming is not activity (AD-8).
        if isSizeOwner {
            let size = surface.fittingSize
            sendSize(columns: size.columns, rows: size.rows, force: true)
        }
        if !heldInput.isEmpty {
            let held = heldInput
            clearQueue()
            if !isSizeOwner { claimSize() }
            control?.sendInput(held, to: sessionID)
        }
    }

    private func show(_ notice: Notice) {
        self.notice = notice
        noticeTask?.cancel()
        let duration = timing.notice
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    private func startGrace() {
        graceTask?.cancel()
        guard timing.grace > .zero else {
            reconnectingVisible = true
            return
        }
        reconnectingVisible = false
        let grace = timing.grace
        graceTask = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self, self.link == .reconnecting else { return }
            self.reconnectingVisible = true
        }
    }

    private func typed(_ bytes: [UInt8]) {
        guard exit == nil, !bytes.isEmpty else { return }
        noteInput(bytes)
        switch link {
        case .live:
            // A size still settling (story 2.7) goes ahead of the keystroke too, so the program reads it at that size.
            if !isSizeOwner || settleTask != nil { claimSize() }
            control?.sendInput(bytes, to: sessionID)
        case .offline:
            onInputRefused?()
        case .connecting, .reconnecting:
            // Queued in order until the link is live; over the cap the keystroke is refused, never cut.
            guard heldInput.count + bytes.count <= Self.heldInputLimit else {
                onInputRefused?()
                return
            }
            heldInput += bytes
            queuedKeys += 1
        }
    }

    /// What the owner typed starts a new "Read new output" window; a submitted line becomes the summary's last
    /// command only if the screen echoed it (a password typed without echo is never read out).
    private func noteInput(_ bytes: [UInt8]) {
        outputSinceInput.reset()
        let submitted = typedLine.consume(bytes)
        guard let line = submitted.last else { return }
        let screen = screenLines().suffix(max(surface.size.rows, 1))
        if screen.contains(where: { $0.contains(line) }) { lastCommand = line }
    }

    private func clearQueue() {
        heldInput = []
        queuedKeys = 0
    }

    /// The surface's fitting size changed: sent only while this client owns the size; a non-owner keeps it for its
    /// next claim.
    private func viewResized(columns: Int, rows: Int) {
        guard isSizeOwner else { return }
        guard resizeSettle != nil else {
            sendSize(columns: columns, rows: rows, force: false)
            return
        }
        scheduleSettledSize()
    }

    /// A pending size waits at least `duration` from now (the software keyboard is going away and is expected back).
    public func holdResize(for duration: Duration) {
        holdUntil = ContinuousClock.now + duration
        if settleTask != nil { scheduleSettledSize() }
    }

    /// The keyboard is back (or is staying away): a pending size goes after the usual settle.
    public func releaseResizeHold() {
        holdUntil = nil
        if settleTask != nil { scheduleSettledSize() }
    }

    private func scheduleSettledSize() {
        guard let settle = resizeSettle else { return }
        let now = ContinuousClock.now
        let held = holdUntil.map { $0 > now ? now.duration(to: $0) : .zero } ?? .zero
        let wait = max(settle, held)
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self, self.isSizeOwner else { return }
            self.settleTask = nil
            self.holdUntil = nil
            let size = self.surface.fittingSize
            self.sendSize(columns: size.columns, rows: size.rows, force: false)
        }
    }

    /// AD-8: this client acts, so it takes the size — `Resize` with the size its view holds goes ahead of the input
    /// (the input lane keeps them in order), and the grid follows the view at once instead of waiting for the echo.
    private func claimSize() {
        settleTask?.cancel()
        settleTask = nil
        holdUntil = nil
        let size = surface.fittingSize
        sendSize(columns: size.columns, rows: size.rows, force: true)
        guard link == .live, exit == nil, let me = control?.deviceID, session.sizeOwner != me else { return }
        session.sizeOwner = me
        syncGrid()
    }

    /// Pins the surface to the owner's grid while another device owns the size; frees it otherwise.
    private func syncGrid() {
        let grid: (columns: Int, rows: Int)? = isSizeOwner ? nil : (Int(session.cols), Int(session.rows))
        let current = surface.pinnedGrid
        if let grid, let current, grid == current { return }
        if grid == nil, current == nil { return }
        surface.pinnedGrid = grid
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
        syncGrid()
        guard session.state == .exited else { return }
        if exit == nil {
            exit = Exit(code: session.exitCode, at: now())
        } else if exit?.code == nil {
            exit?.code = session.exitCode
        }
    }
}

#if os(iOS)
extension TerminalSessionModel: TerminalAccessibilityReader {
    public var summary: String { accessibilitySummary }
    public func lines() -> [String] { screenLines() }
    public func newOutputAnnouncement() -> String { newOutputReadout }
    public func screenAnnouncement() -> String { screenReadout }
}
#endif
