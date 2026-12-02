import Darwin
import Foundation
import Testing
import TetherClient
import TetherCore
import TetherTransport
@testable import TetherHost

@Suite struct HostDaemonTests {
    @Test func constants() {
        #expect(HostDaemon.logCategory == "host")
        #expect(HostDaemon.hookHTTPVersion == .http1_1)
    }

    @Test func screenModelDefaultsToEightyByTwentyFour() {
        let model = SwiftTermScreenModel()
        #expect(model.terminalOptions.cols == 80)
        #expect(model.terminalOptions.rows == 24)
    }

    // MARK: - Options

    @Test func defaultOptionsAreProduction() throws {
        let options = try HostDaemon.Options.parse([], environment: [:], hostVersion: "7")
        #expect(options.dataDirectory == HostStorage.defaultRoot)
        #expect(options.socketPath == nil)
        #expect(options.tspPort == nil)
        #expect(options.hookPort == nil)
        #expect(options.keyStore == .keychain)
        #expect(options.advertise)
        #expect(!options.loopbackOnly)
        #expect(options.hostVersion == "7")
    }

    @Test func everyFlagParses() throws {
        let options = try HostDaemon.Options.parse(
            ["--data-dir", "/tmp/x", "--socket", "/tmp/x.sock", "--tsp-port", "17341", "--hook-port", "0",
             "--keystore", "memory", "--no-bonjour", "--loopback-only", "--host-version", "42",
             "--host-name", "Smoke Mac", "--push-record", "/tmp/x/pushes.jsonl"],
            environment: [:])
        #expect(options.pushRecordFile?.path(percentEncoded: false) == "/tmp/x/pushes.jsonl")
        #expect(options.dataDirectory.path(percentEncoded: false).hasPrefix("/tmp/x"))
        #expect(options.socketPath == "/tmp/x.sock")
        #expect(options.tspPort == 17341)
        #expect(options.hookPort == 0)
        #expect(options.keyStore == .memory)
        #expect(!options.advertise)
        #expect(options.loopbackOnly)
        #expect(options.hostVersion == "42")
        #expect(options.hostName == "Smoke Mac")
    }

    @Test func environmentSetsTheDataDirectory() throws {
        let options = try HostDaemon.Options.parse([], environment: ["TETHER_DATA_DIR": "/tmp/env-root"])
        #expect(options.dataDirectory.path(percentEncoded: false).hasPrefix("/tmp/env-root"))
    }

    @Test(arguments: [
        (["--bogus"], HostDaemon.OptionsError.unknownArgument("--bogus")),
        (["--socket"], .missingValue("--socket")),
        (["--tsp-port", "x"], .invalidValue("--tsp-port", "x")),
        (["--hook-port", "70000"], .invalidValue("--hook-port", "70000")),
        (["--keystore", "files"], .invalidValue("--keystore", "files")),
    ])
    func badCommandLinesAreRefused(arguments: [String], expected: HostDaemon.OptionsError) {
        #expect(throws: expected) { try HostDaemon.Options.parse(arguments, environment: [:]) }
    }

    // MARK: - Boot

    private func options(root: URL) -> HostDaemon.Options {
        HostDaemon.Options(dataDirectory: root, socketPath: shortSocketPath(), tspPort: 0, hookPort: 0,
                           keyStore: .memory, advertise: false, loopbackOnly: true, hostVersion: "9", hostName: "Smoke Mac")
    }

    @Test func bootServesEveryListenerAndStopsClean() async throws {
        try await withTempRoot { root in
            let assertion = FakeAssertion()
            let host = try await HostDaemon.start(options(root: root), idleSleepAssertion: assertion)
            #expect(host.idleSleep != nil, "prevent_idle_sleep is on by default")
            #expect(host.tspPort != 0)
            #expect(host.hookPort != 0)
            #expect(tcpConnects(host: "127.0.0.1", port: host.tspPort))
            #expect(tcpConnects(host: "127.0.0.1", port: host.hookPort))

            let client = HostConnection(appVersion: "test")
            let log = EventLog(client)
            let welcome = try await client.connect(socketPath: host.socketPath)
            #expect(welcome.hostID == host.identity.id)
            #expect(welcome.hostVersion == "9")
            #expect(welcome.hostName == "Smoke Mac")
            let session = try await client.createSession(argv: ["/bin/echo", "daemon-boot-ok"])
            try await client.attach(session.sessionID)
            try await waitUntil("echo output") { await log.text(session.sessionID).contains("daemon-boot-ok") }
            await client.disconnect()
            await log.stop()

            await host.stop()
            #expect(!FileManager.default.fileExists(atPath: host.socketPath), "socket removed on stop")
            // Listener teardown completes asynchronously in Network.framework and NIO.
            try await waitUntil("listeners closed") {
                !tcpConnects(host: "127.0.0.1", port: host.tspPort) && !tcpConnects(host: "127.0.0.1", port: host.hookPort)
            }
            #expect(!assertion.held)
        }
    }

    @Test func theComputerNameIsTheDefaultHostName() async throws {
        #expect(try HostDaemon.Options.parse([], environment: [:]).hostName == nil)
        // The real Mac has a computer name; it is what devices show when no --host-name is given.
        #expect(HostDaemon.computerName()?.isEmpty == false)
    }

    @Test func identityAndHookTokenComeFromTheChosenStore() async throws {
        try await withTempRoot { root in
            let host = try await HostDaemon.start(options(root: root), idleSleepAssertion: FakeAssertion())
            await host.stop()
            let again = try await HostDaemon.start(options(root: root), idleSleepAssertion: FakeAssertion())
            await again.stop()
            // Memory stores are per boot: a new boot is a new identity, and the Keychain was never touched.
            #expect(host.identity.id != again.identity.id)
        }
    }

    @Test func powerPolicyFollowsHostJSON() async throws {
        try await withTempRoot { root in
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(#"{"prevent_idle_sleep": false}"#.utf8).write(to: root.appending(path: "host.json"))
            let host = try await HostDaemon.start(options(root: root), idleSleepAssertion: FakeAssertion())
            #expect(host.idleSleep == nil)
            await host.stop()
        }
    }

    @Test func aTakenHookPortFailsBootAndUnwinds() async throws {
        try await withTempRoot { root in
            let first = try await HostDaemon.start(options(root: root), idleSleepAssertion: FakeAssertion())
            var second = options(root: root.appending(path: "second", directoryHint: .isDirectory))
            second.hookPort = first.hookPort
            do throws(HostDaemon.BootError) {
                let host = try await HostDaemon.start(second, idleSleepAssertion: FakeAssertion())
                await host.stop()
                Issue.record("boot should fail on a taken hook port")
            } catch {
                guard case .hookListener = error else {
                    Issue.record("unexpected boot error \(error.message)")
                    await first.stop()
                    return
                }
            }
            #expect(!FileManager.default.fileExists(atPath: second.socketPath ?? ""), "failed boot removed its socket")
            await first.stop()
        }
    }
}
