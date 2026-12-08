import Foundation
import Synchronization
import Testing
@testable import TetherHost

/// `tetherd pair|devices|revoke`: one implementation for the Linux executable and the tetherd inside Tether.app, so a
/// Mac reached over SSH pairs from the terminal like the Linux host does.
@Suite struct HostControlCLITests {
    /// What a command printed, split by stream.
    final class Captured: Sendable {
        let lines = Mutex<(out: [String], err: [String])>(([], []))
        var io: HostControlCLI.IO {
            HostControlCLI.IO(out: { line in self.lines.withLock { $0.out.append(line) } },
                              err: { line in self.lines.withLock { $0.err.append(line) } })
        }
        var out: String { lines.withLock { $0.out.joined(separator: "\n") } }
        var err: String { lines.withLock { $0.err.joined(separator: "\n") } }
    }

    private func options(root: URL) -> HostDaemon.Options {
        HostDaemon.Options(dataDirectory: root, socketPath: shortSocketPath(), tspPort: 0, hookSocketPath: shortSocketPath(),
                           keyStore: .memory, advertise: false, loopbackOnly: true, hostVersion: "9", hostName: "CLI Mac")
    }

    @Test func onlyTheControlCommandsAreHandled() {
        for command in ["pair", "devices", "revoke"] { #expect(HostControlCLI.handles(command)) }
        for other in ["run", "hooks", "--socket", "", "--loopback-only"] { #expect(!HostControlCLI.handles(other)) }
    }

    @Test func pairPrintsTheQRAndTheLinkFromTheRunningHost() async throws {
        try await withTempRoot { root in
            let host = try await HostDaemon.start(options(root: root), idleSleepAssertion: FakeAssertion())
            let captured = Captured()
            let rendered = Mutex<String?>(nil)
            let status = await HostControlCLI.run(["pair", "--socket", host.socketPath], environment: [:], io: captured.io,
                                                  qrCode: { uri in rendered.withLock { $0 = uri }; return "▀▄ QR ▄▀" })
            #expect(status == 0)
            let uri = try #require(rendered.withLock { $0 })
            #expect(uri.hasPrefix("tether://pair"), "the QR encodes the pairing link")
            #expect(captured.out.contains("▀▄ QR ▄▀"))
            #expect(captured.out.contains(uri), "the link is printed too, for a phone that opens it")
            #expect(captured.err.isEmpty)

            let cancel = await HostControlCLI.run(["pair", "--cancel", "--socket", host.socketPath], environment: [:],
                                                  io: Captured().io)
            #expect(cancel == 0)
            await host.stop()
        }
    }

    @Test func pairWithNoQRRendererStillPrintsTheLink() async throws {
        try await withTempRoot { root in
            let host = try await HostDaemon.start(options(root: root), idleSleepAssertion: FakeAssertion())
            let captured = Captured()
            let status = await HostControlCLI.run(["pair", "--socket", host.socketPath], environment: [:], io: captured.io,
                                                  qrCode: { _ in nil })
            #expect(status == 0)
            #expect(captured.out.contains("tether://pair"))
            await host.stop()
        }
    }

    @Test func devicesOnAFreshHostSaysNoneArePaired() async throws {
        try await withTempRoot { root in
            let host = try await HostDaemon.start(options(root: root), idleSleepAssertion: FakeAssertion())
            let captured = Captured()
            let status = await HostControlCLI.run(["devices", "--socket", host.socketPath], environment: [:], io: captured.io)
            #expect(status == 0)
            #expect(captured.out.contains("No paired device"))
            await host.stop()
        }
    }

    @Test func noRunningHostFailsWithAPlainMessage() async throws {
        let captured = Captured()
        let status = await HostControlCLI.run(["pair", "--socket", shortSocketPath()], environment: [:], io: captured.io,
                                              qrCode: { _ in nil })
        #expect(status == 1)
        #expect(captured.err.contains("not running"))
    }

    @Test func revokeWithoutADeviceIsAUsageError() async {
        let captured = Captured()
        #expect(await HostControlCLI.run(["revoke"], environment: [:], io: captured.io) == 64)
        #expect(captured.err.contains("usage"))
    }

    @Test func theSocketFollowsTheDataDirectory() {
        #expect(HostControlCLI.socketPath([], environment: ["TETHER_DATA_DIR": "/srv/t"]) == "/srv/t/tetherd.sock")
        #expect(HostControlCLI.socketPath(["--data-dir", "/d"], environment: ["TETHER_DATA_DIR": "/srv/t"]) == "/d/tetherd.sock")
        #expect(HostControlCLI.socketPath(["--socket", "/s.sock", "--data-dir", "/d"], environment: [:]) == "/s.sock")
        #expect(HostControlCLI.socketPath([], environment: [:])
                == HostStorage.defaultRoot.appending(path: "tetherd.sock").path(percentEncoded: false))
    }

    #if canImport(CoreImage)
    /// A Mac has no qrencode: the QR is drawn from CoreImage, two modules per character row.
    @Test func aMacDrawsTheQRWithoutQrencode() throws {
        let art = try #require(TerminalQR.coreImage("tether://pair?code=123456"))
        let rows = art.split(separator: "\n")
        #expect(rows.count > 10)
        #expect(Set(rows.map { $0.count }).count == 1, "every row is as wide")
        #expect(art.contains("█") || art.contains("▀") || art.contains("▄"))
    }
    #endif
}
