#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
import NIOHTTP1
#if canImport(os)
import os
#endif
#if canImport(SystemConfiguration)
import SystemConfiguration
#endif
import TetherCore
import TetherTransport

/// Entry point of the host daemon (`tetherd`, story 1.6): composes every host piece in one process (AD-3).
///
/// Boot order: settings → host identity → hook token → idle-sleep policy → session registry → hook bridge (hook
/// socket, events, approvals) → local socket → pairing store → remote mTLS listener → push. `RunningHost.stop()`
/// undoes it.
public enum HostDaemon {
    /// `os.Logger` category used by the host module.
    public static let logCategory = "host"

    /// HTTP version the hook listener speaks.
    public static let hookHTTPVersion: HTTPVersion = .http1_1

    /// `sysexits.h` `EX_USAGE`: bad command line.
    public static let usageExitCode: Int32 = 64

    private static let logger = Logger(subsystem: TetherConstants.logSubsystem, category: logCategory)

    /// Where the host keeps its secrets (AD-13, INV-8).
    public enum KeyStoreChoice: String, Sendable, Equatable {
        /// The login keychain (generic passwords, no access group, no data-protection keychain): works for an
        /// ad-hoc or Developer ID signed, non-sandboxed `tetherd` without entitlements.
        case keychain
        /// In memory, gone at exit (tests and the headless smoke run; nothing touches the Keychain).
        case memory
        /// One `0600` file per secret under `<data dir>/keys/` (the Linux host, which has no Keychain; E05).
        case file

        /// The production choice of this platform.
        #if canImport(Security)
        public static let platformDefault = KeyStoreChoice.keychain
        #else
        public static let platformDefault = KeyStoreChoice.file
        #endif
    }

    /// What `tetherd` runs with. Every field has the production default; flags exist for tests and the smoke run.
    public struct Options: Sendable, Equatable {
        /// The host root; `~/Library/Application Support/Tether/` by default.
        public var dataDirectory: URL
        /// The local socket; `<data dir>/tetherd.sock` when `nil`.
        public var socketPath: String?
        /// Overrides `host.json` `tsp_port`.
        public var tspPort: UInt16?
        /// The hook listener's Unix socket; `<data dir>/hooks.sock` when `nil`.
        public var hookSocketPath: String?
        public var keyStore: KeyStoreChoice
        /// Advertise `_tether._tcp` over Bonjour.
        public var advertise: Bool
        /// Bind the remote listener to loopback only.
        public var loopbackOnly: Bool
        #if os(Linux)
        public static let isLinux = true
        #else
        public static let isLinux = false
        #endif
        /// Bind the remote listener to this address only, and put only it in the pairing QR (`--listen`; a Linux
        /// host with a public IP binds its Tailscale address). `nil` listens on every interface.
        public var bindAddress: String?
        /// `Welcome.host_version`: the app's `CFBundleVersion`, which the Mac app compares for update gating (AD-4).
        public var hostVersion: String
        /// The display name devices show (`Welcome.host_name`, the QR's `name`); the computer name when `nil`.
        public var hostName: String?
        /// Smoke runs and e2es: alerts are appended to this JSONL file instead of being sent to APNs.
        public var pushRecordFile: URL?
        /// The Claude Code settings file watched for earlier Tether `http` hooks (`LegacyHookGuard`); `nil` watches
        /// nothing. `parse` sets it to `--claude-settings`, else the installer's default path.
        public var claudeSettingsPath: String?
        /// The earlier hook port those entries name, which the guard holds while they remain.
        public var legacyHookPort: UInt16
        /// How often the guard reads the settings again.
        public var legacyHookCheck: Duration

        public init(dataDirectory: URL = HostStorage.defaultRoot, socketPath: String? = nil, tspPort: UInt16? = nil,
                    hookSocketPath: String? = nil, keyStore: KeyStoreChoice = .platformDefault,
                    advertise: Bool = true, loopbackOnly: Bool = false, bindAddress: String? = nil,
                    hostVersion: String = "0", hostName: String? = nil,
                    pushRecordFile: URL? = nil, claudeSettingsPath: String? = nil,
                    legacyHookPort: UInt16 = TetherConstants.hookPort,
                    legacyHookCheck: Duration = LegacyHookGuard.defaultInterval) {
            self.dataDirectory = dataDirectory
            self.socketPath = socketPath
            self.tspPort = tspPort
            self.hookSocketPath = hookSocketPath
            self.keyStore = keyStore
            self.advertise = advertise
            self.loopbackOnly = loopbackOnly
            self.bindAddress = bindAddress
            self.hostVersion = hostVersion
            self.hostName = hostName
            self.pushRecordFile = pushRecordFile
            self.claudeSettingsPath = claudeSettingsPath
            self.legacyHookPort = legacyHookPort
            self.legacyHookCheck = legacyHookCheck
        }

        public static let usage = """
            usage: tetherd [--data-dir DIR] [--socket PATH] [--tsp-port N] [--hook-socket PATH]
                           [--keystore keychain|memory|file] [--no-bonjour] [--loopback-only]
                           [--listen ADDRESS] [--host-version V]
                           [--host-name NAME] [--push-record FILE] [--claude-settings PATH]
                           [--legacy-hook-port N] [--legacy-hook-check SECONDS]
            """

        /// `path` made absolute against the working directory, so a session's `TETHER_HOOK_SOCKET` resolves the same
        /// from any `cwd`.
        static func absolutePath(_ path: String) -> String {
            guard !path.hasPrefix("/") else { return path }
            return URL(filePath: path, relativeTo: URL.currentDirectory()).standardizedFileURL.path(percentEncoded: false)
        }

        /// Parses `tetherd`'s arguments (without `argv[0]`). `TETHER_DATA_DIR` sets the default data directory.
        public static func parse(_ arguments: [String],
                                 environment: [String: String] = ProcessInfo.processInfo.environment,
                                 hostVersion: String = "0") throws(OptionsError) -> Options {
            var options = Options(hostVersion: hostVersion)
            if let dir = environment["TETHER_DATA_DIR"], !dir.isEmpty {
                options.dataDirectory = URL(filePath: dir, directoryHint: .isDirectory)
            }
            var rest = arguments[...]
            func value(_ flag: String) throws(OptionsError) -> String {
                guard let next = rest.popFirst(), !next.isEmpty else { throw .missingValue(flag) }
                return next
            }
            func port(_ flag: String) throws(OptionsError) -> UInt16 {
                let text = try value(flag)
                guard let port = UInt16(text) else { throw .invalidValue(flag, text) }
                return port
            }
            while let flag = rest.popFirst() {
                switch flag {
                case "--data-dir": options.dataDirectory = URL(filePath: try value(flag), directoryHint: .isDirectory)
                case "--socket": options.socketPath = try value(flag)
                case "--tsp-port": options.tspPort = try port(flag)
                case "--hook-socket": options.hookSocketPath = absolutePath(try value(flag))
                case "--claude-settings": options.claudeSettingsPath = absolutePath(try value(flag))
                case "--legacy-hook-port": options.legacyHookPort = try port(flag)
                case "--legacy-hook-check":
                    let text = try value(flag)
                    guard let seconds = Int(text), seconds > 0 else { throw .invalidValue(flag, text) }
                    options.legacyHookCheck = .seconds(seconds)
                case "--keystore":
                    let text = try value(flag)
                    guard let choice = KeyStoreChoice(rawValue: text) else { throw .invalidValue(flag, text) }
                    #if !canImport(Security)
                    guard choice != .keychain else { throw .invalidValue(flag, text) }
                    #endif
                    options.keyStore = choice
                case "--no-bonjour": options.advertise = false
                case "--loopback-only": options.loopbackOnly = true
                case "--listen": options.bindAddress = try value(flag)
                case "--host-version": options.hostVersion = try value(flag)
                case "--host-name": options.hostName = try value(flag)
                case "--push-record": options.pushRecordFile = URL(filePath: try value(flag))
                default: throw .unknownArgument(flag)
                }
            }
            if options.claudeSettingsPath == nil {
                options.claudeSettingsPath = HookInstallerCLI.resolveSettingsURL(explicit: nil, environment: environment)
                    .path(percentEncoded: false)
            }
            return options
        }
    }

    /// Why these options must not run on this platform, or `nil`. On Linux the host must name its address
    /// (`--listen`) or stay on loopback: a server's public interface would otherwise carry the pairing window.
    public static func listenProblem(_ options: Options, linux: Bool = Options.isLinux) -> String? {
        guard linux, options.bindAddress == nil, !options.loopbackOnly else { return nil }
        return "on Linux, name the address to listen on: --listen <tailscale-ip> (or --loopback-only)"
    }

    /// A command line `tetherd` refuses.
    public enum OptionsError: Error, Sendable, Equatable {
        case unknownArgument(String)
        case missingValue(String)
        case invalidValue(String, String)

        public var message: String {
            switch self {
            case .unknownArgument(let flag): "unknown argument \(flag)"
            case .missingValue(let flag): "\(flag) needs a value"
            case .invalidValue(let flag, let value): "\(flag): invalid value \(value)"
            }
        }
    }

    /// A boot step that failed; everything started before it has been stopped.
    public enum BootError: Error, Sendable {
        case storage(HostSessionError)
        case identity(TLSIdentityError)
        case localSocket(UnixSocketError)
        case pairing(PairingError)
        case remoteListener(TLSTransportError)

        public var message: String {
            switch self {
            case .storage(let error): "host storage: \(error)"
            case .identity(let error): "host identity or hook token: \(error)"
            case .localSocket(let error): "local socket: \(error)"
            case .pairing(let error): "paired devices: \(error.message)"
            case .remoteListener(let error): "remote listener: \(error)"
            }
        }
    }

    /// The composed host. Keep it alive for the daemon's lifetime and call `stop()` once.
    public final class RunningHost: Sendable {
        public let storage: HostStorage
        public let settings: HostSettings
        public let identity: TLSIdentity
        public let registry: SessionRegistry
        public let server: TSPServer
        public let pairing: PairingStore
        public let bridge: AgentBridge
        public let push: PushService
        public let idleSleep: IdleSleepPolicy?
        /// Bound TCP port of the remote listener.
        public let tspPort: UInt16
        /// Holds the earlier hook port while Claude Code's settings still name it; `nil` when nothing is watched.
        public let legacyHooks: LegacyHookGuard?
        /// The hook listener's socket while it serves; `nil` when it could not start (approvals then stay local).
        public var hookSocketPath: String? {
            get async { await bridge.hookSocketPath }
        }

        init(storage: HostStorage, settings: HostSettings, identity: TLSIdentity, registry: SessionRegistry,
             server: TSPServer, pairing: PairingStore, bridge: AgentBridge, push: PushService,
             idleSleep: IdleSleepPolicy?, tspPort: UInt16, legacyHooks: LegacyHookGuard?) {
            self.storage = storage
            self.settings = settings
            self.identity = identity
            self.registry = registry
            self.server = server
            self.pairing = pairing
            self.bridge = bridge
            self.push = push
            self.idleSleep = idleSleep
            self.tspPort = tspPort
            self.legacyHooks = legacyHooks
        }

        public var socketPath: String { server.socketPath }

        /// Stops the hook bridge, every listener (the socket file is removed), the power assertion and the sessions
        /// (AD-4: PTYs do not outlive the daemon).
        public func stop() async {
            await legacyHooks?.stop()
            await bridge.stop()
            await server.stop()
            idleSleep?.releaseNow()
            await registry.shutdown()
            HostDaemon.logger.info("tetherd stopped")
        }
    }

    /// The three secret stores of one key-store choice.
    struct KeyStores {
        var identity: any HostKeyStore
        var hookToken: any HostKeyStore
        var apns: any HostKeyStore

        /// The account of the host identity key, in every store.
        static let hostAccount = "host"

        init(_ choice: KeyStoreChoice, dataDirectory: URL) {
            #if canImport(Security)
            let effective = choice
            #else
            // No Keychain here: `parse` refuses `--keystore keychain`, so only a direct caller asks for it.
            let effective = choice == .keychain ? .file : choice
            #endif
            switch effective {
            case .keychain:
                #if canImport(Security)
                identity = KeychainKeyStore()
                hookToken = KeychainKeyStore(service: HookToken.keychainService)
                apns = KeychainKeyStore(service: APNsCredentialStore.keychainService)
                #else
                fatalError("unreachable: no Keychain on this platform")
                #endif
            case .file:
                let keys = dataDirectory.appending(path: "keys", directoryHint: .isDirectory)
                identity = FileKeyStore(directory: keys.appending(path: "identity", directoryHint: .isDirectory))
                hookToken = FileKeyStore(directory: keys.appending(path: "hook-token", directoryHint: .isDirectory))
                apns = FileKeyStore(directory: keys.appending(path: "apns", directoryHint: .isDirectory))
            case .memory:
                identity = InMemoryKeyStore()
                hookToken = InMemoryKeyStore()
                apns = InMemoryKeyStore()
            }
        }
    }

    /// Boots every host piece. On failure, the pieces already started are stopped before the error is thrown.
    public static func start(_ options: Options,
                             idleSleepAssertion: @autoclosure () -> any IdleSleepAssertion = SystemIdleSleepAssertion())
        async throws(BootError) -> RunningHost {
        let storage = HostStorage(root: options.dataDirectory)
        do {
            try storage.prepare()
        } catch {
            throw .storage(error)
        }
        var settings = storage.readSettings()
        if let port = options.tspPort { settings.tspPort = port }

        let stores = KeyStores(options.keyStore, dataDirectory: options.dataDirectory)
        let identity: TLSIdentity
        let token: HookToken
        do {
            identity = try TLSIdentity.loadOrCreate(store: stores.identity, account: KeyStores.hostAccount)
            token = try HookToken.loadOrCreate(store: stores.hookToken)
        } catch {
            throw .identity(error)
        }
        let policy = settings.preventIdleSleep ? IdleSleepPolicy(assertion: idleSleepAssertion()) : nil
        let registry: SessionRegistry
        do {
            registry = try SessionRegistry(storage: storage, settings: settings, hookToken: token, idleSleep: policy)
        } catch {
            throw .storage(error)
        }
        let server = TSPServer(registry: registry, configuration: TSPServerConfiguration(
            socketPath: options.socketPath, hostID: identity.id, hostVersion: options.hostVersion,
            hostName: options.hostName ?? computerName()))

        // The hook bridge comes first, so every session any listener creates already carries `TETHER_HOOK_SOCKET`.
        // A hook socket that cannot be bound leaves the TSP listeners and the PTYs running (approvals stay local).
        let bridge = await AgentBridge.start(registry: registry, server: server, token: token,
                                             socketPath: options.hookSocketPath)

        // While Claude Code's settings still carry the earlier `http` hooks, their port is held and answered "no
        // decision", so no other process can bind it and answer them. Never fails the boot.
        let legacyHooks = options.claudeSettingsPath.map {
            LegacyHookGuard(settingsURL: URL(filePath: $0), legacyPort: options.legacyHookPort,
                            interval: options.legacyHookCheck)
        }
        await legacyHooks?.start()

        func unwind() async {
            await legacyHooks?.stop()
            await bridge.stop()
            await server.stop()
            policy?.releaseNow()
            await registry.shutdown()
        }

        do {
            try await server.start()
        } catch {
            await unwind()
            throw .localSocket(error)
        }
        let pairing = PairingStore(storage: storage, hostID: identity.id, hostSPKI: identity.spkiHash)
        do {
            try await pairing.load()
        } catch {
            await unwind()
            throw .pairing(error)
        }
        let tspPort: UInt16
        do {
            tspPort = try await server.startRemote(RemoteListenerConfiguration(
                identity: identity, pairing: pairing, port: settings.tspPort, advertise: options.advertise,
                loopbackOnly: options.loopbackOnly, bindAddress: options.bindAddress))
        } catch {
            await unwind()
            throw .remoteListener(error)
        }
        let push = PushService(hostID: identity.id, devices: pairing,
                               credentials: APNsCredentialStore(store: stores.apns),
                               transport: options.pushRecordFile.map { RecordingPushTransport(file: $0) as any PushTransport }
                                   ?? DirectAPNsTransport(credentials: nil))
        await push.start()
        await server.servePush(push)
        let hooks = await bridge.hookSocketPath != nil ? "on" : "off"
        logger.info("tetherd booted: host \(identity.id, privacy: .public), TSP \(tspPort), hooks \(hooks, privacy: .public)")
        return RunningHost(storage: storage, settings: settings, identity: identity, registry: registry,
                           server: server, pairing: pairing, bridge: bridge, push: push, idleSleep: policy,
                           tspPort: tspPort, legacyHooks: legacyHooks)
    }

    /// The Mac's computer name (System Settings → General → Sharing), read from the dynamic store: no DNS lookup,
    /// unlike `Host.current()`. `nil` when it is unset.
    /// On Linux, the host name up to its first dot (`gethostname`).
    public static func computerName() -> String? {
        #if canImport(SystemConfiguration)
        SCDynamicStoreCopyComputerName(nil, nil) as String?
        #else
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return nil }
        let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let short = name.split(separator: ".").first.map(String.init) ?? name
        return short.isEmpty ? nil : short
        #endif
    }

    /// `tetherd`'s main: boots, serves until SIGTERM or SIGINT (launchd sends SIGTERM on unregister), stops, and
    /// returns the process exit status (0 after a clean stop, 1 when boot fails).
    public static func run(_ options: Options) async -> Int32 {
        // Handlers go in first, so a SIGTERM that lands during boot still gets a clean stop.
        let termination = TerminationSignals()
        let host: RunningHost
        do {
            host = try await start(options)
        } catch {
            logger.error("tetherd failed to boot: \(error.message, privacy: .public)")
            FileHandle.standardError.write(Data("tetherd: \(error.message)\n".utf8))
            return 1
        }
        let signal = await termination.next()
        logger.info("tetherd received signal \(signal); stopping")
        await host.stop()
        return 0
    }

    /// SIGTERM and SIGINT, delivered through dispatch sources instead of killing the process.
    // `@unchecked`: `stream` and `sources` are immutable after `init`; swift-corelibs-libdispatch (Linux) does not
    // mark `DispatchSourceSignal` `Sendable` as Apple's Dispatch does.
    final class TerminationSignals: @unchecked Sendable {
        private let stream: AsyncStream<Int32>
        private let sources: [any DispatchSourceSignal]

        init() {
            let signals: [Int32] = [SIGTERM, SIGINT]
            for number in signals { Foundation.signal(number, SIG_IGN) }
            let (stream, continuation) = AsyncStream.makeStream(of: Int32.self, bufferingPolicy: .bufferingNewest(1))
            self.stream = stream
            sources = signals.map { number in
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler { continuation.yield(number) }
                source.resume()
                return source
            }
        }

        /// Suspends until one of the signals arrives; returns its number.
        func next() async -> Int32 {
            for await number in stream {
                return number
            }
            return SIGTERM
        }

        deinit {
            for source in sources { source.cancel() }
        }
    }
}
