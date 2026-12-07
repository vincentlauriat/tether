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

/// Errors of the Unix-domain socket transport.
public enum UnixSocketError: Error, Sendable, Equatable {
    /// The path does not fit in `sun_path` with its terminating NUL (103 bytes on Darwin).
    case pathTooLong(String)
    /// Something other than a socket exists at the path; it is never removed.
    case notASocket(String)
    /// A system call failed with this errno.
    case system(call: String, errno: Int32)
    /// The connection is closed.
    case closed
}

/// Serializes every descriptor this process creates for a peer (sockets here, PTY masters in TetherHost) with
/// setting it close-on-exec, and `forkpty` with it, so a child forked concurrently never inherits one.
/// Darwin has no `accept4`/`SOCK_CLOEXEC`: without this lock a socket would be open, not yet close-on-exec, while
/// another thread forks a PTY child.
public enum DescriptorCreationLock {
    public static let shared = Mutex(())
}

/// Socket helpers shared by the listener and the connection.
enum UnixSocketSupport {
    /// Largest path length accepted: `sun_path` minus the terminating NUL.
    static var maxPathLength: Int {
        MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1
    }

    /// Send and receive buffer size requested on every socket.
    static let socketBufferSize = 256 * 1024

    /// A new `AF_UNIX` stream socket, configured (close-on-exec first) under `DescriptorCreationLock`.
    static func makeSocket(noSigPipe: Bool) throws(UnixSocketError) -> Int32 {
        let result: Result<Int32, UnixSocketError> = DescriptorCreationLock.shared.withLock { _ in
            let fd = socket(AF_UNIX, streamType, 0)
            guard fd >= 0 else { return .failure(.system(call: "socket", errno: errno)) }
            do throws(UnixSocketError) {
                try configure(fd, noSigPipe: noSigPipe)
            } catch {
                Foundation.close(fd)
                return .failure(error)
            }
            return .success(fd)
        }
        return try result.get()
    }

    /// `SOCK_STREAM` (an enum on Glibc, an `Int32` on Darwin).
    #if canImport(Darwin)
    static let streamType = SOCK_STREAM
    #else
    static let streamType = Int32(SOCK_STREAM.rawValue)
    #endif

    /// The effective uid of the process at the other end of `fd`, or `nil` when the system cannot tell
    /// (`getpeereid` on Darwin, `SO_PEERCRED` on Linux).
    static func peerUID(of fd: Int32) -> uid_t? {
        #if canImport(Darwin)
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
        #else
        var credentials = PeerCredentials()
        var length = socklen_t(MemoryLayout<PeerCredentials>.size)
        return getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &credentials, &length) == 0 ? credentials.uid : nil
        #endif
    }

    /// Writes without raising `SIGPIPE` when the peer is gone: Darwin sockets carry `SO_NOSIGPIPE`; Linux has no
    /// such option, so each write asks for it (`MSG_NOSIGNAL`).
    static func write(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        Foundation.write(fd, bytes, count)
        #else
        send(fd, bytes, count, Int32(MSG_NOSIGNAL))
        #endif
    }

    #if !canImport(Darwin)
    /// Linux `struct ucred` (`pid`, `uid`, `gid`), which Glibc only declares under `_GNU_SOURCE`.
    private struct PeerCredentials {
        var pid: Int32 = 0
        var uid: uid_t = 0
        var gid: gid_t = 0
    }
    #endif

    static func address(_ path: String) throws(UnixSocketError) -> sockaddr_un {
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count <= maxPathLength else { throw .pathTooLong(path) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        #if canImport(Darwin)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() {
                raw[index] = byte
            }
            raw[bytes.count] = 0
        }
        return address
    }

    /// Close-on-exec (PTY children must never inherit a socket), non-blocking, and no `SIGPIPE` on write.
    static func configure(_ fd: Int32, noSigPipe: Bool) throws(UnixSocketError) {
        let fdFlags = fcntl(fd, F_GETFD, 0)
        guard fdFlags >= 0, fcntl(fd, F_SETFD, fdFlags | FD_CLOEXEC) == 0 else {
            throw .system(call: "fcntl(F_SETFD)", errno: errno)
        }
        let flFlags = fcntl(fd, F_GETFL, 0)
        guard flFlags >= 0, fcntl(fd, F_SETFL, flFlags | O_NONBLOCK) == 0 else {
            throw .system(call: "fcntl(F_SETFL)", errno: errno)
        }
        // The 8 KiB default would cost one wakeup per 8 KiB of a replay.
        var size = Int32(socketBufferSize)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        #if canImport(Darwin)
        if noSigPipe {
            var one: Int32 = 1
            guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                throw .system(call: "setsockopt(SO_NOSIGPIPE)", errno: errno)
            }
        }
        #endif
    }
}

/// One connected Unix-domain stream socket.
///
/// `read()` returns the next bytes available (`nil` at EOF or after `close()`); `write(_:)` sends every byte or
/// throws. Writes are queued in call order, so concurrent callers never interleave their bytes.
///
/// Call `close()` when done: the dispatch sources keep the connection alive until then.
///
/// `@unchecked Sendable`: the fd, both dispatch sources and the pending read and writes are touched only on
/// `queue`, a serial queue; `peerUID` and `fd` are immutable.
public final class UnixSocketConnection: @unchecked Sendable {
    /// The peer's effective uid (`getpeereid`, `SO_PEERCRED` on Linux).
    public let peerUID: uid_t

    private let fd: Int32
    private let queue: DispatchQueue

    // queue-only state
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var readSuspended = false
    private var writeSuspended = false
    private var pendingRead: CheckedContinuation<Data?, Never>?
    private var pendingWrites: [PendingWrite] = []
    private var isClosed = false
    private var eof = false
    private var cancelledSources = 0
    private var readBuffer = [UInt8](repeating: 0, count: UnixSocketConnection.readChunk)

    private struct PendingWrite {
        var data: Data
        var offset: Int
        /// `nil` for `send(_:)`: nobody waits.
        var continuation: CheckedContinuation<Void, any Error>?
    }

    /// Bytes read per `read()` call at most.
    public static let readChunk = 256 * 1024

    init(fd: Int32, peerUID: uid_t) {
        self.fd = fd
        self.peerUID = peerUID
        queue = DispatchQueue(label: "fr.lauriat.tether.unix-socket")
        startSources()
    }

    /// Connects to the socket at `path`.
    public static func connect(path: String) throws(UnixSocketError) -> UnixSocketConnection {
        var address = try UnixSocketSupport.address(path)
        // Close-on-exec under the lock: a PTY spawned concurrently must not inherit the descriptor.
        let fd = try UnixSocketSupport.makeSocket(noSigPipe: true)
        var result: Int32
        repeat {
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Foundation.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        } while result != 0 && errno == EINTR
        if result != 0 && errno != EINPROGRESS {
            let failure = errno
            Foundation.close(fd)
            throw .system(call: "connect", errno: failure)
        }
        return UnixSocketConnection(fd: fd, peerUID: UnixSocketSupport.peerUID(of: fd) ?? uid_t.max)
    }

    private func startSources() {
        let read = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let write = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        read.setEventHandler { [self] in readReady() }
        write.setEventHandler { [self] in writeReady() }
        let cancelled: @Sendable () -> Void = { [self] in sourceCancelled() }
        read.setCancelHandler(handler: cancelled)
        write.setCancelHandler(handler: cancelled)
        queue.sync {
            readSource = read
            writeSource = write
            // Both start suspended: they are resumed only while a read or a write is waiting.
            readSuspended = true
            writeSuspended = true
        }
        read.activate()
        write.activate()
        queue.sync {
            read.suspend()
            write.suspend()
        }
    }

    // MARK: - API

    /// The next bytes received, at most `readChunk`; `nil` at EOF, on a read error or once closed.
    /// One read at a time.
    public func read() async -> Data? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            queue.async { [self] in
                guard !isClosed, !eof else {
                    continuation.resume(returning: nil)
                    return
                }
                precondition(pendingRead == nil, "UnixSocketConnection supports one read at a time")
                pendingRead = continuation
                // Try at once: data may already be buffered.
                readReady()
            }
        }
    }

    /// Writes every byte of `data`, in call order with other writes. Throws `closed` or a system error.
    public func write(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                guard !isClosed else {
                    continuation.resume(throwing: UnixSocketError.closed)
                    return
                }
                pendingWrites.append(PendingWrite(data: data, offset: 0, continuation: continuation))
                if pendingWrites.count == 1 {
                    writeReady()
                }
            }
        }
    }

    /// Queues `data` behind every write already queued and returns at once; ordering follows call order even
    /// across actors. A failed send closes the connection (the reader then sees EOF).
    public func send(_ data: Data) {
        guard !data.isEmpty else { return }
        queue.async { [self] in
            guard !isClosed else { return }
            pendingWrites.append(PendingWrite(data: data, offset: 0, continuation: nil))
            if pendingWrites.count == 1 {
                writeReady()
            }
        }
    }

    /// Closes the socket. A pending read returns `nil`; pending writes throw `closed`. Idempotent.
    public func close() {
        queue.async { [self] in closeNow() }
    }

    // MARK: - queue-only

    private func readReady() {
        guard let continuation = pendingRead, !isClosed else {
            suspendRead()
            return
        }
        let n = readBuffer.withUnsafeMutableBytes { Foundation.read(fd, $0.baseAddress, $0.count) }
        if n > 0 {
            pendingRead = nil
            suspendRead()
            continuation.resume(returning: readBuffer.withUnsafeBytes { Data($0.prefix(n)) })
        } else if n == 0 {
            pendingRead = nil
            eof = true
            suspendRead()
            continuation.resume(returning: nil)
        } else if errno == EAGAIN || errno == EINTR {
            resumeRead()
        } else {
            // ECONNRESET and friends: the peer is gone.
            pendingRead = nil
            eof = true
            suspendRead()
            continuation.resume(returning: nil)
        }
    }

    private func writeReady() {
        while !isClosed, var head = pendingWrites.first {
            let n = head.data.withUnsafeBytes { raw in
                UnixSocketSupport.write(fd, raw.baseAddress! + head.offset, raw.count - head.offset)
            }
            if n > 0 {
                head.offset += n
                if head.offset == head.data.count {
                    pendingWrites.removeFirst()
                    head.continuation?.resume()
                } else {
                    pendingWrites[0] = head
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                resumeWrite()
                return
            } else {
                let failure = errno
                pendingWrites.removeFirst()
                if let continuation = head.continuation {
                    continuation.resume(throwing: UnixSocketError.system(call: "write", errno: failure))
                } else {
                    // Fire-and-forget bytes cannot be reported: the stream is broken, close it.
                    closeNow()
                    return
                }
            }
        }
        suspendWrite()
    }

    private func suspendRead() {
        guard !readSuspended, let readSource else { return }
        readSuspended = true
        readSource.suspend()
    }

    private func resumeRead() {
        guard readSuspended, let readSource else { return }
        readSuspended = false
        readSource.resume()
    }

    private func suspendWrite() {
        guard !writeSuspended, let writeSource else { return }
        writeSuspended = true
        writeSource.suspend()
    }

    private func resumeWrite() {
        guard writeSuspended, let writeSource else { return }
        writeSuspended = false
        writeSource.resume()
    }

    private func closeNow() {
        guard !isClosed else { return }
        isClosed = true
        if let continuation = pendingRead {
            pendingRead = nil
            continuation.resume(returning: nil)
        }
        let writes = pendingWrites
        pendingWrites.removeAll()
        for write in writes {
            write.continuation?.resume(throwing: UnixSocketError.closed)
        }
        // A suspended source runs its cancel handler only once resumed.
        if let readSource {
            readSource.cancel()
            if readSuspended {
                readSuspended = false
                readSource.resume()
            }
        }
        if let writeSource {
            writeSource.cancel()
            if writeSuspended {
                writeSuspended = false
                writeSource.resume()
            }
        }
        readSource = nil
        writeSource = nil
    }

    /// The fd is closed once both sources have been cancelled.
    private func sourceCancelled() {
        cancelledSources += 1
        if cancelledSources == 2 {
            Foundation.close(fd)
        }
    }
}

/// A listening Unix-domain socket that hands out connections from one allowed uid (AD-3).
///
/// - The path must fit in `sun_path`. An existing socket at the path is replaced; any other file is refused.
/// - Order: `bind`, `chmod 0600`, `listen`, so no peer connects before the mode is set.
/// - A peer whose `getpeereid` uid differs from `allowedUID` is closed before any byte is read or written.
/// - `stop()` closes the socket and unlinks the path; call it when done (the accept source keeps the listener alive).
///
/// `@unchecked Sendable`: the listening fd and its read source are touched only on `queue` (a serial queue);
/// every other stored property is immutable or Sendable.
public final class UnixSocketListener: @unchecked Sendable {
    public let path: String
    public let allowedUID: uid_t
    /// Accepted, uid-checked connections. Finishes on `stop()`.
    public let connections: AsyncStream<UnixSocketConnection>

    private let fd: Int32
    private let inode: ino_t
    private let queue: DispatchQueue
    private let continuation: AsyncStream<UnixSocketConnection>.Continuation
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "transport")
    private let rejected = Mutex(0)

    // queue-only
    private var source: DispatchSourceRead?

    public init(path: String, allowedUID: uid_t = getuid()) throws(UnixSocketError) {
        var address = try UnixSocketSupport.address(path)
        self.path = path
        self.allowedUID = allowedUID

        var info = stat()
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw .notASocket(path) }
            guard unlink(path) == 0 else { throw .system(call: "unlink", errno: errno) }
        } else if errno != ENOENT {
            throw .system(call: "lstat", errno: errno)
        }

        let fd = try UnixSocketSupport.makeSocket(noSigPipe: false)
        func fail(_ call: String) -> UnixSocketError {
            let failure = errno
            Foundation.close(fd)
            return .system(call: call, errno: failure)
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw fail("bind") }
        guard chmod(path, 0o600) == 0 else {
            let error = fail("chmod")
            unlink(path)
            throw error
        }
        var boundInfo = stat()
        guard lstat(path, &boundInfo) == 0 else {
            let error = fail("lstat")
            unlink(path)
            throw error
        }
        guard listen(fd, 16) == 0 else {
            let error = fail("listen")
            unlink(path)
            throw error
        }
        self.fd = fd
        inode = boundInfo.st_ino
        queue = DispatchQueue(label: "fr.lauriat.tether.unix-listener")
        (connections, continuation) = AsyncStream.makeStream(of: UnixSocketConnection.self)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [self] in acceptAll() }
        source.setCancelHandler { [fd, continuation] in
            Foundation.close(fd)
            continuation.finish()
        }
        queue.sync { self.source = source }
        source.activate()
    }

    /// Peers closed because their uid did not match.
    public var rejectedCount: Int { rejected.withLock { $0 } }

    /// Stops accepting, closes the socket and removes the path (only if it is still this listener's socket).
    public func stop() {
        queue.sync {
            guard let source else { return }
            self.source = nil
            source.cancel()
            var info = stat()
            if lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFSOCK, info.st_ino == inode {
                unlink(path)
            }
        }
    }

    private func acceptAll() {
        while true {
            // accept and close-on-exec in one locked step (see `DescriptorCreationLock`).
            let accepted: (fd: Int32, errno: Int32, configured: UnixSocketError?) =
                DescriptorCreationLock.shared.withLock { _ in
                    let client = accept(fd, nil, nil)
                    guard client >= 0 else { return (client, errno, nil) }
                    let flags = fcntl(client, F_GETFD, 0)
                    if flags < 0 || fcntl(client, F_SETFD, flags | FD_CLOEXEC) != 0 {
                        return (client, 0, .system(call: "fcntl(F_SETFD)", errno: errno))
                    }
                    return (client, 0, nil)
                }
            let client = accepted.fd
            if client < 0 {
                errno = accepted.errno
                if errno == EINTR { continue }
                if errno != EAGAIN && errno != ECONNABORTED {
                    logger.error("accept failed, errno \(errno, privacy: .public)")
                }
                return
            }
            if let failure = accepted.configured {
                Foundation.close(client)
                logger.error("cannot configure an accepted socket: \(String(describing: failure), privacy: .public)")
                continue
            }
            guard let uid = UnixSocketSupport.peerUID(of: client), uid == allowedUID else {
                // Not a byte read or written: the peer only sees the close.
                Foundation.close(client)
                rejected.withLock { $0 += 1 }
                logger.notice("closed a local peer with a foreign uid")
                continue
            }
            do {
                try UnixSocketSupport.configure(client, noSigPipe: true)
            } catch {
                Foundation.close(client)
                logger.error("cannot configure an accepted socket: \(String(describing: error), privacy: .public)")
                continue
            }
            continuation.yield(UnixSocketConnection(fd: client, peerUID: uid))
        }
    }
}
