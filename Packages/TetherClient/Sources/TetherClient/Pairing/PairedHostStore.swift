import Foundation
import Synchronization
import TetherCore
import TetherTransport

/// A host this device is paired with: the non-secret part, kept in the App Group cache (spine §Storage). The SPKI
/// pin that authenticates it lives in the `SecretStore`, never here.
public struct PairedHost: Sendable, Equatable, Codable, Identifiable {
    /// `host_id` (AD-9).
    public var hostID: String
    /// The name shown in the app ("Paired with {name}").
    public var name: String
    /// Addresses to race, in order (LAN first, then Tailscale), as the QR carried them.
    public var addresses: [String]
    public var port: UInt16
    /// Unix ms, from `PairAccepted.paired_at`.
    public var pairedAt: Int64
    /// The host refused this device's certificate (Settings → Devices → Remove on the Mac): no more retries until
    /// the owner pairs again.
    public var revoked: Bool

    public var id: String { hostID }

    public init(hostID: String, name: String, addresses: [String], port: UInt16, pairedAt: Int64,
                revoked: Bool = false) {
        self.hostID = hostID
        self.name = name
        self.addresses = addresses
        self.port = port
        self.pairedAt = pairedAt
        self.revoked = revoked
    }

    enum CodingKeys: String, CodingKey {
        case hostID = "host_id"
        case name, addresses, port
        case pairedAt = "paired_at"
        case revoked
    }
}

/// Errors of the paired-host store.
public enum PairedHostStoreError: Error, Sendable, Equatable {
    case secrets(TLSIdentityError)
    /// The cache file could not be read or written.
    case cache(String)
}

/// The paired hosts: each host's SPKI pin in the `SecretStore` (account = `host_id`) and its addresses, port and name
/// in `hosts.json` in the App Group container. A host is listed only when both halves exist.
///
/// `Sendable`: every access to the file goes through `lock`.
public final class PairedHostStore: Sendable {
    public static let appGroup = "group.fr.lauriat.tether"
    public static let cacheFileName = "hosts.json"

    public let cacheURL: URL
    private let secrets: any SecretStore
    private let lock = Mutex(())

    public init(secrets: any SecretStore, directory: URL) {
        self.secrets = secrets
        cacheURL = directory.appending(path: Self.cacheFileName)
    }

    /// The App Group container (`group.fr.lauriat.tether`) when the app has the entitlement, else Application Support.
    public static func defaultDirectory() -> URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? URL.applicationSupportDirectory
        return base.appending(path: "Tether", directoryHint: .isDirectory)
    }

    private struct CacheFile: Codable {
        var version = 1
        var hosts: [PairedHost] = []
    }

    /// The paired hosts, in pairing order.
    public func hosts() throws(PairedHostStoreError) -> [PairedHost] {
        try lock.withLock { _ throws(PairedHostStoreError) in
            let pinned = Set(try secretAccounts())
            return try readCache().hosts.filter { pinned.contains($0.hostID) }
        }
    }

    /// The SPKI pin of `hostID`, or `nil` when it is not paired.
    public func pin(for hostID: String) throws(PairedHostStoreError) -> Data? {
        do {
            return try secrets.loadKey(account: hostID)
        } catch {
            throw .secrets(error)
        }
    }

    /// Records a new pairing (or replaces an earlier one with the same host): pin first, then the cache. A failed
    /// cache write deletes the pin again, so nothing half-stored remains.
    public func save(_ host: PairedHost, pin: Data) throws(PairedHostStoreError) {
        try lock.withLock { _ throws(PairedHostStoreError) in
            try saveSecret(pin, account: host.hostID)
            do throws(PairedHostStoreError) {
                var file = try readCache()
                file.hosts.removeAll { $0.hostID == host.hostID }
                file.hosts.append(host)
                try writeCache(file)
            } catch {
                try? secrets.deleteKey(account: host.hostID)
                throw error
            }
        }
    }

    /// Forgets `hostID`: its pin and its cache entry. Other hosts are untouched.
    public func remove(_ hostID: String) throws(PairedHostStoreError) {
        try lock.withLock { _ throws(PairedHostStoreError) in
            try deleteSecret(account: hostID)
            var file = try readCache()
            file.hosts.removeAll { $0.hostID == hostID }
            try writeCache(file)
        }
    }

    /// Renames `hostID` (the host's `Welcome.host_name` changed). Returns true when the stored name changed.
    @discardableResult
    public func rename(_ hostID: String, to name: String) throws(PairedHostStoreError) -> Bool {
        try lock.withLock { _ throws(PairedHostStoreError) in
            var file = try readCache()
            guard let index = file.hosts.firstIndex(where: { $0.hostID == hostID }),
                  file.hosts[index].name != name else { return false }
            file.hosts[index].name = name
            try writeCache(file)
            return true
        }
    }

    /// At most this many stored addresses per host.
    public static let maxAddresses = 8

    /// Folds the host's current addresses (`Welcome.host_addrs`) into the stored ones: the current ones first, in
    /// the host's order, then the earlier ones not among them, at most `maxAddresses`. Earlier addresses are kept so
    /// one connection made while the Mac lacked an address (Tailscale down) does not lose the remote path. Empty
    /// entries are dropped. Returns true when the stored list changed.
    @discardableResult
    public func refreshAddresses(_ hostID: String, current: [String]) throws(PairedHostStoreError) -> Bool {
        try lock.withLock { _ throws(PairedHostStoreError) in
            var file = try readCache()
            guard let index = file.hosts.firstIndex(where: { $0.hostID == hostID }) else { return false }
            let merged = Self.merged(current: current, stored: file.hosts[index].addresses)
            guard !merged.isEmpty, merged != file.hosts[index].addresses else { return false }
            file.hosts[index].addresses = merged
            try writeCache(file)
            return true
        }
    }

    static func merged(current: [String], stored: [String]) -> [String] {
        var seen = Set<String>()
        let all = (current + stored).filter { !$0.isEmpty && $0.count <= 253 && seen.insert($0).inserted }
        return Array(all.prefix(maxAddresses))
    }

    /// Marks `hostID` revoked (or clears the mark).
    public func setRevoked(_ hostID: String, _ revoked: Bool) throws(PairedHostStoreError) {
        try lock.withLock { _ throws(PairedHostStoreError) in
            var file = try readCache()
            guard let index = file.hosts.firstIndex(where: { $0.hostID == hostID }) else { return }
            file.hosts[index].revoked = revoked
            try writeCache(file)
        }
    }

    private func saveSecret(_ value: Data, account: String) throws(PairedHostStoreError) {
        do {
            try secrets.saveKey(value, account: account)
        } catch {
            throw .secrets(error)
        }
    }

    private func deleteSecret(account: String) throws(PairedHostStoreError) {
        do {
            try secrets.deleteKey(account: account)
        } catch {
            throw .secrets(error)
        }
    }

    private func secretAccounts() throws(PairedHostStoreError) -> [String] {
        do {
            return try secrets.accounts()
        } catch {
            throw .secrets(error)
        }
    }

    private func readCache() throws(PairedHostStoreError) -> CacheFile {
        guard FileManager.default.fileExists(atPath: cacheURL.path(percentEncoded: false)) else { return CacheFile() }
        do {
            return try JSONDecoder().decode(CacheFile.self, from: Data(contentsOf: cacheURL))
        } catch {
            throw .cache("cannot read \(Self.cacheFileName)")
        }
    }

    private func writeCache(_ file: CacheFile) throws(PairedHostStoreError) {
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            var options: Data.WritingOptions = [.atomic]
            #if os(iOS)
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
            #endif
            try encoder.encode(file).write(to: cacheURL, options: options)
        } catch {
            throw .cache("cannot write \(Self.cacheFileName)")
        }
    }
}
