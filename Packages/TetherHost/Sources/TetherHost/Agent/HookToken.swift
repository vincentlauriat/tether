import Foundation
#if canImport(Security)
import Security
#endif
import TetherCore
import TetherTransport

/// The per-install hook bearer token (AD-10, AD-13): 256 random bits, kept only in the Keychain and exported into each
/// hosted PTY as `TETHER_HOOK_TOKEN` (64 lowercase hex digits).
///
/// Its description is redacted so it never reaches a log by accident.
public struct HookToken: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Keychain service of the token (a generic password, account `hook`).
    public static let keychainService = TetherConstants.bundlePrefix + ".hook"
    public static let account = "hook"
    public static let byteCount = 32
    /// Environment variable that carries the token into hosted sessions.
    public static let environmentKey = "TETHER_HOOK_TOKEN"

    private let bytes: [UInt8]

    /// The token as exported: 64 lowercase hex digits.
    public var value: String { bytes.map { String(format: "%02x", $0) }.joined() }

    public init?(bytes: some Collection<UInt8>) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = Array(bytes)
    }

    /// A new random token.
    public static func random() -> HookToken {
        #if canImport(Security)
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        #else
        // `SystemRandomNumberGenerator` reads `getrandom(2)` on Linux: a cryptographically secure source.
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<byteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        #endif
        return HookToken(bytes: bytes)!
    }

    /// The token stored in `store`, or a new one saved there first. Pass a `KeychainKeyStore(service:
    /// HookToken.keychainService)` in `tetherd`; tests pass an `InMemoryKeyStore`.
    public static func loadOrCreate(store: some HostKeyStore) throws(TLSIdentityError) -> HookToken {
        if let data = try store.loadKey(account: account), let token = HookToken(bytes: data) {
            return token
        }
        let token = random()
        try store.saveKey(Data(token.bytes), account: account)
        return token
    }

    /// Whether `header` is exactly `Bearer <token>`, compared in constant time over the token.
    public func authorizes(_ header: String?) -> Bool {
        guard let header else { return false }
        let prefix = "Bearer "
        guard header.hasPrefix(prefix) else { return false }
        let presented = Array(header.utf8.dropFirst(prefix.utf8.count))
        let expected = Array(value.utf8)
        guard presented.count == expected.count else { return false }
        var difference: UInt8 = 0
        for index in expected.indices {
            difference |= presented[index] ^ expected[index]
        }
        return difference == 0
    }

    public var description: String { "HookToken(redacted)" }
    public var debugDescription: String { description }
}
