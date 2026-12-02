import Foundation
import TetherCore

/// The device side of the content-free alerts (E03 story 4, `docs/contracts/push-payload.md`): the token as the host
/// stores it, and what a tapped alert points at. Nothing here reads agent content: the payload holds only opaque ids.
public enum PushDevice {
    /// The APNs token as lowercase hex, as `PushRegister.token` carries it.
    public static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    /// `sandbox` for debug builds (development `aps-environment`), `production` for TestFlight and the App Store.
    public static func environment(debug: Bool) -> PushEnvironment {
        debug ? .sandbox : .production
    }
}

/// Where a tapped alert leads: the host (`aps.thread-id`, the opaque host id), the session and, for an approval,
/// the request. Built from the notification's `userInfo`; anything malformed gives `nil` (the app then just opens).
public struct PushRoute: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case approval, input, error
    }

    public var hostID: String
    public var kind: Kind?
    public var sessionID: WireID
    public var requestID: WireID?

    public init(hostID: String, kind: Kind?, sessionID: WireID, requestID: WireID? = nil) {
        self.hostID = hostID
        self.kind = kind
        self.sessionID = sessionID
        self.requestID = requestID
    }

    public init?(userInfo: [AnyHashable: Any]) {
        guard let aps = userInfo["aps"] as? [String: Any], let hostID = aps["thread-id"] as? String, !hostID.isEmpty,
              let tether = userInfo["tether"] as? [String: Any],
              let session = (tether["session_id"] as? String).flatMap(WireID.init(string:)) else { return nil }
        self.hostID = hostID
        kind = (tether["kind"] as? String).flatMap(Kind.init(rawValue:))
        sessionID = session
        requestID = (tether["request_id"] as? String).flatMap(WireID.init(string:))
    }
}
