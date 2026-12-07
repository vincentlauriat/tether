#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
#if canImport(Security)
import Security
#endif
import SwiftASN1
import Synchronization
import TetherCore
import X509

/// Errors of identity creation, storage and loading.
public enum TLSIdentityError: Error, Sendable, Equatable {
    /// The stored key bytes are not a P-256 private key in x963 form.
    case invalidStoredKey
    /// The self-signed certificate could not be built or serialized.
    case certificate(String)
    /// A Security framework call failed (`SecCertificateCreateWithData`, `SecKeyCreateWithData`, `SecIdentityCreate`).
    case security(String)
    /// A Keychain call failed with this status (`OSStatus`), or a file key store call with this `errno`.
    case keyStore(Int32)
}

/// `host_id` / `device_id` (AD-9): the lowercase RFC 4648 base32 encoding, unpadded, of the first 16 bytes of the
/// SHA-256 of the certificate's DER SubjectPublicKeyInfo. Always 26 characters.
public enum PeerID {
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567".utf8)

    /// Lowercase RFC 4648 base32 without padding.
    public static func base32<Bytes: Sequence<UInt8>>(_ bytes: Bytes) -> String {
        var output: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[Int((buffer >> UInt32(bits)) & 0x1F)])
            }
        }
        if bits > 0 {
            output.append(alphabet[Int((buffer << UInt32(5 - bits)) & 0x1F)])
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// The id of the peer whose SPKI SHA-256 is `spkiHash`.
    public static func of(spkiHash: Data) -> String {
        base32(spkiHash.prefix(16))
    }
}

/// The SPKI pin (SHA-256 of the DER SubjectPublicKeyInfo) of P-256 keys and certificates.
public enum SPKIPin {
    /// The pin of a P-256 public key: `derRepresentation` is the DER SubjectPublicKeyInfo.
    public static func of(publicKey: P256.Signing.PublicKey) -> Data {
        Data(SHA256.hash(data: publicKey.derRepresentation))
    }

    /// The pin of a DER certificate's P-256 key, or `nil` when it is not a certificate with a P-256 key. Used where
    /// the TLS stack hands over raw certificates (the SwiftNIO listener of the Linux host).
    public static func of(certificateDER der: some Sequence<UInt8>) -> Data? {
        guard let certificate = try? Certificate(derEncoded: Array(der)),
              let publicKey = P256.Signing.PublicKey(certificate.publicKey) else { return nil }
        return of(publicKey: publicKey)
    }

    #if canImport(Security)
    /// The pin of a certificate's P-256 key, or `nil` when it has no P-256 key.
    public static func of(certificate: SecCertificate) -> Data? {
        guard let key = SecCertificateCopyKey(certificate),
              let raw = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              let publicKey = try? P256.Signing.PublicKey(x963Representation: raw) else { return nil }
        return of(publicKey: publicKey)
    }
    #endif
}

/// A P-256 key and its self-signed certificate, the identity a host or device presents over mutual TLS (AD-9, Q-2).
///
/// Only the raw private key is ever persisted (through a `HostKeyStore`); the certificate is minted again in memory
/// at every launch. The pin is the SPKI, so a re-minted certificate keeps the same pin and id (spike pitfall 4).
public struct TLSIdentity: Sendable {
    public let privateKey: P256.Signing.PrivateKey
    /// The DER self-signed certificate (v3, ECDSA-SHA256, serverAuth + clientAuth).
    public let certificateDER: Data
    /// SHA-256 of the DER SubjectPublicKeyInfo: the value peers pin.
    public let spkiHash: Data

    /// `host_id` or `device_id`.
    public var id: String { PeerID.of(spkiHash: spkiHash) }

    /// Wraps `privateKey` in a fresh self-signed certificate.
    public init(privateKey: P256.Signing.PrivateKey, commonName: String = "tether") throws(TLSIdentityError) {
        self.privateKey = privateKey
        spkiHash = SPKIPin.of(publicKey: privateKey.publicKey)
        do {
            let subject = try DistinguishedName { CommonName(commonName) }
            let now = Date()
            let certificate = try Certificate(
                version: .v3,
                serialNumber: Certificate.SerialNumber(),
                publicKey: .init(privateKey.publicKey),
                notValidBefore: now.addingTimeInterval(-3600),
                notValidAfter: now.addingTimeInterval(3600 * 24 * 365 * 10),
                issuer: subject,
                subject: subject,
                signatureAlgorithm: .ecdsaWithSHA256,
                extensions: try Certificate.Extensions {
                    Critical(BasicConstraints.notCertificateAuthority)
                    Critical(KeyUsage(digitalSignature: true))
                    try ExtendedKeyUsage([.serverAuth, .clientAuth])
                },
                issuerPrivateKey: .init(privateKey))
            var serializer = DER.Serializer()
            try serializer.serialize(certificate)
            certificateDER = Data(serializer.serializedBytes)
        } catch {
            throw .certificate(String(describing: error))
        }
    }

    /// A new random identity (tests, and the first start through `loadOrCreate`).
    public static func generate(commonName: String = "tether") throws(TLSIdentityError) -> TLSIdentity {
        try TLSIdentity(privateKey: P256.Signing.PrivateKey(), commonName: commonName)
    }

    /// The identity whose key `store` holds under `account`, creating and storing a new key on first use.
    public static func loadOrCreate(store: any HostKeyStore, account: String,
                                    commonName: String = "tether") throws(TLSIdentityError) -> TLSIdentity {
        if let raw = try store.loadKey(account: account) {
            guard let key = try? P256.Signing.PrivateKey(x963Representation: raw) else { throw .invalidStoredKey }
            return try TLSIdentity(privateKey: key, commonName: commonName)
        }
        let key = P256.Signing.PrivateKey()
        try store.saveKey(key.x963Representation, account: account)
        return try TLSIdentity(privateKey: key, commonName: commonName)
    }

    #if canImport(Security)
    /// The identity as a `SecIdentity`, built in memory with `SecIdentityCreate`; nothing touches the Keychain.
    public func secIdentity() throws(TLSIdentityError) -> SecIdentity {
        guard let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData) else {
            throw .security("SecCertificateCreateWithData failed")
        }
        // x963 (04 || X || Y || D) is the form SecKeyCreateWithData expects for EC private keys (spike pitfall 3).
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256,
        ]
        guard let key = SecKeyCreateWithData(privateKey.x963Representation as CFData, attributes as CFDictionary, nil)
        else {
            throw .security("SecKeyCreateWithData failed")
        }
        guard let identity = SecIdentityCreate(nil, certificate, key) else {
            throw .security("SecIdentityCreate failed")
        }
        return identity
    }
    #endif
}

/// Where an identity's raw P-256 private key (x963) lives. Nothing else about an identity is stored.
public protocol HostKeyStore: Sendable {
    /// The key stored under `account`, or `nil` when there is none.
    func loadKey(account: String) throws(TLSIdentityError) -> Data?
    /// Stores `key` under `account`, replacing any previous key.
    func saveKey(_ key: Data, account: String) throws(TLSIdentityError)
}

/// A key store that lives in memory only (tests, so they never touch the login keychain).
public final class InMemoryKeyStore: HostKeyStore {
    private let keys = Mutex<[String: Data]>([:])

    public init() {}

    public func loadKey(account: String) -> Data? {
        keys.withLock { $0[account] }
    }

    public func saveKey(_ key: Data, account: String) {
        keys.withLock { $0[account] = key }
    }

    /// Accounts holding a key.
    public var accounts: [String] {
        keys.withLock { $0.keys.sorted() }
    }
}

/// A key store of one file per account in a private directory (the Linux host, E05; there is no Keychain).
///
/// The directory is created `0700`; each key is written to a fresh `0600` temporary file opened with `O_EXCL`, then
/// renamed over the old one, so the key is never readable by others, not even for a moment, and never half-written.
public struct FileKeyStore: HostKeyStore {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Creates `directory` and every missing parent `0700`, top down; existing directories are left as they are.
    static func makePrivateDirectory(_ directory: URL) throws(TLSIdentityError) {
        var missing: [String] = []
        var cursor = directory.standardizedFileURL
        while true {
            let path = cursor.path(percentEncoded: false)
            var info = stat()
            if stat(path, &info) == 0 { break }
            guard errno == ENOENT else { throw .keyStore(errno) }
            missing.append(path)
            let parent = cursor.deletingLastPathComponent()
            guard parent.path(percentEncoded: false) != path else { break }
            cursor = parent
        }
        for path in missing.reversed() where mkdir(path, 0o700) != 0 && errno != EEXIST {
            throw .keyStore(errno)
        }
    }

    private func path(_ account: String) -> String {
        directory.appending(path: account + ".key").path(percentEncoded: false)
    }

    public func loadKey(account: String) throws(TLSIdentityError) -> Data? {
        let file = path(account)
        // No symlink: the key must be the file the store wrote, not one an attacker points it to.
        let descriptor = open(file, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw .keyStore(errno)
        }
        defer { close(descriptor) }
        // A key others could read (restored from a backup 0644, or not ours) is refused, not used.
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw .keyStore(errno) }
        guard info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw .keyStore(EPERM) }
        var bytes: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw .keyStore(errno)
            }
            if count == 0 { break }
            bytes.append(contentsOf: chunk[..<count])
        }
        return Data(bytes)
    }

    public func saveKey(_ key: Data, account: String) throws(TLSIdentityError) {
        try Self.makePrivateDirectory(directory)
        let final = path(account)
        let temporary = final + ".tmp-\(getpid())"
        unlink(temporary)
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw .keyStore(errno) }
        var failure: Int32 = 0
        key.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    failure = errno
                    return
                }
                offset += written
            }
        }
        if failure == 0, fsync(descriptor) != 0 { failure = errno }
        close(descriptor)
        if failure == 0, rename(temporary, final) != 0 { failure = errno }
        if failure != 0 {
            unlink(temporary)
            throw .keyStore(failure)
        }
    }
}

#if canImport(Security)
/// The Keychain key store (AD-13, INV-8): one generic password per account, readable after first unlock, never
/// synchronised or migrated to another device.
///
/// Keychain choice (story 1.6): the **login keychain**. The queries name no access group and do not set
/// `kSecUseDataProtectionKeychain`, so they work for an ad-hoc or Developer ID signed, non-sandboxed `tetherd`
/// without keychain entitlements. The data-protection keychain would need a `keychain-access-groups` entitlement
/// (and so a provisioning profile). The item's ACL trusts the binary that created it: an ad-hoc signature changes
/// at every rebuild, so a rebuilt `tetherd` may prompt once; a stable Developer ID signature does not.
public struct KeychainKeyStore: HostKeyStore {
    /// Account of the host identity key.
    public static let hostAccount = "host"

    public let service: String

    public init(service: String = TetherConstants.bundlePrefix + ".identity") {
        self.service = service
    }

    public func loadKey(account: String) throws(TLSIdentityError) -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            return result as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw .keyStore(status)
        }
    }

    public func saveKey(_ key: Data, account: String) throws(TLSIdentityError) {
        let match: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        var add = match
        add[kSecValueData] = key
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(match as CFDictionary, [kSecValueData: key] as CFDictionary)
        }
        guard status == errSecSuccess else { throw .keyStore(status) }
    }
}
#endif
