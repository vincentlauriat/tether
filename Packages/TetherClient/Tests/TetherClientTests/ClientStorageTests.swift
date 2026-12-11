import Foundation
import Testing
@testable import TetherClient

/// Each client app keeps its own files and Keychain items (epic-remote-mac-client story 1). Tether Remote runs
/// unsandboxed on a Mac that may also run tetherd: it must never read or write tetherd's `Application Support/Tether`
/// or its `fr.lauriat.tether.identity` Keychain service, and the iPhone/iPad app must keep its storage byte for byte.
@Suite struct ClientStorageTests {
    let support = URL(filePath: "/tmp/support", directoryHint: .isDirectory)

    @Test func remoteStorageNeverCollidesWithTetherdOrTheSharedClient() {
        let remote = ClientStorage.remote(applicationSupport: support)
        #expect(remote.directory.standardizedFileURL.path(percentEncoded: false)
                == "/tmp/support/fr.lauriat.tether.remote/")
        #expect(remote.directory.standardizedFileURL != support.appending(path: "Tether", directoryHint: .isDirectory)
            .standardizedFileURL, "tetherd's HostStorage root on an unsandboxed Mac")
        #expect(remote.directory != ClientStorage.shared.directory)
        #expect(remote.identityService == "fr.lauriat.tether.remote.identity")
        #expect(remote.hostPinService == "fr.lauriat.tether.remote.hosts")
        #expect(remote.identityService != "fr.lauriat.tether.identity", "tetherd's host key lives in this service")
        #expect(remote.hostPinService != "fr.lauriat.tether.hosts")
    }

    @Test func remoteFilesStayInsideItsDirectory() {
        let remote = ClientStorage.remote(applicationSupport: support)
        #expect(remote.hostsDirectory == remote.directory)
        #expect(remote.sessionCacheURL == remote.directory.appending(path: "sessions-cache.json"))
        #expect(remote.metricsURL == remote.directory.appending(path: "metrics.jsonl"))
    }

    @Test func sharedStorageKeepsTheLegacyValues() {
        let shared = ClientStorage.shared
        #expect(shared.identityService == "fr.lauriat.tether.identity")
        #expect(shared.hostPinService == "fr.lauriat.tether.hosts")
        #expect(shared.directory.lastPathComponent == "Tether")
        #expect(shared.hostsDirectory == shared.directory)
        #expect(shared.sessionCacheURL.lastPathComponent == "sessions-cache.json")
        #expect(shared.sessionCacheURL.deletingLastPathComponent().standardizedFileURL
                == shared.directory.standardizedFileURL)
        #expect(shared.metricsURL == URL.documentsDirectory.appending(path: "metrics.jsonl"))
    }
}
