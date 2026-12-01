import Darwin
import Foundation
import os
import TetherCore

/// One session (AD-14): owns its PTY child, its output ring, its journal and its screen model.
///
/// - Output is numbered by `out_seq` from 0, appended to the ring (`OutputRing`), the journal and the screen
///   model, then handed to every tap — all in one actor turn, so `snapshot()` is consistent with the ring head.
/// - Exit is recorded only after the child has exited **and** the reader has reached EOF (or 1 s after the exit,
///   when something else still holds the terminal open), so the journal holds every byte that was read.
/// - Attach seams for story 1.5: `tap()`, `snapshot()` and `replay(from:)` over the ring.
public actor SessionActor {
    public nonisolated let id: WireID
    /// Child pid (also its process group).
    public nonisolated let pid: pid_t

    /// Grace between the child's exit and closing a reader that has not reached EOF.
    static let exitReadGrace: Duration = .seconds(1)
    /// Grace between `SIGHUP` and `SIGKILL` on shutdown.
    static let shutdownGrace: Duration = .seconds(2)

    private let pty: PTYProcess
    private let storage: HostStorage
    private let screen: SwiftTermScreenModel
    private let flushInterval: Duration
    private let clock: @Sendable () -> Date
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "session")

    private var meta: SessionMeta
    private var ring: OutputRing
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

    /// Writes the session's folder files and takes ownership of a spawned child. Call `start()` next.
    init(meta: SessionMeta, pty: PTYProcess, storage: HostStorage, settings: HostSettings, flushInterval: Duration,
         clock: @escaping @Sendable () -> Date) throws(HostSessionError) {
        id = meta.sessionID
        pid = pty.pid
        self.meta = meta
        self.pty = pty
        self.storage = storage
        self.flushInterval = flushInterval
        self.clock = clock
        ring = OutputRing(capacity: settings.effectiveRingBytes)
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
        if case .exited(let reason, let code) = phase {
            info.exitReason = reason
            info.exitCode = code
        }
        return info
    }

    /// Output head: exclusive end of the bytes produced so far.
    public var outSeq: UInt64 { ring.headSeq }

    /// Sends bytes to the child's terminal.
    public func write(_ data: Data) throws(HostSessionError) {
        guard !finalized, !shuttingDown else { throw .sessionExited }
        pty.write(data)
    }

    /// Resizes the terminal and the screen model.
    public func resize(cols: UInt16, rows: UInt16) {
        guard cols > 0, rows > 0, !finalized, !shuttingDown else { return }
        pty.resize(cols: cols, rows: rows)
        screen.resize(columns: Int(cols), rows: Int(rows))
        meta.cols = cols
        meta.rows = rows
        writeMeta()
    }

    /// Live output from now on, each chunk with its `out_seq`. `startSeq` is the offset of the first byte the
    /// stream will carry. The stream finishes when the session exits.
    public func tap() -> (startSeq: UInt64, stream: AsyncStream<OutputChunk>) {
        let (stream, continuation) = AsyncStream.makeStream(of: OutputChunk.self, bufferingPolicy: .unbounded)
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

    /// Oldest offset still in the ring, and the head.
    public var ringWindow: (oldest: UInt64, head: UInt64) {
        (ring.oldestSeq, ring.headSeq)
    }

    /// A VT repaint of the current screen at `snapSeq` = the current head.
    public func snapshot() -> ScreenSnapshot {
        ScreenSnapshot(snapSeq: ring.headSeq, cols: UInt16(clamping: screen.columns),
                       rows: UInt16(clamping: screen.rows), repaint: screen.repaint())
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
        screen.feed(chunk)
        let item = OutputChunk(seq: seq, bytes: chunk)
        for tap in taps.values {
            tap.yield(item)
        }
        if phase == .starting {
            setPhase(.running)
            writeMeta()
        }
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

    private func finalize() {
        guard !finalized, let status = processStatus else { return }
        finalized = true
        graceTask?.cancel()
        graceTask = nil
        flushTask?.cancel()
        flushTask = nil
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
            setPhase(.exited(reason: .processExited, code: status.code))
            meta.endedAt = clock()
            meta.exitReason = .processExited
            meta.exitCode = status.code
            writeMeta()
        }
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
