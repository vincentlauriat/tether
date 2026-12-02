import Foundation

/// Why a `tether://pair` URI was refused.
public enum PairingURIError: Error, Sendable, Equatable {
    /// Not a `tether://pair` URI.
    case notPairingURI
    /// `v` is not a version this build speaks.
    case unsupportedVersion(String)
    /// A required parameter is absent.
    case missing(String)
    /// A parameter is present but malformed (wrong length, not a number, empty list…).
    case invalid(String)
}

/// The content of the pairing QR code (`docs/protocol/pairing-v1.md` §2):
/// `tether://pair?v=1&host=<host_id>&spki=<b64u>&addrs=<a,b>&port=<p>&otp=<b64u>&exp=<unix s>`.
///
/// `otp` is the pairing secret: `description` never prints it, and nothing should log `uri`.
public struct PairingInvitation: Sendable, Equatable {
    public static let version = 1
    /// Length of the one-time code in bytes.
    public static let otpLength = 16
    /// Length of an SPKI pin (SHA-256) in bytes.
    public static let spkiLength = 32

    /// `host_id`: base32 of the first 16 bytes of `hostSPKI` (AD-9).
    public var hostID: String
    /// SHA-256 of the host certificate's SubjectPublicKeyInfo: the pin the device checks.
    public var hostSPKI: Data
    /// Host addresses to try, in order (LAN first, then Tailscale). IP literals or host names, no brackets.
    public var addresses: [String]
    public var port: UInt16
    /// The one-time code: 16 random bytes, the HMAC key of the proof.
    public var otp: Data
    /// Expiry, Unix seconds.
    public var expiresAt: Int64
    /// The host's display name (`name`, optional): shown as "Paired with {name}" and in the device's host list.
    public var hostName: String?

    /// Longest display name kept, in characters (as for `PairComplete.device_name`).
    public static let maxNameLength = 64

    public init(hostID: String, hostSPKI: Data, addresses: [String], port: UInt16, otp: Data, expiresAt: Int64,
                hostName: String? = nil) {
        self.hostID = hostID
        self.hostSPKI = hostSPKI
        self.addresses = addresses
        self.port = port
        self.otp = otp
        self.expiresAt = expiresAt
        self.hostName = hostName.flatMap(Self.cleanName)
    }

    /// A display name as both sides keep it: control characters dropped, trimmed, at most `maxNameLength`
    /// characters; `nil` when nothing is left.
    public static func cleanName(_ name: String) -> String? {
        let visible = String(String.UnicodeScalarView(name.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }))
        let trimmed = String(visible.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The URI, parameters in the contract's order.
    public var uri: String {
        let fields: [(String, String)] = [
            ("v", String(Self.version)),
            ("host", hostID),
            ("spki", Base64URL.encode(hostSPKI)),
            ("addrs", addresses.map(Self.escape).joined(separator: ",")),
            ("port", String(port)),
            ("otp", Base64URL.encode(otp)),
            ("exp", String(expiresAt)),
        ] + (hostName.map { [("name", $0)] } ?? [])
        return "tether://pair?" + fields.map { "\($0.0)=\($0.0 == "addrs" ? $0.1 : Self.escape($0.1))" }
            .joined(separator: "&")
    }

    /// Parses a scanned URI. Unknown parameters are ignored (must-ignore); a repeated parameter keeps its first value.
    public init(uri: String) throws(PairingURIError) {
        guard let components = URLComponents(string: uri), components.scheme == "tether", components.host == "pair",
              components.path.isEmpty || components.path == "/" else {
            throw .notPairingURI
        }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] where query[item.name] == nil {
            query[item.name] = item.value ?? ""
        }
        func field(_ name: String) throws(PairingURIError) -> String {
            guard let value = query[name] else { throw .missing(name) }
            return value
        }
        let version = try field("v")
        guard version == String(Self.version) else { throw .unsupportedVersion(version) }
        let hostID = try field("host")
        guard hostID.count == 26, hostID.utf8.allSatisfy({ (0x61...0x7A).contains($0) || (0x32...0x37).contains($0) })
        else { throw .invalid("host") }
        guard let spki = Base64URL.decode(try field("spki")), spki.count == Self.spkiLength else {
            throw .invalid("spki")
        }
        let addresses = try field("addrs").split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard !addresses.isEmpty, addresses.allSatisfy({ !$0.isEmpty }) else { throw .invalid("addrs") }
        guard let port = UInt16(try field("port")), port != 0 else { throw .invalid("port") }
        guard let otp = Base64URL.decode(try field("otp")), otp.count == Self.otpLength else { throw .invalid("otp") }
        guard let expiresAt = Int64(try field("exp")), expiresAt > 0 else { throw .invalid("exp") }
        // `name` is optional and only displayed: a missing or unusable one never refuses the code.
        self.init(hostID: hostID, hostSPKI: spki, addresses: addresses, port: port, otp: otp, expiresAt: expiresAt,
                  hostName: query["name"])
    }

    /// Percent-encodes everything but RFC 3986 unreserved characters (so `,`, `:`, `%`, `&` and `=` are escaped).
    private static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

extension PairingInvitation: CustomStringConvertible, CustomDebugStringConvertible {
    /// Everything but the one-time code.
    public var description: String {
        "PairingInvitation(host: \(hostID), name: \(hostName ?? "-"), addrs: \(addresses), port: \(port), exp: \(expiresAt), otp: <redacted>)"
    }

    public var debugDescription: String { description }
}
