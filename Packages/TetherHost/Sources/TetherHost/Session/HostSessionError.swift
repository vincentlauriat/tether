import Foundation

/// Errors of the host session layer (PTY spawn, storage, session registry).
public enum HostSessionError: Error, Sendable, Equatable {
    /// `argv` was empty, or its first element was.
    case emptyCommand
    /// `argv[0]` is not an executable file, or was not found in `PATH`.
    case executableNotFound(String)
    /// The requested working directory is not a directory.
    case invalidWorkingDirectory(String)
    /// `forkpty` or the master's `fcntl` failed with this errno.
    case spawnFailed(errno: Int32)
    /// The session has exited or is being torn down; it takes no input.
    case sessionExited
    /// The registry has been shut down and creates no session.
    case registryClosed
    /// A host storage file operation failed (`path`, errno).
    case storage(path: String, errno: Int32)
}
