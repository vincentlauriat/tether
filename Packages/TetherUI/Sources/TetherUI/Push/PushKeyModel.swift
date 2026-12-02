import Foundation
import Observation
import TetherClient
import TetherCore

/// What the Mac's push row asks the host (`host.key_import`, `host.push_status_get`).
public protocol PushKeyControl: Sendable {
    func importKey(keyID: String, teamID: String, privateKeyPEM: String) async throws
    func status() async throws -> HostPushStatus
}

/// Mac Settings → Notifications, "iPhone push" (E03 story 4 AC1): import the owner's APNs `.p8` key with its team id
/// and key id, and show whether the host can send alerts ("Push ready"), read back from the host after a relaunch.
/// The key text goes straight to the host and is never kept here, logged or shown.
@MainActor @Observable
public final class PushKeyModel {
    public enum State: Equatable, Sendable {
        case checking
        /// No key imported: approvals reach the iPhone only while Tether is open there.
        case notConfigured
        case ready(keyID: String, teamID: String)
        /// APNs refused the key; import it again.
        case rejected(keyID: String)
        /// The host is not running or did not answer.
        case unavailable
    }

    public private(set) var state: State = .checking
    public var teamID = ""
    public var keyID = ""
    /// The chosen `.p8` file (the key is read only when Import runs).
    public var keyFile: URL?
    public private(set) var busy = false
    /// The last import's failure, a plain sentence.
    public private(set) var errorMessage: String?

    private let control: any PushKeyControl
    private let readFile: @Sendable (URL) throws -> String

    public init(control: any PushKeyControl,
                readFile: @escaping @Sendable (URL) throws -> String = { try String(contentsOf: $0, encoding: .utf8) }) {
        self.control = control
        self.readFile = readFile
    }

    /// The row's headline.
    public var headline: String {
        switch state {
        case .checking: "Checking push…"
        case .notConfigured: "Push is not set up."
        case .ready: "Push ready"
        case .rejected: "Apple refused the push key."
        case .unavailable: "The Tether host isn't running."
        }
    }

    public var detail: String {
        switch state {
        case .checking: ""
        case .notConfigured:
            "Import your APNs key so approvals reach your iPhone even when Tether is closed there."
        case .ready(let key, let team): "Key \(key), team \(team). The key stays in this Mac's Keychain."
        case .rejected(let key): "Key \(key) was refused. Import a valid key to send alerts again."
        case .unavailable: "Start the host to set up push."
        }
    }

    /// Team id and key id are 10 characters, A–Z and 0–9; a file is chosen.
    public var canImport: Bool {
        !busy && Self.isAppleID(teamID) && Self.isAppleID(keyID) && keyFile != nil
    }

    public func refresh() async {
        do {
            let status = try await control.status()
            state = switch status.state {
            case .ready: .ready(keyID: status.keyID ?? "", teamID: status.teamID ?? "")
            case .rejected: .rejected(keyID: status.keyID ?? "")
            default: .notConfigured
            }
        } catch {
            state = .unavailable
        }
    }

    /// Import: reads the chosen file and sends it with the ids; on success the form clears.
    public func importKey() async {
        guard canImport, let keyFile else { return }
        busy = true
        defer { busy = false }
        errorMessage = nil
        let pem: String
        do {
            pem = try readFile(keyFile)
        } catch {
            errorMessage = "Tether couldn't read \(keyFile.lastPathComponent)."
            return
        }
        do {
            try await control.importKey(keyID: keyID.uppercased(), teamID: teamID.uppercased(), privateKeyPEM: pem)
            self.keyFile = nil
            keyID = ""
            teamID = ""
        } catch HostConnectionError.rejected(let error) where error.code == TetherError.pushKeyInvalid.wireCode {
            errorMessage = "That isn't a valid APNs key for this team and key id. Nothing was stored."
        } catch HostConnectionError.timedOut {
            errorMessage = "The Tether host didn't answer. Nothing was stored."
        } catch {
            errorMessage = "The key couldn't be imported. Nothing was stored."
        }
        await refresh()
    }

    static func isAppleID(_ text: String) -> Bool {
        let upper = text.uppercased()
        return upper.count == 10 && upper.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }
}
