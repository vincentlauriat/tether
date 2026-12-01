import Foundation

/// Which side sends a message.
public enum MessageDirection: Sendable, Equatable, Hashable {
    case clientToHost
    case hostToClient
    case both
}
