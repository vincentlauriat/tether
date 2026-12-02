import Foundation

/// A reliable, ordered byte stream carrying TSP frames: the local Unix socket or a remote mutual-TLS connection.
///
/// `read()` returns the next bytes available, `nil` at EOF, on an error or once closed; one read at a time.
/// `write(_:)` sends every byte or throws; concurrent writes never interleave. `close()` is idempotent.
public protocol TSPByteStream: AnyObject, Sendable {
    func read() async -> Data?
    func write(_ data: Data) async throws
    func close()
}

extension UnixSocketConnection: TSPByteStream {}
