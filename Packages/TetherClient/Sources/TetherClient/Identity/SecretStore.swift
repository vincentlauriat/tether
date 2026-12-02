import Foundation
import Security
import Synchronization
import TetherCore
import TetherTransport

/// Where the device keeps its secrets (INV-8): the device identity key and the host pins. One item per account.
/// Extends `HostKeyStore` (load/save) with removal and listing, which a device with several hosts needs.
public protocol SecretStore: HostKeyStore {
    /// Deletes the item under `account`; nothing happens when there is none.
    func deleteKey(account: String) throws(TLSIdentityError)
    /// Every account holding an item, sorted.
    func accounts() throws(TLSIdentityError) -> [String]
}

/// Secrets in memory only (tests and previews: nothing touches the Keychain).
public final class InMemorySecretStore: SecretStore {
    private let items = Mutex<[String: Data]>([:])

    public init() {}

    public func loadKey(account: String) -> Data? {
        items.withLock { $0[account] }
    }

    public func saveKey(_ key: Data, account: String) {
        items.withLock { $0[account] = key }
    }

    public func deleteKey(account: String) {
        _ = items.withLock { $0.removeValue(forKey: account) }
    }

    public func accounts() -> [String] {
        items.withLock { $0.keys.sorted() }
    }

    /// Every stored value (tests search them).
    public var values: [Data] {
        items.withLock { Array($0.values) }
    }
}

/// Secrets in the iOS Keychain (AD-13, INV-8): generic passwords of one service, readable after first unlock,
/// this device only, never synchronised. On iOS every app uses the data-protection keychain.
public struct KeychainSecretStore: SecretStore {
    /// The device identity key.
    public static let identityService = TetherConstants.bundlePrefix + ".identity"
    /// The host pins, one item per `host_id`.
    public static let hostPinService = TetherConstants.bundlePrefix + ".hosts"

    public let service: String

    public init(service: String) {
        self.service = service
    }

    private var keychain: KeychainKeyStore { KeychainKeyStore(service: service) }

    public func loadKey(account: String) throws(TLSIdentityError) -> Data? {
        try keychain.loadKey(account: account)
    }

    public func saveKey(_ key: Data, account: String) throws(TLSIdentityError) {
        try keychain.saveKey(key, account: account)
    }

    public func deleteKey(account: String) throws(TLSIdentityError) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .keyStore(status) }
    }

    public func accounts() throws(TLSIdentityError) -> [String] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            let items = result as? [[CFString: Any]] ?? []
            return items.compactMap { $0[kSecAttrAccount] as? String }.sorted()
        case errSecItemNotFound:
            return []
        default:
            throw .keyStore(status)
        }
    }
}

/// The device's own identity (AD-9, Q-2): one P-256 key created on first launch, kept as raw bytes in the
/// `SecretStore` (no Keychain identity item); the certificate is minted in memory at every launch, so the SPKI pin
/// and `device_id` never change.
public enum DeviceIdentity {
    public static let account = "device"

    public static func loadOrCreate(store: any SecretStore) throws(TLSIdentityError) -> TLSIdentity {
        try TLSIdentity.loadOrCreate(store: store, account: account, commonName: "tether-device")
    }
}
