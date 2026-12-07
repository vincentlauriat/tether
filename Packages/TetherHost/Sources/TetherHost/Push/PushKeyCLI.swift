import Foundation

/// The `tether-push` command line: imports the owner's APNs `.p8` key into the login Keychain and reports whether
/// push is configured (E03 story 4; AD-11, AD-13).
///
/// ```
/// tether-push import-key --team-id TEAMID --key-id KEYID --p8 PATH
/// tether-push status
/// ```
///
/// The key is read from `PATH`, checked (PEM PKCS#8, P-256), stored only in the Keychain (service
/// `fr.lauriat.tether.apns`) and never printed. The `.p8` file is left where it is; the owner deletes or archives it.
public enum PushKeyCLI {
    public enum ExitCode: Int32 {
        case ok = 0
        /// No key is imported (`status`).
        case notConfigured = 1
        /// The ids or the key were refused; nothing was stored.
        case refused = 2
        case ioError = 4
        case usage = 64
    }

    public struct IO {
        public var out: (String) -> Void
        public var err: (String) -> Void

        public init(out: @escaping (String) -> Void, err: @escaping (String) -> Void) {
            self.out = out
            self.err = err
        }
    }

    public static let usage = """
    usage: tether-push import-key --team-id TEAMID --key-id KEYID --p8 PATH
           tether-push status
    """

    public static func run(_ arguments: [String], store: APNsCredentialStore = .platformDefault(), io: IO) -> Int32 {
        guard let command = arguments.first else {
            io.err(usage)
            return ExitCode.usage.rawValue
        }
        var options: [String: String] = [:]
        var rest = arguments.dropFirst()
        while let flag = rest.popFirst() {
            guard ["--team-id", "--key-id", "--p8"].contains(flag), let value = rest.popFirst() else {
                io.err(usage)
                return ExitCode.usage.rawValue
            }
            options[flag] = value
        }
        switch command {
        case "import-key":
            guard let team = options["--team-id"], let key = options["--key-id"], let path = options["--p8"] else {
                io.err(usage)
                return ExitCode.usage.rawValue
            }
            let url = URL(filePath: (path as NSString).expandingTildeInPath)
            do {
                let credentials = try store.importKey(teamID: team, keyID: key, file: url)
                io.out("Push ready: APNs key \(credentials.keyID) for team \(credentials.teamID) stored in the Keychain.")
                io.out("The .p8 file was not changed; keep it somewhere safe or delete it.")
                return ExitCode.ok.rawValue
            } catch {
                io.err("tether-push: \(error.message)")
                switch error {
                case .unreadableFile, .keyStore: return ExitCode.ioError.rawValue
                default: return ExitCode.refused.rawValue
                }
            }
        case "status":
            guard options.isEmpty else {
                io.err(usage)
                return ExitCode.usage.rawValue
            }
            do {
                guard let credentials = try store.load() else {
                    io.out("Push not configured: no APNs key imported.")
                    return ExitCode.notConfigured.rawValue
                }
                io.out("Push ready: APNs key \(credentials.keyID) for team \(credentials.teamID).")
                return ExitCode.ok.rawValue
            } catch {
                io.err("tether-push: \(error.message)")
                return ExitCode.ioError.rawValue
            }
        default:
            io.err(usage)
            return ExitCode.usage.rawValue
        }
    }
}
