import Foundation
#if canImport(os)
import os
#endif
import TetherCore

/// The host's session table (AD-14) over one storage root (AD-13).
///
/// On creation it reads the root left by the previous host instance: every session whose `meta.json` is not
/// `exited` is marked `exited(host_restarted)` (its PTY died with that instance, AD-4), and exited sessions older
/// than the retention setting are pruned.
public actor SessionRegistry {
    /// Grace between `SIGHUP` and `SIGKILL` for `SessionKill` (TSP §5).
    public static let defaultKillGrace: Duration = .seconds(5)

    public nonisolated let storage: HostStorage
    public nonisolated let settings: HostSettings
    /// Grace `kill(_:)` gives a session between `SIGHUP` and `SIGKILL`.
    public nonisolated let killGrace: Duration
    /// State, title and size deltas of every live session, in order (one consumer: the TSP server).
    /// Finishes after `shutdown()`.
    public nonisolated let updates: AsyncStream<SessionUpdate>

    private nonisolated let updatesContinuation: AsyncStream<SessionUpdate>.Continuation

    /// Environment variable that carries the session's id into its PTY, read back by the hooks (AD-10).
    public static let sessionEnvironmentKey = "TETHER_SESSION_ID"

    /// Exported into every launched session as `TETHER_HOOK_TOKEN` (AD-10).
    public nonisolated let hookToken: HookToken?
    /// Environment variable that carries the hook socket's path into its PTY, read back by the hooks (AD-10).
    public static let hookSocketEnvironmentKey = "TETHER_HOOK_SOCKET"
    /// Exported into every session launched while it is set, as `TETHER_HOOK_SOCKET`: the hook listener's socket,
    /// set once it serves (`AgentBridge`).
    public private(set) var hookSocketPath: String?
    /// Fed every delta, so idle sleep follows agent states (AD-17).
    public nonisolated let idleSleep: IdleSleepPolicy?

    private let flushInterval: Duration
    private let clock: @Sendable () -> Date
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "session")

    private var live: [WireID: SessionActor] = [:]
    /// Sessions of previous host instances, read at boot.
    private var past: [WireID: SessionMeta]
    private var closed = false
    /// Sessions a remove or restart is ending: a second request for one of them is refused.
    private var busy: Set<WireID> = []

    /// - Parameters:
    ///   - storage: the host root; created (0700) if missing.
    ///   - settings: overrides `host.json` (tests); `nil` reads it with defaults.
    ///   - flushInterval: journal timer flush interval (AD-13: 1 s).
    ///   - clock: wall clock for `created_at`, `ended_at` and pruning.
    ///   - killGrace: `SessionKill` grace before `SIGKILL` (5 s).
    ///   - hookToken: the hook bearer token exported to sessions; `nil` exports none.
    ///   - idleSleep: the power policy fed with every delta; `nil` for none.
    public init(storage: HostStorage, settings: HostSettings? = nil, flushInterval: Duration = .seconds(1),
                clock: @escaping @Sendable () -> Date = { Date() },
                killGrace: Duration = SessionRegistry.defaultKillGrace, hookToken: HookToken? = nil,
                idleSleep: IdleSleepPolicy? = nil) throws(HostSessionError) {
        try storage.prepare()
        let settings = settings ?? storage.readSettings()
        self.storage = storage
        self.settings = settings
        self.flushInterval = flushInterval
        self.clock = clock
        self.killGrace = killGrace
        self.hookToken = hookToken
        self.idleSleep = idleSleep
        // Deltas are rare (state, title, size); the newest 4096 are kept if nobody consumes them.
        (updates, updatesContinuation) = AsyncStream.makeStream(of: SessionUpdate.self,
                                                                bufferingPolicy: .bufferingNewest(4096))
        past = Self.boot(storage: storage, settings: settings, now: clock())
    }

    /// Sets (or clears) the hook socket path exported to sessions launched from now on.
    public func setHookSocketPath(_ path: String?) {
        hookSocketPath = path
    }

    /// Marks sessions left `starting`/`running` as `exited(host_restarted)`, then prunes old exited ones.
    private static func boot(storage: HostStorage, settings: HostSettings, now: Date) -> [WireID: SessionMeta] {
        let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "session")
        let cutoff = now.addingTimeInterval(-settings.retentionInterval)
        var kept: [WireID: SessionMeta] = [:]
        for id in storage.sessionIDs() {
            guard var meta = try? storage.readMeta(id), meta.sessionID == id else {
                logger.error("session \(id.string, privacy: .public): unreadable meta.json, left in place")
                continue
            }
            if meta.state != .exited {
                meta.state = .exited
                meta.exitReason = .hostRestarted
                meta.exitCode = nil
                meta.endedAt = now
                meta.outSeq = meta.journalStartSeq + storage.journalSize(id)
                do {
                    try storage.writeMeta(meta)
                } catch {
                    logger.error("session \(id.string, privacy: .public): cannot mark host_restarted (\(String(describing: error), privacy: .public))")
                }
            } else if (meta.endedAt ?? meta.createdAt) < cutoff {
                do {
                    try storage.removeSession(id)
                    logger.info("session \(id.string, privacy: .public): pruned")
                } catch {
                    logger.error("session \(id.string, privacy: .public): prune failed")
                    kept[id] = meta
                }
                continue
            }
            kept[id] = meta
        }
        return kept
    }

    /// The folder a session starts in: `home` for `nil` or blank; `~` and `~/…` and relative paths from `home`;
    /// an absolute path as is. Another user's `~name` is not looked up.
    nonisolated static func workingDirectory(
        _ cwd: String?, home: String = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    ) -> String {
        guard let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return home }
        if cwd == "~" { return home }
        if cwd.hasPrefix("/") { return cwd }
        let relative = cwd.hasPrefix("~/") ? String(cwd.dropFirst(2)) : cwd
        return home.hasSuffix("/") ? home + relative : home + "/" + relative
    }

    /// Launches `argv` in a new PTY session.
    ///
    /// - Parameters:
    ///   - argv: the command, run as is (`argv[0]` is a path or a name found in `PATH`).
    ///   - cwd: working directory; the user's home when `nil` or empty. `~`, `~/…` and relative paths start from
    ///     the home folder (a folder typed on a phone).
    ///   - environment: extra variables; the child also gets the host's environment, `TERM=xterm-256color`,
    ///     `TETHER_SESSION_ID`, `TETHER_HOOK_TOKEN` when the registry has a hook token, and `TETHER_HOOK_SOCKET` while
    ///     the hook listener serves (an inherited value of either is removed otherwise).
    ///   - name: the listed name until the program sets a title (not persisted).
    public func create(argv: [String], cwd: String? = nil, cols: UInt16 = UInt16(SwiftTermScreenModel.defaultColumns),
                       rows: UInt16 = UInt16(SwiftTermScreenModel.defaultRows),
                       environment: [String: String] = [:], name: String? = nil) async throws(HostSessionError) -> SessionActor {
        guard !closed else { throw .registryClosed }
        guard let command = argv.first, !command.isEmpty else { throw .emptyCommand }
        let workingDirectory = Self.workingDirectory(cwd)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workingDirectory, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw .invalidWorkingDirectory(workingDirectory)
        }
        let (cols, rows) = SessionActor.clampedSize(cols: cols, rows: rows)
        let now = clock()
        let id = WireID.makeV7(now: now)

        var env = ProcessInfo.processInfo.environment
        env.merge(environment) { _, new in new }
        env["TERM"] = "xterm-256color"
        env[Self.sessionEnvironmentKey] = id.string
        if let hookToken {
            env[HookToken.environmentKey] = hookToken.value
        } else {
            env[HookToken.environmentKey] = nil
        }
        env[Self.hookSocketEnvironmentKey] = hookSocketPath
        let envp = env.map { "\($0.key)=\($0.value)" }.sorted()

        guard PTYProcess.resolveExecutable(command, environment: envp, cwd: workingDirectory) != nil else {
            throw .executableNotFound(command)
        }
        try storage.createSessionDirectory(id)
        let pty: PTYProcess
        do {
            pty = try PTYProcess.spawn(argv: argv, environment: envp, cwd: workingDirectory, cols: cols, rows: rows,
                                       label: id.string)
        } catch {
            try? storage.removeSession(id)
            throw error
        }
        let meta = SessionMeta(sessionID: id, argv: argv, cwd: workingDirectory, createdAt: now, state: .starting,
                               cols: cols, rows: rows)
        let session: SessionActor
        do {
            let updates = updatesContinuation
            let idleSleep = idleSleep
            session = try SessionActor(meta: meta, pty: pty, storage: storage, settings: settings,
                                       flushInterval: flushInterval, clock: clock, name: name,
                                       onChange: { update in
                                           idleSleep?.observe(update)
                                           updates.yield(update)
                                       })
        } catch {
            pty.hangUp()
            pty.signal(SIGKILL)
            _ = await pty.waitForExit()
            try? storage.removeSession(id)
            throw error
        }
        await session.start()
        guard !closed else {
            // `shutdown()` ran while this call was suspended and did not see this session.
            await session.shutdown()
            throw .registryClosed
        }
        live[id] = session
        logger.info("session \(id.string, privacy: .public): started, pid \(pty.pid, privacy: .public)")
        return session
    }

    /// Every known session: live ones and those of previous host instances, oldest first.
    public func list() async -> [SessionInfo] {
        var infos = past.values.map(\.info)
        for session in live.values {
            infos.append(await session.info)
        }
        return infos.sorted { ($0.createdAt, $0.sessionID.string) < ($1.createdAt, $1.sessionID.string) }
    }

    /// The live session with this id, if any.
    public func session(_ id: WireID) -> SessionActor? {
        live[id]
    }

    /// The listing of one session, live or from a previous host instance.
    public func info(_ id: WireID) async -> SessionInfo? {
        if let session = live[id] { return await session.info }
        return past[id]?.info
    }

    /// `SessionKill`: hangs up the live session, `SIGKILL` after `killGrace`. False when no live session has this id.
    @discardableResult
    public func kill(_ id: WireID) async -> Bool {
        guard let session = live[id] else { return false }
        await session.kill(grace: killGrace)
        return true
    }

    /// `SessionRemove`: ends the session if it still runs (`SessionKill`'s grace), deletes its journal and meta, and
    /// publishes `SessionUpdate{removed: true}`. False when no session, live or past, has this id, or when another
    /// remove or restart of it is under way.
    @discardableResult
    public func remove(_ id: WireID) async -> Bool {
        guard !busy.contains(id) else { return false }
        if let session = live[id] {
            busy.insert(id)
            defer { busy.remove(id) }
            await end(session)
            guard live[id] === session else { return false }
        } else if past[id] == nil {
            return false
        }
        drop(id)
        return true
    }

    /// `SessionRestart`: ends the session if it still runs, launches its command again (as stored, so not wrapped a
    /// second time) in its directory and under its launch name at `cols`×`rows`, then removes the old session.
    /// `nil` when no session, live or past, has this id, or when another remove or restart of it is under way (one
    /// request wins). When the launch fails, the old session stays, ended.
    public func restart(_ id: WireID, cols: UInt16, rows: UInt16) async throws(HostSessionError) -> SessionActor? {
        guard !busy.contains(id) else { return nil }
        busy.insert(id)
        defer { busy.remove(id) }
        let command: (argv: [String], cwd: String?, name: String?)
        if let session = live[id] {
            command = await session.launchCommand
            await end(session)
            guard live[id] === session else { return nil }
        } else if let meta = past[id] {
            command = (meta.argv, meta.cwd, nil)
        } else {
            return nil
        }
        let fresh = try await create(argv: command.argv, cwd: command.cwd, cols: cols, rows: rows, name: command.name)
        drop(id)
        return fresh
    }

    /// Forgets the session, deletes its files and tells every client.
    private func drop(_ id: WireID) {
        live[id] = nil
        past[id] = nil
        do {
            try storage.removeSession(id)
        } catch {
            logger.error("session \(id.string, privacy: .public): could not delete its files")
        }
        logger.info("session \(id.string, privacy: .public): removed")
        updatesContinuation.yield(SessionUpdate(sessionID: id, removed: true))
    }

    /// Hangs `session` up (`SIGKILL` after `killGrace`) and waits for its exit; returns at once if it already ended.
    private func end(_ session: SessionActor) async {
        await session.kill(grace: killGrace)
        _ = await session.waitForExit()
    }

    /// Graceful teardown: ends every live session (SIGHUP, SIGKILL after 2 s), reaps the children and flushes
    /// the journals. The registry creates nothing afterwards.
    public func shutdown() async {
        closed = true
        let sessions = Array(live.values)
        await withTaskGroup(of: Void.self) { group in
            for session in sessions {
                group.addTask { await session.shutdown() }
            }
        }
        updatesContinuation.finish()
    }
}
