#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
#if canImport(os)
import os
#endif
import Synchronization
import TetherCore
import TetherTransport

/// How a PTY child ended.
public enum PTYExitStatus: Sendable, Equatable {
    /// Normal exit with this status (`WEXITSTATUS`).
    case exited(Int32)
    /// Killed by this signal (`WTERMSIG`).
    case signaled(Int32)

    /// The session's `exit_code`: the exit status, or 128 + signal number.
    public var code: Int32 {
        switch self {
        case .exited(let status): status
        case .signaled(let signal): 128 + signal
        }
    }

    /// Decodes a `waitpid` status. The `W*` macros are not imported into Swift.
    init(waitStatus: Int32) {
        let low = waitStatus & 0x7F
        self = low == 0 ? .exited((waitStatus >> 8) & 0xFF) : .signaled(low)
    }
}

/// One child process running on a pseudo-terminal (AD-14).
///
/// - The fork path follows SwiftTerm's `Pty.swift` (copied, not imported): argv, envp and the cwd are C strings
///   built before `forkpty`, and the child runs only async-signal-safe calls (`sigaction`, `sigprocmask`, `chdir`,
///   `execve`, `_exit`).
/// - Reads come from a `DispatchSourceRead` on a per-session serial queue and are published as `output`, which
///   finishes on EOF (read 0 or `EIO`) or when the master is closed.
/// - A process-exit source reaps the child with `waitpid`; `waitForExit()` returns its status.
/// - The master fd is closed exactly once, in the read source's cancel handler.
///
/// `@unchecked Sendable`: the master fd, the read source and the write buffer are touched only on `queue` (a
/// serial queue); the exit status and its waiters are behind a `Mutex`. Every other stored property is immutable.
final class PTYProcess: @unchecked Sendable {
    /// Child pid; also its process group and session id (`forkpty` calls `setsid`).
    let pid: pid_t
    /// PTY output, in order. Finishes when the master is closed.
    let output: AsyncStream<Data>

    private let fd: Int32
    private let queue: DispatchQueue
    private let continuation: AsyncStream<Data>.Continuation
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "pty")

    // queue-only state
    private var readSource: DispatchSourceRead?
    #if canImport(Darwin)
    private var processSource: DispatchSourceProcess?
    #else
    /// Linux has no process-exit dispatch source: a timer polls `waitpid(WNOHANG)` until the child is reaped.
    private var processSource: DispatchSourceTimer?
    /// How often the Linux exit poll runs; the master's EOF also triggers a reap, so most exits are seen sooner.
    static let exitPollInterval: DispatchTimeInterval = .milliseconds(200)
    #endif
    private var masterOpen = true
    private var pendingWrite: [UInt8] = []
    private var writeRetryScheduled = false
    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)

    private struct ExitState {
        var status: PTYExitStatus?
        var waiters: [CheckedContinuation<PTYExitStatus, Never>] = []
    }

    private let exitState = Mutex(ExitState())

    /// Bytes handed to `output` per read wakeup at most, so one busy session cannot starve its queue.
    private static let maxChunk = 256 * 1024

    private init(pid: pid_t, fd: Int32, label: String) {
        self.pid = pid
        self.fd = fd
        queue = DispatchQueue(label: "fr.lauriat.tether.pty.\(label)")
        (output, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
    }

    /// Launches `argv` on a new PTY of `cols`×`rows`.
    ///
    /// - Parameters:
    ///   - argv: the command; `argv[0]` is a path, or a name looked up in the `PATH` of `environment`.
    ///   - environment: `KEY=value` entries passed to `execve` as is.
    ///   - cwd: the child's working directory.
    ///   - label: suffix of the reader queue's label (no PTY content).
    /// - Throws: `HostSessionError.emptyCommand`, `.executableNotFound` before anything is allocated, or
    ///   `.spawnFailed` with the errno of `forkpty`/`fcntl`.
    static func spawn(argv: [String], environment: [String], cwd: String, cols: UInt16, rows: UInt16,
                      label: String) throws(HostSessionError) -> PTYProcess {
        guard let command = argv.first, !command.isEmpty else { throw .emptyCommand }
        guard let executable = resolveExecutable(command, environment: environment, cwd: cwd) else {
            throw .executableNotFound(command)
        }

        let cArgs = CStringArray(argv)
        let cEnv = CStringArray(environment)
        let cExecutable = strdup(executable)
        let cCwd = strdup(cwd)
        defer {
            cArgs.free()
            cEnv.free()
            Foundation.free(cExecutable)
            Foundation.free(cCwd)
        }

        // Built before the fork: the child must not allocate.
        var defaultAction = sigaction()
        #if canImport(Darwin)
        defaultAction.__sigaction_u.__sa_handler = SIG_DFL
        #else
        defaultAction.__sigaction_handler.sa_handler = SIG_DFL
        #endif
        sigemptyset(&defaultAction.sa_mask)
        defaultAction.sa_flags = 0
        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)
        var size = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
        let descriptorBound = closeBound()
        // Checked before the fork: the child cannot report an allocation failure.
        guard let cwdPointer = cCwd, let executablePointer = cExecutable else { throw .spawnFailed(errno: ENOMEM) }

        let result: Result<(pid_t, Int32), HostSessionError> = DescriptorCreationLock.shared.withLock { _ in
            // `forkpty` and the new master's close-on-exec under the process-wide descriptor lock, so a concurrent
            // spawn cannot inherit another session's master, nor a socket TetherTransport is creating.
            var master: Int32 = -1
            let pid = forkpty(&master, nil, nil, &size)
            if pid < 0 {
                return .failure(.spawnFailed(errno: errno))
            }
            if pid == 0 {
                // Child: async-signal-safe calls only, until execve.
                var number: Int32 = 1
                while number < NSIG {
                    if number != SIGKILL && number != SIGSTOP {
                        _ = sigaction(number, &defaultAction, nil)
                    }
                    number += 1
                }
                if sigprocmask(SIG_SETMASK, &emptyMask, nil) != 0 {
                    _exit(127)
                }
                if chdir(cwdPointer) != 0 {
                    _exit(126)
                }
                // Nothing but the terminal crosses execve: sockets swift-nio opened without FD_CLOEXEC (Darwin has
                // no SOCK_CLOEXEC), the hook listener, other sessions' masters, the journal files.
                var descriptor: Int32 = 3
                while descriptor < descriptorBound {
                    _ = close(descriptor)
                    descriptor += 1
                }
                _ = execve(executablePointer, cArgs.base, cEnv.base)
                _exit(127)
            }
            let fdFlags = fcntl(master, F_GETFD, 0)
            let flFlags = fcntl(master, F_GETFL, 0)
            if fdFlags < 0 || fcntl(master, F_SETFD, fdFlags | FD_CLOEXEC) != 0
                || flFlags < 0 || fcntl(master, F_SETFL, flFlags | O_NONBLOCK) != 0 {
                let failure = errno
                close(master)
                kill(pid, SIGKILL)
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                return .failure(.spawnFailed(errno: failure))
            }
            return .success((pid, master))
        }
        let (pid, master) = try result.get()
        let process = PTYProcess(pid: pid, fd: master, label: label)
        process.startSources()
        return process
    }

    /// Descriptors any thread may open between this listing and `forkpty` take the lowest free numbers, so they land at
    /// most this far above the highest one listed.
    static let closeMargin: Int32 = 64

    /// One past the highest descriptor the child closes: the highest one open now (`proc_pidinfo` `PROC_PIDLISTFDS`,
    /// read before `forkpty`) plus `closeMargin`, capped by `descriptorLimit()`. A few hundred `close` calls per spawn,
    /// not `kern.maxfilesperproc` (about 245 000) when `RLIMIT_NOFILE` is unlimited. When the listing fails, the
    /// whole `descriptorLimit()` range.
    static func closeBound() -> Int32 {
        let limit = descriptorLimit()
        #if canImport(Darwin)
        let pid = getpid()
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return limit }
        let stride = MemoryLayout<proc_fdinfo>.stride
        // Room for descriptors opened between the two calls.
        var entries = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        let filled = entries.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard filled > 0 else { return limit }
        let highest = entries.prefix(Int(filled) / stride).map(\.proc_fd).max() ?? 2
        return min(limit, max(highest, 2) + 1 + closeMargin)
        #else
        // Linux: the open descriptors are the entries of /proc/self/fd.
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd") else { return limit }
        let highest = entries.compactMap { Int32($0) }.max() ?? 2
        return min(limit, max(highest, 2) + 1 + closeMargin)
        #endif
    }

    /// One past the highest descriptor this process can hold: the `RLIMIT_NOFILE` soft limit, or
    /// `kern.maxfilesperproc` when that is unlimited (`RLIM_INFINITY` is past `Int32.max`). Read before `forkpty`,
    /// because the child may only make async-signal-safe calls.
    static func descriptorLimit() -> Int32 {
        var limit = rlimit()
        #if canImport(Darwin)
        let resource = RLIMIT_NOFILE
        #else
        let resource = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
        #endif
        if getrlimit(resource, &limit) == 0, limit.rlim_cur <= rlim_t(Int32.max) {
            return Int32(limit.rlim_cur)
        }
        #if canImport(Darwin)
        var perProcess: Int32 = 0
        var length = MemoryLayout<Int32>.size
        if sysctlbyname("kern.maxfilesperproc", &perProcess, &length, nil, 0) == 0, perProcess > 0 {
            return perProcess
        }
        return Int32(OPEN_MAX)
        #else
        // Linux: an unlimited soft limit is capped by fs.nr_open (1 048 576 by default).
        if let text = try? String(contentsOfFile: "/proc/sys/fs/nr_open", encoding: .utf8),
           let value = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 {
            return value
        }
        return 1_048_576
        #endif
    }

    /// The absolute path `execve` will run: `argv[0]` when it holds a slash, otherwise the first executable match
    /// in `PATH`. Relative paths (and relative `PATH` entries) are resolved against the session's `cwd`, because the
    /// child calls `chdir(cwd)` before `execve`.
    static func resolveExecutable(_ command: String, environment: [String], cwd: String) -> String? {
        func absolute(_ path: String) -> String {
            path.hasPrefix("/") ? path : (cwd.hasSuffix("/") ? cwd : cwd + "/") + path
        }
        func isExecutableFile(_ path: String) -> Bool {
            var info = stat()
            guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
            return access(path, X_OK) == 0
        }
        if command.contains("/") {
            let path = absolute(command)
            return isExecutableFile(path) ? path : nil
        }
        let pathValue = environment.last { $0.hasPrefix("PATH=") }.map { String($0.dropFirst(5)) }
            ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for dir in pathValue.split(separator: ":", omittingEmptySubsequences: true) {
            let candidate = absolute("\(dir)/\(command)")
            if isExecutableFile(candidate) { return candidate }
        }
        return nil
    }

    private func startSources() {
        let read = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        read.setEventHandler { [self] in readAvailable() }
        read.setCancelHandler { [self] in
            close(fd)
            continuation.finish()
        }
        #if canImport(Darwin)
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        // The exit source fires once: wait without WNOHANG there, so a reap that races the event cannot be
        // missed. The child has exited, so this returns at once.
        exit.setEventHandler { [self] in reap(blocking: true) }
        #else
        let exit = DispatchSource.makeTimerSource(queue: queue)
        exit.schedule(deadline: .now() + Self.exitPollInterval, repeating: Self.exitPollInterval)
        exit.setEventHandler { [self] in reap(blocking: false) }
        #endif
        queue.sync {
            readSource = read
            processSource = exit
        }
        read.activate()
        exit.activate()
        // A child that exits before the source is armed never fires it: check once by hand.
        queue.async { [self] in reap(blocking: false) }
    }

    // MARK: - queue-only

    private func readAvailable() {
        guard masterOpen else { return }
        var chunk = Data()
        var eof = false
        while chunk.count < Self.maxChunk {
            let n = readBuffer.withUnsafeMutableBytes { Foundation.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                readBuffer.withUnsafeBytes { chunk.append(contentsOf: $0.prefix(n)) }
            } else if n == 0 {
                eof = true
                break
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN {
                break
            } else {
                // EIO: the slave side has no more openers.
                eof = true
                break
            }
        }
        if !chunk.isEmpty {
            continuation.yield(chunk)
        }
        if eof {
            closeMaster()
        }
    }

    private func closeMaster() {
        guard masterOpen else { return }
        masterOpen = false
        pendingWrite.removeAll()
        readSource?.cancel()
        readSource = nil
        #if !canImport(Darwin)
        // The slave's last opener is gone, usually because the child exited: reap now rather than at the next poll.
        reap(blocking: false)
        #endif
    }

    private func drainWrites() {
        writeRetryScheduled = false
        guard masterOpen else {
            pendingWrite.removeAll()
            return
        }
        while !pendingWrite.isEmpty {
            let n = pendingWrite.withUnsafeBytes { Foundation.write(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                pendingWrite.removeFirst(n)
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                writeRetryScheduled = true
                queue.asyncAfter(deadline: .now() + .milliseconds(5)) { [self] in drainWrites() }
                return
            } else {
                logger.error("pty \(self.pid, privacy: .public): write failed, errno \(errno, privacy: .public)")
                pendingWrite.removeAll()
                return
            }
        }
    }

    private func reap(blocking: Bool) {
        guard exitState.withLock({ $0.status == nil }) else { return }
        var status: Int32 = 0
        var result: pid_t
        repeat {
            result = waitpid(pid, &status, blocking ? 0 : WNOHANG)
        } while result == -1 && errno == EINTR
        let exitStatus: PTYExitStatus
        if result == pid {
            exitStatus = PTYExitStatus(waitStatus: status)
        } else if result == -1 {
            // ECHILD: something else reaped our child. Never expected; record a failure code.
            logger.fault("pty \(self.pid, privacy: .public): waitpid failed, errno \(errno, privacy: .public)")
            exitStatus = .exited(-1)
        } else {
            return
        }
        processSource?.cancel()
        processSource = nil
        let waiters = exitState.withLock { state in
            state.status = exitStatus
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters {
            waiter.resume(returning: exitStatus)
        }
    }

    // MARK: - API

    /// The exit status once the child has been reaped.
    var exitStatus: PTYExitStatus? {
        exitState.withLock { $0.status }
    }

    /// Waits for the child to exit and be reaped.
    func waitForExit() async -> PTYExitStatus {
        await withCheckedContinuation { continuation in
            let ready = exitState.withLock { state -> PTYExitStatus? in
                if let status = state.status { return status }
                state.waiters.append(continuation)
                return nil
            }
            if let ready {
                continuation.resume(returning: ready)
            }
        }
    }

    /// Queues bytes for the child's input, in order. Dropped once the master is closed.
    func write(_ data: Data) {
        guard !data.isEmpty else { return }
        queue.async { [self] in
            guard masterOpen else { return }
            pendingWrite.append(contentsOf: data)
            if !writeRetryScheduled {
                drainWrites()
            }
        }
    }

    /// Sets the PTY window size (`TIOCSWINSZ`); the kernel sends the child `SIGWINCH`.
    func resize(cols: UInt16, rows: UInt16) {
        queue.async { [self] in
            guard masterOpen else { return }
            var size = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
            _ = ioctl(fd, UInt(TIOCSWINSZ), &size)
        }
    }

    /// Stops reading and closes the master, which ends `output`. Bytes still unread are lost.
    func closeReader() {
        queue.async { [self] in closeMaster() }
    }

    /// Closes the master (the kernel hangs up the terminal) and sends `SIGHUP` to the child's process group.
    func hangUp() {
        queue.async { [self] in
            closeMaster()
            signalGroup(SIGHUP)
        }
    }

    /// Sends `signal` to the child's process group and to the child, unless it has already been reaped
    /// (its pid could then belong to another process).
    func signal(_ signal: Int32) {
        queue.async { [self] in signalGroup(signal) }
    }

    private func signalGroup(_ signal: Int32) {
        guard exitState.withLock({ $0.status == nil }) else { return }
        _ = kill(-pid, signal)
        _ = kill(pid, signal)
    }
}

/// A NULL-terminated array of C strings for `execve`, allocated before the fork.
private struct CStringArray {
    let base: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
    let count: Int

    init(_ strings: [String]) {
        count = strings.count
        base = .allocate(capacity: strings.count + 1)
        for (index, string) in strings.enumerated() {
            base[index] = strdup(string)
        }
        base[strings.count] = nil
    }

    func free() {
        for index in 0..<count {
            Foundation.free(base[index])
        }
        base.deallocate()
    }
}
