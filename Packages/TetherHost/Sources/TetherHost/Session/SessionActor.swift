#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
#if canImport(os)
import os
#endif
import TetherCore

/// One session (AD-14): owns its PTY child, its output ring, its journal and its screen model.
///
/// - Output is numbered by `out_seq` from 0, appended to the ring (`OutputRing`), the journal and the screen
///   model, then handed to every tap — all in one actor turn, so `snapshot()` is consistent with the ring head.
/// - Exit is recorded only after the child has exited **and** the reader has reached EOF (or 1 s after the exit,
///   when something else still holds the terminal open), so the journal holds every byte that was read.
/// - Attach (story 1.5): `attachStart(from:)` decides replay or snapshot in one turn; an attachment then pulls
///   windows with `read(from:maxBytes:)` and parks in `waitForOutput(beyond:)`, so the ring is the only buffer.
/// - Input: one `InputCursor` per device (`acceptInput`), kept across reconnects (TSP §8).
/// - Every state, title and size change is reported through `onChange` as a `SessionUpdate` delta.
/// - Size ownership (AD-8, story 2.5): the device that last sent `Input` or `Resize` owns the size, and the PTY takes
///   the size that device last asked for. A change of owner is reported after the size it brings; nothing changes
///   when the owner detaches.
/// - Agent state (E03 story 1): `applyAgentEvent(_:)` folds normalized events through an `AgentStateMachine`; the PTY
///   exit folds to `done`. While `working`, one timer marks the session hook-silent after the `host.json` threshold.
public actor SessionActor {
    public nonisolated let id: WireID
    /// Child pid (also its process group).
    public nonisolated let pid: pid_t

    /// Grace between the child's exit and closing a reader that has not reached EOF.
    static let exitReadGrace: Duration = .seconds(1)
    /// Grace between `SIGHUP` and `SIGKILL` on shutdown.
    static let shutdownGrace: Duration = .seconds(2)
    /// Chunks a tap buffers for a slow consumer before it is dropped (its stream finishes).
    public static let tapBufferLimit = 512
    /// Widest terminal the host applies (TSP §6): a larger `cols` is clamped, so a peer cannot make the headless
    /// screen allocate 65535×65535 cells.
    public static let maxColumns: UInt16 = 1000
    /// Tallest terminal the host applies (TSP §6).
    public static let maxRows: UInt16 = 500

    /// `cols`×`rows` clamped to `1...maxColumns` × `1...maxRows`.
    public static func clampedSize(cols: UInt16, rows: UInt16) -> (cols: UInt16, rows: UInt16) {
        (min(max(cols, 1), maxColumns), min(max(rows, 1), maxRows))
    }

    private let pty: PTYProcess
    private let storage: HostStorage
    private let screen: SwiftTermScreenModel
    private let flushInterval: Duration
    private let clock: @Sendable () -> Date
    private let onChange: @Sendable (SessionUpdate) -> Void
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "session")

    private var meta: SessionMeta
    private var ring: OutputRing
    /// Line feeds in all output so far (offset 0 to the head), carried by snapshots (TSP §8).
    private var lineFeeds: UInt64 = 0
    private var journal: JournalWriter?
    private(set) var phase: SessionPhase = .starting
    /// Every phase the session went through, in order (tests assert `starting` → `running`).
    private(set) var phaseHistory: [SessionPhase] = [.starting]

    private var taps: [UUID: AsyncStream<OutputChunk>.Continuation] = [:]
    private var processStatus: PTYExitStatus?
    private var readerFinished = false
    private var finalized = false
    private var shuttingDown = false
    private var flushTask: Task<Void, Never>?
    private var graceTask: Task<Void, Never>?
    private var exitWaiters: [CheckedContinuation<SessionPhase, Never>] = []
    private var outputWaiters: [UUID: (beyond: UInt64, continuation: CheckedContinuation<Bool, Never>)] = [:]
    private var inputCursors: [String: InputCursor] = [:]
    /// The device whose size the PTY has (AD-8); `nil` until the first `Input` or `Resize`.
    private var sizeOwner: String?
    /// The size each device last asked for, applied when its input makes it the owner again.
    private var requestedSizes: [String: (cols: UInt16, rows: UInt16)] = [:]
    private var killRequested = false
    private var killTask: Task<Void, Never>?
    /// The title the program set, else the name given at creation.
    private var name: String?
    /// The name the session was created with, kept when the program sets a title: `SessionRestart` reuses it.
    private let launchName: String?
    /// `nil` until the first agent event: the session is listed without `agent_state` ("Shell").
    private var agent: AgentStateMachine?
    private var agentKind: AgentKind?
    private var hookSilent = false
    private var silenceTask: Task<Void, Never>?
    private let hookSilentInterval: Duration

    /// Writes the session's folder files and takes ownership of a spawned child. Call `start()` next.
    init(meta: SessionMeta, pty: PTYProcess, storage: HostStorage, settings: HostSettings, flushInterval: Duration,
         clock: @escaping @Sendable () -> Date, name: String? = nil,
         onChange: @escaping @Sendable (SessionUpdate) -> Void = { _ in }) throws(HostSessionError) {
        id = meta.sessionID
        self.name = name
        self.launchName = name
        self.onChange = onChange
        pid = pty.pid
        self.meta = meta
        self.pty = pty
        self.storage = storage
        self.flushInterval = flushInterval
        self.clock = clock
        ring = OutputRing(capacity: settings.effectiveRingBytes)
        hookSilentInterval = settings.hookSilentInterval
        screen = SwiftTermScreenModel(columns: Int(meta.cols), rows: Int(meta.rows))
        journal = try JournalWriter(url: storage.journalURL(meta.sessionID), cap: settings.effectiveJournalCapBytes)
        try storage.writeMeta(meta)
    }

    /// Starts consuming output and watching for the child's exit.
    func start() {
        let output = pty.output
        let pty = pty
        Task {
            for await chunk in output {
                self.ingest(chunk)
            }
            self.readerDidFinish()
        }
        Task {
            let status = await pty.waitForExit()
            self.processDidExit(status)
        }
    }

    // MARK: - Public API

    /// The session as listed on the wire.
    public var info: SessionInfo {
        var info = meta.info
        info.state = phase.wireState
        info.outSeq = ring.headSeq
        info.name = name
        info.agentKind = agentKind
        info.agentState = agent?.state
        info.hookSilent = hookSilent ? true : nil
        info.sizeOwner = sizeOwner
        if case .exited(let reason, let code) = phase {
            info.exitReason = reason
            info.exitCode = code
        }
        return info
    }

    /// What `SessionRestart` runs again: the command as launched, its directory and its listed name.
    public var launchCommand: (argv: [String], cwd: String?, name: String?) {
        (meta.argv, meta.cwd, launchName)
    }

    /// Output head: exclusive end of the bytes produced so far.
    public var outSeq: UInt64 { ring.headSeq }

    /// The agent state, `nil` until the first agent event.
    public var agentState: AgentStateName? { agent?.state }

    /// Whether the session is marked hook-silent.
    public var isHookSilent: Bool { hookSilent }

    /// Folds one normalized agent event (`docs/contracts/agent-events-v1.md` §3) and reports what changed through
    /// `onChange`. Returns false, changing nothing, once the PTY has exited: the session is no longer hosted.
    @discardableResult
    public func applyAgentEvent(_ event: AgentEvent) -> Bool {
        guard !finalized, processStatus == nil else { return false }
        var update = SessionUpdate(sessionID: id)
        var changed = false
        if agentKind != event.agentKind {
            agentKind = event.agentKind
            update.agentKind = event.agentKind
            changed = true
        }
        var machine = agent ?? AgentStateMachine()
        let isFirst = agent == nil
        let next = machine.apply(event.kind)
        agent = machine
        if next != nil || isFirst {
            update.agentState = machine.state
            changed = true
        }
        if hookSilent {
            hookSilent = false
            update.hookSilent = false
            changed = true
        }
        armSilenceTimer()
        if changed { onChange(update) }
        return true
    }

    /// The `ApprovalBroker` resolved this session's last pending Approval as approved or denied: the agent leaves
    /// `waiting_for_approval` for `working` (a `SessionUpdate`, and the hook-silent timer arms as for any `working`).
    public func approvalAnswered() {
        guard !finalized, processStatus == nil, var machine = agent, machine.approvalAnswered() != nil else { return }
        agent = machine
        armSilenceTimer()
        onChange(SessionUpdate(sessionID: id, agentState: machine.state))
    }

    /// Sends bytes to the child's terminal.
    public func write(_ data: Data) throws(HostSessionError) {
        guard !finalized, !shuttingDown else { throw .sessionExited }
        pty.write(data)
    }

    /// A `Resize` from `device` (AD-8): the device owns the size from now on and the PTY takes it. `nil` (the
    /// host's own callers) resizes without touching ownership.
    public func resize(cols: UInt16, rows: UInt16, device: String?) {
        guard cols > 0, rows > 0, !finalized, !shuttingDown else { return }
        let size = Self.clampedSize(cols: cols, rows: rows)
        guard let device else {
            resize(cols: size.cols, rows: size.rows)
            return
        }
        requestedSizes[device] = size
        resize(cols: size.cols, rows: size.rows)
        claimSize(device)
    }

    /// `device` sent input (AD-8): it owns the size, and the PTY takes the size it last asked for, if it ever did.
    private func claimSize(_ device: String) {
        guard sizeOwner != device, !finalized, !shuttingDown else { return }
        if let size = requestedSizes[device] {
            resize(cols: size.cols, rows: size.rows)
        }
        sizeOwner = device
        onChange(SessionUpdate(sessionID: id, sizeOwner: device))
    }

    /// Resizes the terminal and the screen model, clamped to `maxColumns`×`maxRows`.
    public func resize(cols: UInt16, rows: UInt16) {
        guard cols > 0, rows > 0, !finalized, !shuttingDown else { return }
        let (cols, rows) = Self.clampedSize(cols: cols, rows: rows)
        pty.resize(cols: cols, rows: rows)
        screen.resize(columns: Int(cols), rows: Int(rows))
        guard (meta.cols, meta.rows) != (cols, rows) else { return }
        meta.cols = cols
        meta.rows = rows
        writeMeta()
        onChange(SessionUpdate(sessionID: id, cols: cols, rows: rows))
    }

    /// Live output from now on, each chunk with its `out_seq`. `startSeq` is the offset of the first byte the
    /// stream will carry. The stream finishes when the session exits.
    ///
    /// A consumer that falls `bufferLimit` chunks behind is dropped: its stream finishes and it must re-attach
    /// through `attachStart(from:)` (replay or snapshot). Host memory per tap stays bounded.
    public func tap(bufferLimit: Int = SessionActor.tapBufferLimit) -> (startSeq: UInt64, stream: AsyncStream<OutputChunk>) {
        let (stream, continuation) = AsyncStream.makeStream(of: OutputChunk.self,
                                                            bufferingPolicy: .bufferingOldest(max(bufferLimit, 1)))
        guard !finalized else {
            continuation.finish()
            return (ring.headSeq, stream)
        }
        let key = UUID()
        taps[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeTap(key) }
        }
        return (ring.headSeq, stream)
    }

    /// The ring's bytes from `from` to the head, or `nil` when `from` has left the ring (snapshot instead).
    public func replay(from: UInt64) -> Data? {
        ring.bytes(from: from)
    }

    /// At most `maxBytes` of the ring from `from`; empty at the head, `nil` when `from` has left the ring
    /// (or is ahead of the head).
    public func read(from: UInt64, maxBytes: Int) -> Data? {
        guard let bytes = ring.bytes(from: from) else { return nil }
        return bytes.count <= maxBytes ? bytes : Data(bytes.prefix(maxBytes))
    }

    /// How an attachment from `from` starts, decided in one turn with the live start offset:
    /// replay from `from` up to the current head, or a snapshot at the current head (TSP §8).
    public func attachStart(from: UInt64) -> AttachStart {
        switch ring.decision(from: from) {
        case .replay(let start): .replay(from: start, head: ring.headSeq)
        case .snapshot: .snapshot(snapshot())
        }
    }

    /// Waits until the head passes `seq`: `true` once it has (also after exit, while bytes remain), `false` when
    /// the session is final and nothing lies beyond `seq`, or when the calling task is cancelled.
    public func waitForOutput(beyond seq: UInt64) async -> Bool {
        if ring.headSeq > seq { return true }
        if finalized { return false }
        let key = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    outputWaiters[key] = (seq, continuation)
                }
            }
        } onCancel: {
            Task { await self.cancelOutputWaiter(key) }
        }
    }

    /// Applies one `Input` chunk from `device` through that device's cursor and writes the new bytes to the PTY.
    /// Returns the decision and the cursor afterwards (the `InputAck` value). A device without a cursor starts at 0.
    public func acceptInput(device: String, seq: UInt64, bytes: Data) -> (decision: InputDecision, inNext: UInt64) {
        claimSize(device)
        var cursor = inputCursors[device] ?? InputCursor()
        let decision = cursor.accept(seq: seq, bytes: bytes)
        inputCursors[device] = cursor
        if case .apply(let data) = decision, !finalized, !shuttingDown {
            pty.write(data)
        }
        return (decision, cursor.nextInSeq)
    }

    /// The device's input cursor, seeded with `seed` only when the device has none yet (TSP §8: the host's cursor
    /// wins).
    public func inputCursor(device: String, seed: UInt64) -> UInt64 {
        if let cursor = inputCursors[device] { return cursor.nextInSeq }
        inputCursors[device] = InputCursor(nextInSeq: seed)
        return seed
    }

    /// Live taps (tests).
    var tapCount: Int { taps.count }

    /// The device's input cursor, if it has one.
    func inputCursorValue(device: String) -> UInt64? {
        inputCursors[device]?.nextInSeq
    }

    /// `SessionKill`: `SIGHUP` to the child's process group, reading on, then `SIGKILL` after `grace` if the child
    /// is still alive. The session exits with `exit_reason` `killed`.
    public func kill(grace: Duration) {
        guard !finalized, !shuttingDown, !killRequested, processStatus == nil else { return }
        killRequested = true
        pty.signal(SIGHUP)
        killTask = Task {
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled else { return }
            self.killAfterGrace()
        }
    }

    /// Oldest offset still in the ring, and the head.
    public var ringWindow: (oldest: UInt64, head: UInt64) {
        (ring.oldestSeq, ring.headSeq)
    }

    /// A VT repaint of the current screen at `snapSeq` = the current head.
    public func snapshot() -> ScreenSnapshot {
        ScreenSnapshot(snapSeq: ring.headSeq, cols: UInt16(clamping: screen.columns),
                       rows: UInt16(clamping: screen.rows), repaint: screen.repaint(), lineFeeds: lineFeeds)
    }

    /// The screen model's current contents at the current head, taken in the same turn.
    func screenState() -> (snapSeq: UInt64, dump: ScreenDump) {
        (ring.headSeq, screen.screenDump())
    }

    /// Waits until the session has exited and its journal and meta are final; returns the exit phase.
    public func waitForExit() async -> SessionPhase {
        if finalized { return phase }
        return await withCheckedContinuation { exitWaiters.append($0) }
    }

    /// Graceful teardown on host shutdown: flush the journal and write meta, hang up, wait up to 2 s, then
    /// `SIGKILL`; reap; flush what arrived meanwhile.
    /// `meta.json` keeps its `running` state, so the next host start treats it like a crash: `host_restarted`.
    func shutdown() async {
        guard !finalized else { return }
        if processStatus != nil || pty.exitStatus != nil {
            // The child already exited on its own and the reader is draining: keep its real exit status.
            pty.closeReader()
        } else if !shuttingDown {
            shuttingDown = true
            // Flush and record what was read so far before hanging up; later bytes are flushed in finalize().
            flushJournal()
            meta.outSeq = ring.headSeq
            writeMeta()
            pty.hangUp()
            let deadline = ContinuousClock.now + Self.shutdownGrace
            while processStatus == nil && pty.exitStatus == nil && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            if pty.exitStatus == nil {
                logger.notice("session \(self.id.string, privacy: .public): no exit after SIGHUP, sending SIGKILL")
                pty.signal(SIGKILL)
            }
        }
        _ = await waitForExit()
    }

    // MARK: - Internals

    private func ingest(_ chunk: Data) {
        let seq = ring.headSeq
        do {
            try ring.append(chunk)
        } catch {
            logger.fault("session \(self.id.string, privacy: .public): out_seq overflow")
            return
        }
        appendToJournal(chunk)
        lineFeeds += UInt64(chunk.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) })
        screen.feed(chunk)
        let item = OutputChunk(seq: seq, bytes: chunk)
        for (key, tap) in taps {
            if case .dropped = tap.yield(item) {
                // Too far behind: drop the tap rather than buffer without bound.
                logger.notice("session \(self.id.string, privacy: .public): slow tap dropped")
                taps[key] = nil
                tap.finish()
            }
        }
        resumeOutputWaiters()
        if phase == .starting {
            setPhase(.running)
            writeMeta()
        }
        if let title = screen.title, title != name {
            name = title
            onChange(SessionUpdate(sessionID: id, name: title))
        }
    }

    private func resumeOutputWaiters() {
        let head = ring.headSeq
        for (key, waiter) in outputWaiters where head > waiter.beyond || finalized {
            outputWaiters[key] = nil
            waiter.continuation.resume(returning: head > waiter.beyond)
        }
    }

    private func cancelOutputWaiter(_ key: UUID) {
        outputWaiters.removeValue(forKey: key)?.continuation.resume(returning: false)
    }

    private func killAfterGrace() {
        killTask = nil
        guard !finalized, processStatus == nil, pty.exitStatus == nil else { return }
        logger.notice("session \(self.id.string, privacy: .public): no exit after SIGHUP, sending SIGKILL")
        pty.signal(SIGKILL)
    }

    private func appendToJournal(_ chunk: Data) {
        guard let journal else { return }
        do {
            if try journal.append(chunk) {
                meta.journalStartSeq = journal.startSeq
                writeMeta()
            }
        } catch {
            journalFailed(error)
            return
        }
        if journal.pendingCount > 0, flushTask == nil {
            let interval = flushInterval
            flushTask = Task {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                self.timerFlush()
            }
        }
    }

    private func timerFlush() {
        flushTask = nil
        flushJournal()
    }

    private func flushJournal() {
        guard let journal else { return }
        do {
            if try journal.flush() {
                meta.journalStartSeq = journal.startSeq
                writeMeta()
            }
        } catch {
            journalFailed(error)
        }
    }

    private func journalFailed(_ error: HostSessionError) {
        logger.error("session \(self.id.string, privacy: .public): journal write failed (\(String(describing: error), privacy: .public)); journaling stopped")
        try? journal?.close()
        journal = nil
    }

    private func writeMeta() {
        do {
            try storage.writeMeta(meta)
        } catch {
            logger.error("session \(self.id.string, privacy: .public): meta.json write failed (\(String(describing: error), privacy: .public))")
        }
    }

    private func setPhase(_ newPhase: SessionPhase) {
        phase = newPhase
        phaseHistory.append(newPhase)
        meta.state = newPhase.metaState
    }

    private func removeTap(_ key: UUID) {
        taps[key] = nil
    }

    private func readerDidFinish() {
        readerFinished = true
        if processStatus != nil {
            finalize()
        }
    }

    private func processDidExit(_ status: PTYExitStatus) {
        processStatus = status
        if readerFinished {
            finalize()
            return
        }
        let pty = pty
        graceTask = Task {
            try? await Task.sleep(for: Self.exitReadGrace)
            guard !Task.isCancelled else { return }
            pty.closeReader()
        }
    }

    /// One timer while `working`: re-armed by every event, cancelled in any other state.
    private func armSilenceTimer() {
        silenceTask?.cancel()
        silenceTask = nil
        guard agent?.state == .working else { return }
        let interval = hookSilentInterval
        silenceTask = Task { [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            await self?.silenceElapsed()
        }
    }

    private func silenceElapsed() {
        guard !Task.isCancelled, !finalized, processStatus == nil, agent?.state == .working, !hookSilent else { return }
        hookSilent = true
        silenceTask = nil
        logger.notice("session \(self.id.string, privacy: .public): hook-silent")
        onChange(SessionUpdate(sessionID: id, hookSilent: true))
    }

    private func finalize() {
        guard !finalized, let status = processStatus else { return }
        finalized = true
        silenceTask?.cancel()
        silenceTask = nil
        graceTask?.cancel()
        graceTask = nil
        flushTask?.cancel()
        flushTask = nil
        killTask?.cancel()
        killTask = nil
        if let journal {
            do {
                try journal.close()
                meta.journalStartSeq = journal.startSeq
            } catch {
                journalFailed(error)
            }
            self.journal = nil
        }
        meta.outSeq = ring.headSeq
        if shuttingDown {
            // meta.json keeps its live state: the next host start marks it host_restarted.
            writeMeta()
            // No exit code, as the next host start lists it.
            phase = .exited(reason: .hostRestarted, code: nil)
            phaseHistory.append(phase)
        } else {
            let reason: ExitReason = killRequested ? .killed : .processExited
            setPhase(.exited(reason: reason, code: status.code))
            meta.endedAt = clock()
            meta.exitReason = reason
            meta.exitCode = status.code
            writeMeta()
        }
        if case .exited(let reason, let code) = phase {
            var update = SessionUpdate(sessionID: id, state: .exited, exitReason: reason, exitCode: code)
            if var machine = agent {
                if machine.ptyExited() != nil { update.agentState = .done }
                agent = machine
            }
            if hookSilent {
                hookSilent = false
                update.hookSilent = false
            }
            onChange(update)
        }
        resumeOutputWaiters()
        for tap in taps.values {
            tap.finish()
        }
        taps.removeAll()
        let waiters = exitWaiters
        exitWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: phase)
        }
    }
}
