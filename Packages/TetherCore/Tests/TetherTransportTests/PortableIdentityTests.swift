#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
import TetherCore
@testable import TetherTransport

/// The identity pieces the Linux host relies on (E05), checked on every platform.
@Suite struct PortableIdentityTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "tether-keys-\(UUID().uuidString)")
    }

    private func mode(_ url: URL) throws -> mode_t {
        var info = stat()
        #expect(stat(url.path(percentEncoded: false), &info) == 0)
        return info.st_mode & 0o777
    }

    @Test func aDERCertificateHasThePinOfItsKey() throws {
        let identity = try TLSIdentity.generate()
        #expect(SPKIPin.of(certificateDER: identity.certificateDER) == identity.spkiHash)
    }

    @Test func bytesThatAreNotACertificateHaveNoPin() {
        #expect(SPKIPin.of(certificateDER: [0x30, 0x03, 0x02, 0x01, 0x01]) == nil)
    }

    @Test func aFileKeyStoreStartsEmpty() throws {
        let store = FileKeyStore(directory: temporaryDirectory())
        #expect(try store.loadKey(account: "host") == nil)
    }

    @Test func aStoredKeyReadsBackAndKeepsTheIdentity() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try TLSIdentity.loadOrCreate(store: FileKeyStore(directory: directory), account: "host")
        let second = try TLSIdentity.loadOrCreate(store: FileKeyStore(directory: directory), account: "host")
        #expect(first.spkiHash == second.spkiHash)
    }

    @Test func keysAreReadableByTheOwnerOnly() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileKeyStore(directory: directory)
        try store.saveKey(Data([1, 2, 3]), account: "host")
        #expect(try mode(directory) == 0o700)
        #expect(try mode(directory.appending(path: "host.key")) == 0o600)
    }

    @Test func missingParentDirectoriesAreCreatedPrivate() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "keys/identity", directoryHint: .isDirectory)
        try FileKeyStore(directory: directory).saveKey(Data([7]), account: "host")
        #expect(try FileKeyStore(directory: directory).loadKey(account: "host") == Data([7]))
        #expect(try mode(root.appending(path: "keys")) == 0o700)
        #expect(try mode(directory) == 0o700)
    }

    @Test func savingAgainReplacesTheKeyAndLeavesNoTemporaryFile() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileKeyStore(directory: directory)
        try store.saveKey(Data([1, 2, 3]), account: "host")
        try store.saveKey(Data([4, 5]), account: "host")
        #expect(try store.loadKey(account: "host") == Data([4, 5]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) == ["host.key"])
    }

    @Test func aKeyOthersCanReadIsRefused() throws {
        let store = FileKeyStore(directory: temporaryDirectory())
        try store.saveKey(Data("secret".utf8), account: "host")
        let file = store.directory.appending(path: "host.key").path(percentEncoded: false)
        #expect(chmod(file, 0o644) == 0)
        #expect(throws: TLSIdentityError.self, "a 0644 key is not used") { _ = try store.loadKey(account: "host") }
    }

    @Test func aKeyReachedThroughASymlinkIsRefused() throws {
        let store = FileKeyStore(directory: temporaryDirectory())
        try store.saveKey(Data("real".utf8), account: "real")
        let directory = store.directory.path(percentEncoded: false)
        #expect(symlink(directory + "/real.key", directory + "/host.key") == 0)
        #expect(throws: TLSIdentityError.self, "the store reads only its own files") {
            _ = try store.loadKey(account: "host")
        }
    }
}
