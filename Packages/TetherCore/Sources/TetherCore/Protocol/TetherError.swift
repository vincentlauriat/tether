import Foundation

/// Every error TetherCore raises, mapped to the dotted wire codes of `docs/protocol/tsp-v1.md`.
///
/// Codec APIs throw this type with typed throws, so a caller never sees a Foundation
/// `DecodingError` or `EncodingError`.
public enum TetherError: Error, Sendable, Equatable, Hashable, CaseIterable {
    /// A frame header announces `length` above 1 MiB, or an encoded frame would exceed it.
    case frameTooLarge
    /// Framing is broken: `length < 2`, or a data frame is shorter than its header or longer than 64 KiB.
    case malformedFrame
    /// A control payload is not valid JSON for its type, or misses a required key.
    case malformedPayload
    /// The encoder refused a data frame carrying more than 64 KiB of bytes.
    case payloadTooLarge
    /// The peers share no major protocol version.
    case incompatible
    /// A sequence counter would pass `UInt64.max`.
    case sequenceOverflow
    /// The peer is not paired or not allowed to send this message.
    case unauthorized
    /// The message names a session the host does not know.
    case sessionNotFound
    /// An approval answer arrived for a request that is no longer pending.
    case approvalNotPending
    /// A `host.*` message arrived on a connection that is not the local Unix socket.
    case hostOnly
    /// The pairing proof did not verify.
    case pairingFailed
    /// An unexpected internal failure on the sender.
    case internalError
    /// `host.key_import` refused: the team id, key id or `.p8` key is not valid. Nothing was stored.
    case pushKeyInvalid
    /// `SessionRestart` could not launch the command again (its directory or program is gone). The old session stays,
    /// ended.
    case sessionLaunchFailed
    /// `FolderList` named a path that is missing, not a folder, or cannot be read.
    case folderUnreadable

    /// The dotted wire code carried by `Error{code}`.
    public var wireCode: String {
        switch self {
        case .frameTooLarge: "frame.too_large"
        case .malformedFrame: "frame.malformed"
        case .malformedPayload: "payload.malformed"
        case .payloadTooLarge: "payload.too_large"
        case .incompatible: "proto.incompatible"
        case .sequenceOverflow: "seq.overflow"
        case .unauthorized: "auth.unauthorized"
        case .sessionNotFound: "session.not_found"
        case .approvalNotPending: "approval.not_pending"
        case .hostOnly: "host.local_only"
        case .pairingFailed: "pair.failed"
        case .internalError: "internal"
        case .pushKeyInvalid: "push.key_invalid"
        case .sessionLaunchFailed: "session.launch_failed"
        case .folderUnreadable: "folder.unreadable"
        }
    }

    /// Whether the sender closes the connection after sending this error.
    public var isFatal: Bool {
        switch self {
        case .frameTooLarge, .malformedFrame, .malformedPayload, .payloadTooLarge, .incompatible,
             .sequenceOverflow, .unauthorized, .pairingFailed, .internalError:
            true
        case .sessionNotFound, .approvalNotPending, .hostOnly, .pushKeyInvalid, .sessionLaunchFailed, .folderUnreadable:
            false
        }
    }

    /// The error for a wire code, or `nil` for a code this build does not know (must-ignore).
    public init?(wireCode: String) {
        guard let match = Self.allCases.first(where: { $0.wireCode == wireCode }) else { return nil }
        self = match
    }
}
