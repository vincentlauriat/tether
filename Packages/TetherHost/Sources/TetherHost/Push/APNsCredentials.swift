#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import TetherCore
import TetherTransport

/// Why APNs credentials were refused or could not be loaded. No case ever carries key material.
public enum APNsCredentialError: Error, Sendable, Equatable {
    /// The team id is not 10 characters `A–Z`, `0–9`.
    case invalidTeamID
    /// The key id is not 10 characters `A–Z`, `0–9`.
    case invalidKeyID
    /// The `.p8` content is not a PEM PKCS#8 P-256 private key.
    case invalidKey
    /// The `.p8` file could not be read.
    case unreadableFile
    /// The stored credentials are not readable as written by `APNsCredentialStore`.
    case corruptStore
    /// A Keychain call failed with this status.
    case keyStore(Int32)

    /// Text safe to show and log.
    public var message: String {
        switch self {
        case .invalidTeamID: "the team id must be 10 characters, A-Z and 0-9"
        case .invalidKeyID: "the key id must be 10 characters, A-Z and 0-9"
        case .invalidKey: "the file is not an APNs .p8 key (PEM PKCS#8, P-256)"
        case .unreadableFile: "the .p8 file could not be read"
        case .corruptStore: "the stored APNs key is not readable; import it again"
        case .keyStore(let status): "the Keychain refused the operation (OSStatus \(status))"
        }
    }
}

/// The owner's APNs token-auth key (AD-11, AD-13): team id, key id and the `.p8` P-256 signing key.
///
/// Its description is redacted so the key never reaches a log by accident (INV-8).
public struct APNsCredentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The 10-character Team ID (`iss`).
    public let teamID: String
    /// The 10-character Key ID (`kid`).
    public let keyID: String
    let privateKey: P256.Signing.PrivateKey

    /// The public half, to verify signatures (tests, diagnostics).
    public var publicKey: P256.Signing.PublicKey { privateKey.publicKey }

    public init(teamID: String, keyID: String, privateKey: P256.Signing.PrivateKey) throws(APNsCredentialError) {
        guard Self.isAppleID(teamID) else { throw .invalidTeamID }
        guard Self.isAppleID(keyID) else { throw .invalidKeyID }
        self.teamID = teamID
        self.keyID = keyID
        self.privateKey = privateKey
    }

    /// Credentials from the text of a `.p8` file (`-----BEGIN PRIVATE KEY-----`, PKCS#8).
    public init(teamID: String, keyID: String, p8 pem: String) throws(APNsCredentialError) {
        let trimmedTeam = teamID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isAppleID(trimmedTeam) else { throw .invalidTeamID }
        guard Self.isAppleID(trimmedKey) else { throw .invalidKeyID }
        let key: P256.Signing.PrivateKey
        do {
            key = try P256.Signing.PrivateKey(pemRepresentation: pem.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            throw .invalidKey
        }
        try self.init(teamID: trimmedTeam, keyID: trimmedKey, privateKey: key)
    }

    /// Apple's 10-character identifiers: `A–Z`, `0–9`.
    static func isAppleID(_ value: String) -> Bool {
        value.utf8.count == 10 && value.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) }
    }

    public var description: String { "APNsCredentials(team_id: \(teamID), key_id: \(keyID), key: redacted)" }
    public var debugDescription: String { description }
}

/// Keeps `APNsCredentials` in a `HostKeyStore`: in `tetherd` and `tether-push`, the login Keychain, generic password
/// service `fr.lauriat.tether.apns`, account `apns` (AD-13, INV-8). Nothing is written under the storage root.
///
/// The stored value is a small JSON object `{team_id, key_id, key}` whose `key` is the base64url raw P-256 scalar.
public struct APNsCredentialStore: Sendable {
    public static let keychainService = TetherConstants.bundlePrefix + ".apns"
    public static let account = "apns"

    private let store: any HostKeyStore

    public init(store: some HostKeyStore) {
        self.store = store
    }

    #if canImport(Security)
    /// The store `tetherd` and `tether-push` use.
    public static func keychain() -> APNsCredentialStore {
        APNsCredentialStore(store: KeychainKeyStore(service: keychainService))
    }
    #endif

    /// The store this platform's `tetherd` reads: the login Keychain on macOS; on Linux the `apns` file store under
    /// the default data directory, where `tetherd --keystore file` looks (E05).
    public static func platformDefault() -> APNsCredentialStore {
        #if canImport(Security)
        keychain()
        #else
        APNsCredentialStore(store: FileKeyStore(directory: HostStorage.defaultRoot
            .appending(path: "keys/apns", directoryHint: .isDirectory)))
        #endif
    }

    private struct Stored: Codable {
        var teamID: String
        var keyID: String
        var key: String

        enum CodingKeys: String, CodingKey {
            case teamID = "team_id"
            case keyID = "key_id"
            case key
        }
    }

    /// The stored credentials, or `nil` when none were imported.
    public func load() throws(APNsCredentialError) -> APNsCredentials? {
        let data: Data?
        do {
            data = try store.loadKey(account: Self.account)
        } catch {
            throw Self.mapped(error)
        }
        guard let data else { return nil }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data),
              let raw = Base64URL.decode(stored.key),
              let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) else {
            throw .corruptStore
        }
        do {
            return try APNsCredentials(teamID: stored.teamID, keyID: stored.keyID, privateKey: key)
        } catch {
            throw .corruptStore
        }
    }

    /// Replaces the stored credentials.
    public func save(_ credentials: APNsCredentials) throws(APNsCredentialError) {
        let stored = Stored(teamID: credentials.teamID, keyID: credentials.keyID,
                            key: Base64URL.encode(credentials.privateKey.rawRepresentation))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(stored) else { throw .corruptStore }
        do {
            try store.saveKey(data, account: Self.account)
        } catch {
            throw Self.mapped(error)
        }
    }

    /// Validates and stores a `.p8` given as text; returns the stored credentials.
    @discardableResult
    public func importKey(teamID: String, keyID: String, p8 pem: String) throws(APNsCredentialError) -> APNsCredentials {
        let credentials = try APNsCredentials(teamID: teamID, keyID: keyID, p8: pem)
        try save(credentials)
        return credentials
    }

    /// Validates and stores the `.p8` file at `url`.
    @discardableResult
    public func importKey(teamID: String, keyID: String, file url: URL) throws(APNsCredentialError) -> APNsCredentials {
        let pem: String
        do {
            let data = try Data(contentsOf: url)
            // A .p8 is a few hundred bytes; anything large is not one.
            guard data.count <= 16 * 1024, let text = String(data: data, encoding: .utf8) else { throw APNsCredentialError.invalidKey }
            pem = text
        } catch let error as APNsCredentialError {
            throw error
        } catch {
            throw .unreadableFile
        }
        return try importKey(teamID: teamID, keyID: keyID, p8: pem)
    }

    private static func mapped(_ error: TLSIdentityError) -> APNsCredentialError {
        if case .keyStore(let status) = error { return .keyStore(status) }
        return .corruptStore
    }
}
