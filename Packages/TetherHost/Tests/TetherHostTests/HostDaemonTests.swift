#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
#if canImport(TetherClient)
import TetherClient
#endif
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

    @Test func linuxRefusesToListenOnEveryInterface() throws {
        let bare = try HostDaemon.Options.parse([], environment: [:], hostVersion: "7")
        #expect(HostDaemon.listenProblem(bare, linux: true) != nil, "no --listen: the pairing window would be public")
        #expect(HostDaemon.listenProblem(bare, linux: false) == nil, "a Mac keeps listening on every interface")
        let named = try HostDaemon.Options.parse(["--listen", "100.64.0.1"], environment: [:], hostVersion: "7")
        #expect(HostDaemon.listenProblem(named, linux: true) == nil)
        let loopback = try HostDaemon.Options.parse(["--loopback-only"], environment: [:], hostVersion: "7")
        #expect(HostDaemon.listenProblem(loopback, linux: true) == nil)
    }

    @Test func defaultOptionsAreProduction() throws {
        let options = try HostDaemon.Options.parse([], environment: [:], hostVersion: "7")
        #expect(options.dataDirectory == HostStorage.defaultRoot)
        #expect(options.socketPath == nil)
        #expect(options.tspPort == nil)
        #expect(options.hookSocketPath == nil)
        #if canImport(Security)
        #expect(options.keyStore == .keychain)
        #else
        #expect(options.keyStore == .file, "no keychain on Linux: the 0600 key files")
        #endif
        #expect(options.advertise)
        #expect(!options.loopbackOnly)
        #expect(options.hostVersion == "7")
        #expect(options.claudeSettingsPath == NSHomeDirectory() + "/.claude/settings.json", "watched read-only")
        #expect(options.legacyHookPort == 7342 && options.legacyHookCheck == .seconds(30))
        let configured = try HostDaemon.Options.parse([], environment: ["CLAUDE_CONFIG_DIR": "/tmp/cc"])
        #expect(configured.claudeSettingsPath == "/tmp/cc/settings.json")
        #expect(HostDaemon.Options().claudeSettingsPath == nil, "an Options built in code watches nothing")
    }

    @Test func everyFlagParses() throws {
        let options = try HostDaemon.Options.parse(
            ["--data-dir", "/tmp/x", "--socket", "/tmp/x.sock", "--tsp-port", "17341", "--hook-socket", "/tmp/x.hooks.sock",
             "--keystore", "memory", "--no-bonjour", "--loopback-only", "--host-version", "42",
             "--host-name", "Smoke Mac", "--push-record", "/tmp/x/pushes.jsonl", "--claude-settings", "/tmp/x/s.json",
             "--legacy-hook-port", "17999", "--legacy-hook-check", "2"],
            environment: [:])
        #expect(options.pushRecordFile?.path(percentEncoded: false) == "/tmp/x/pushes.jsonl")
        #expect(options.dataDirectory.path(percentEncoded: false).hasPrefix("/tmp/x"))
        #expect(options.socketPath == "/tmp/x.sock")
        #expect(options.tspPort == 17341)
        #expect(options.hookSocketPath == "/tmp/x.hooks.sock")
        #expect(options.keyStore == .memory)
        #expect(!options.advertise)
        #expect(options.loopbackOnly)
        #expect(options.hostVersion == "42")
        #expect(options.hostName == "Smoke Mac")
        #expect(options.claudeSettingsPath == "/tmp/x/s.json" && options.legacyHookPort == 17999)
        #expect(options.legacyHookCheck == .seconds(2))
    }

    @Test func aRelativeHookSocketIsMadeAbsolute() throws {
        let options = try HostDaemon.Options.parse(["--hook-socket", "run/h.sock"], environment: [:])
        let cwd = FileManager.default.currentDirectoryPath
        #expect(options.hookSocketPath == URL(filePath: cwd).appending(path: "run/h.sock").standardizedFileURL
            .path(percentEncoded: false))
        #expect(options.hookSocketPath?.hasPrefix("/") == true)
    }

    @Test func environmentSetsTheDataDirectory() throws {
        let options = try HostDaemon.Options.parse([], environment: ["TETHER_DATA_DIR": "/tmp/env-root"])
        #expect(options.dataDirectory.path(percentEncoded: false).hasPrefix("/tmp/env-root"))
    }

    @Test(arguments: [
        (["--bogus"], HostDaemon.OptionsError.unknownArgument("--bogus")),
        (["--socket"], .missingValue("--socket")),
        (["--tsp-port", "x"], .invalidValue("--tsp-port", "x")),
        (["--hook-socket"], .missingValue("--hook-socket")),
        (["--hook-port", "7342"], .unknownArgument("--hook-port")),
        (["--legacy-hook-check", "0"], .invalidValue("--legacy-hook-check", "0")),
        (["--keystore", "files"], .invalidValue("--keystore", "files")),
    ])
    func badCommandLinesAreRefused(arguments: [String], expected: HostDaemon.OptionsError) {
        #expect(throws: expected) { try HostDaemon.Options.parse(arguments, environment: [:]) }
    }

    // MARK: - Boot

    private func options(root: URL) -> HostDaemon.Options {
        HostDaemon.Options(dataDirectory: root, socketPath: shortSocketPath(), tspPort: 0, hookSocketPath: shortSocketPath(),
                           keyStore: .memory, advertise: false, loopbackOnly: true, hostVersion: "9", hostName: "Smoke Mac")
    }

    // Drives the host through the Network.framework client: Apple platforms only.
    #if canImport(Network)
    @Test func bootServesEveryListenerAndStopsClean() async throws {
        try await withTempRoot { root in
            let assertion = FakeAssertion()
            let options = options(root: root)
            let host = try await HostDaemon.start(options, idleSleepAssertion: assertion)
            #expect(host.idleSleep != nil, "prevent_idle_sleep is on by default")
            #expect(host.tspPort != 0)
            #expect(tcpConnects(host: "127.0.0.1", port: host.tspPort))
            let hookSocket = try #require(await host.hookSocketPath)
            #expect(hookSocket == options.hookSocketPath)
            #expect(posixMode(URL(filePath: hookSocket)) & 0o777 == 0o600, "the hook socket is 0600")
            let probe = try UnixSocketConnection.connect(path: hookSocket)
            probe.close()

            let client = HostConnection(appVersion: "test")
            let log = EventLog(client)
            let welcome = try await client.connect(socketPath: host.socketPath)
            #expect(welcome.hostID == host.identity.id)
            #expect(welcome.hostVersion == "9")
            #expect(welcome.hostName == "Smoke Mac")
            let session = try await client.createSession(
                argv: ["/bin/sh", "-c", "echo daemon-boot-ok \"hook=$TETHER_HOOK_SOCKET\""])
            try await client.attach(session.sessionID)
            try await waitUntil("echo output") {
                await log.text(session.sessionID).contains("daemon-boot-ok hook=\(hookSocket)")
            }
            await client.disconnect()
            await log.stop()

            await host.stop()
            #expect(!FileManager.default.fileExists(atPath: host.socketPath), "socket removed on stop")
            #expect(!FileManager.default.fileExists(atPath: hookSocket), "hook socket removed on stop")
            // Listener teardown completes asynchronously in Network.framework.
            try await waitUntil("listeners closed") { !tcpConnects(host: "127.0.0.1", port: host.tspPort) }
            #expect(!assertion.held)
        }
    }
    #endif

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

    // Drives the host through the Network.framework client: Apple platforms only.
    #if canImport(Network)
    @Test func aHookSocketThatCannotBindLeavesTheRestRunning() async throws {
        try await withTempRoot { root in
            let options = options(root: root)
            let blocker = try #require(options.hookSocketPath)
            try Data("not a socket".utf8).write(to: URL(filePath: blocker))
            defer { unlink(blocker) }
            let host = try await HostDaemon.start(options, idleSleepAssertion: FakeAssertion())
            #expect(await host.hookSocketPath == nil)
            #expect(await host.bridge.listenerFailure == .notASocket(blocker))
            #expect(try String(contentsOfFile: blocker, encoding: .utf8) == "not a socket", "the file is never removed")

            // The TSP listeners and the PTYs run; sessions get no hook socket, so their hooks stay silent.
            #expect(tcpConnects(host: "127.0.0.1", port: host.tspPort))
            let client = HostConnection(appVersion: "test")
            let log = EventLog(client)
            _ = try await client.connect(socketPath: host.socketPath)
            let session = try await client.createSession(argv: ["/bin/sh", "-c", "echo \"hook=[$TETHER_HOOK_SOCKET]\""])
            try await client.attach(session.sessionID)
            try await waitUntil("echo output") { await log.text(session.sessionID).contains("hook=[]") }
            await client.disconnect()
            await log.stop()
            await host.stop()
        }
    }
    #endif
}
