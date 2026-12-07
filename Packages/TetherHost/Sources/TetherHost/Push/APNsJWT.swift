#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import TetherCore

/// APNs provider authentication tokens (AD-11; Apple, "Establishing a token-based connection to APNs").
///
/// A token is a JWT: header `{"alg":"ES256","kid":<key id>}`, claims `{"iss":<team id>,"iat":<epoch s>}`, signed
/// with the `.p8` key; the signature is the raw 64-byte `r‖s`, base64url. Apple asks for a refresh no more than once
/// every 20 minutes and no less than once every 60; Tether reuses one token for 40 minutes.
public enum APNsJWT {
    /// Signs a token issued at `issuedAt` (seconds are truncated).
    public static func make(_ credentials: APNsCredentials, issuedAt: Date) throws -> String {
        let header = #"{"alg":"ES256","kid":"\#(credentials.keyID)"}"#
        let claims = #"{"iss":"\#(credentials.teamID)","iat":\#(Int64(issuedAt.timeIntervalSince1970.rounded(.down)))}"#
        let signingInput = Base64URL.encode(Data(header.utf8)) + "." + Base64URL.encode(Data(claims.utf8))
        let signature = try credentials.privateKey.signature(for: Data(signingInput.utf8))
        return signingInput + "." + Base64URL.encode(signature.rawRepresentation)
    }
}

/// The cached provider token (AD-11): minted on first use, reused for `reuse` (40 min), and never re-minted less
/// than `minimumAge` (20 min) after the previous one, so APNs never answers `TooManyProviderTokenUpdates`.
public struct APNsTokenCache: Sendable {
    public static let reuse: TimeInterval = 40 * 60
    public static let minimumAge: TimeInterval = 20 * 60

    private var current: (token: String, keyID: String, issuedAt: Date)?

    public init() {}

    /// When the cached token was minted, if there is one.
    public var issuedAt: Date? { current?.issuedAt }

    /// The token to send now: the cached one while younger than 40 minutes and minted with the same key, else a new
    /// one.
    public mutating func token(for credentials: APNsCredentials, now: Date) throws -> String {
        if let current, current.keyID == credentials.keyID, now.timeIntervalSince(current.issuedAt) < Self.reuse,
           now >= current.issuedAt {
            return current.token
        }
        let token = try APNsJWT.make(credentials, issuedAt: now)
        current = (token, credentials.keyID, now)
        return token
    }

    /// APNs answered `ExpiredProviderToken`: drops the token when it is at least 20 minutes old and returns true (the
    /// next `token` mints a fresh one); returns false when it is younger, so a refresh would be refused anyway.
    @discardableResult
    public mutating func expire(now: Date) -> Bool {
        guard let current else { return true }
        guard now.timeIntervalSince(current.issuedAt) >= Self.minimumAge else { return false }
        self.current = nil
        return true
    }

    /// Forgets the token (the key was replaced).
    public mutating func reset() {
        current = nil
    }
}
