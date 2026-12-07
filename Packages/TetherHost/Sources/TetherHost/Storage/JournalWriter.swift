#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// The append-only output journal `sessions/<id>/scrollback.log` (AD-13).
///
/// Invariant: the file holds exactly `output[startSeq ..< startSeq + fileSize]`.
/// - Bytes are buffered and written when 64 KiB are pending or when the owner's timer calls `flush()`.
/// - Past `cap`, the file is rewritten to keep its last 3/4 of `cap` (hysteresis, so a full journal is not
///   rewritten on every flush), renamed atomically over the old one, and `startSeq` advances.
///
/// Owned by one `SessionActor`; not thread-safe.
final class JournalWriter {
    static let flushThreshold = 64 * 1024

    let url: URL
    let cap: Int
    /// `out_seq` of the first byte in the file.
    private(set) var startSeq: UInt64
    /// Bytes in the file.
    private(set) var fileSize: Int = 0
    private var pending = Data()
    private var fd: Int32

    /// Creates (or truncates) the journal file, mode 0600.
    init(url: URL, cap: Int, startSeq: UInt64 = 0) throws(HostSessionError) {
        self.url = url
        self.cap = max(cap, 1)
        self.startSeq = startSeq
        fd = try HostStorage.openPrivateFile(url, flags: O_APPEND | O_TRUNC)
    }

    deinit {
        if fd >= 0 { Foundation.close(fd) }
    }

    /// Bytes not yet written to the file.
    var pendingCount: Int { pending.count }

    /// Buffers `data`; flushes once 64 KiB are pending.
    /// - Returns: true when a flush moved `startSeq` (the owner then rewrites `meta.json`).
    @discardableResult
    func append(_ data: Data) throws(HostSessionError) -> Bool {
        pending.append(data)
        return pending.count >= Self.flushThreshold ? try flush() : false
    }

    /// Writes the pending bytes, then truncates from the head if the file is past the cap.
    /// - Returns: true when `startSeq` moved.
    @discardableResult
    func flush() throws(HostSessionError) -> Bool {
        guard fd >= 0 else { return false }
        if !pending.isEmpty {
            let path = url.path(percentEncoded: false)
            try pending.withUnsafeBytes { (bytes) throws(HostSessionError) in
                try HostStorage.writeAll(fd, bytes, path: path)
            }
            fileSize += pending.count
            pending.removeAll(keepingCapacity: true)
        }
        guard fileSize > cap else { return false }
        try truncateHead(keeping: cap / 4 * 3)
        return true
    }

    /// Flushes and closes the file. Later appends are ignored.
    func close() throws(HostSessionError) {
        defer {
            if fd >= 0 { Foundation.close(fd) }
            fd = -1
        }
        try flush()
    }

    private func truncateHead(keeping keep: Int) throws(HostSessionError) {
        let path = url.path(percentEncoded: false)
        let dropped = fileSize - keep
        var tail = Data(count: keep)
        if keep > 0 {
            let readFD = open(path, O_RDONLY | O_CLOEXEC)
            guard readFD >= 0 else { throw .storage(path: path, errno: errno) }
            defer { Foundation.close(readFD) }
            var offset = 0
            let failure: Int32? = tail.withUnsafeMutableBytes { buffer in
                while offset < keep {
                    let n = pread(readFD, buffer.baseAddress! + offset, keep - offset, off_t(dropped + offset))
                    if n > 0 {
                        offset += n
                    } else if n < 0 && errno == EINTR {
                        continue
                    } else {
                        return n < 0 ? errno : EIO
                    }
                }
                return nil
            }
            if let failure { throw .storage(path: path, errno: failure) }
        }
        try HostStorage.writeAtomically(tail, to: url)
        // The old descriptor now points at the unlinked file: reopen the new one for appending.
        let newFD = try HostStorage.openPrivateFile(url, flags: O_APPEND)
        Foundation.close(fd)
        fd = newFD
        startSeq += UInt64(dropped)
        fileSize = keep
    }
}
