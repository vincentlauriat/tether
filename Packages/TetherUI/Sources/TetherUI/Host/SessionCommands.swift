import Foundation
import Observation
import SwiftUI
import TetherClient
import TetherCore

/// What New Session, Restart, Delete and the folder browser need from a host. `RemoteHostLink` conforms; tests use a
/// fake. Shared by the iPhone/iPad app and Tether Remote so both say the same sentences.
@MainActor
public protocol SessionCommandHost: AnyObject {
    var hostID: String { get }
    /// The host's display name, in every failure sentence.
    var name: String { get }
    var canCreateSessions: Bool { get }
    var canRestartSessions: Bool { get }
    var canRemoveSessions: Bool { get }
    var canListFolders: Bool { get }
    func restartSession(_ id: WireID) async throws -> SessionInfo
    func removeSession(_ id: WireID) async throws
    func createSession(_ preset: SessionPreset, customCommand: String, directory: String?) async throws -> SessionInfo?
    func listFolders(_ path: String?) async throws -> FolderListing
}

extension RemoteHostLink: SessionCommandHost {}

/// Restart and Delete of a session (a running session is confirmed first): iOS's session list, its exited-session
/// footer, and Tether Remote's tab menu.
public enum SessionCommand: Identifiable, Sendable {
    case restart(SessionInfo)
    case delete(SessionInfo)

    /// How a command ended. The shell then follows a restarted session or closes a deleted one.
    public enum Outcome: Equatable, Sendable {
        /// The session runs again as this new session (the old one is removed).
        case restarted(SessionInfo)
        case deleted
        /// The host no longer has the session (another device or window removed or restarted it): nothing to say.
        case gone
        /// The sentence to show.
        case failed(String)

        /// The sentence to show, if any.
        public var failure: String? {
            if case .failed(let text) = self { return text }
            return nil
        }
    }

    public var id: String {
        switch self {
        case .restart(let session): "restart-\(session.sessionID.string)"
        case .delete(let session): "delete-\(session.sessionID.string)"
        }
    }

    public var session: SessionInfo {
        switch self {
        case .restart(let session), .delete(let session): session
        }
    }

    /// Confirmation title for a running session.
    public var confirmationTitle: String {
        switch self {
        case .restart(let session): "Restart \(session.displayTitle)?"
        case .delete(let session): "Delete \(session.displayTitle)?"
        }
    }

    public var confirmationMessage: String {
        switch self {
        case .restart: "The running command is ended, then started again in the same folder."
        case .delete: "The running command is ended and its output is deleted from the host."
        }
    }

    public var actionTitle: String {
        switch self {
        case .restart: "Restart"
        case .delete: "Delete"
        }
    }

    /// Only a running session asks first: ending it loses its process.
    public var needsConfirmation: Bool { session.state != .exited }

    /// Runs the command on `host`.
    @MainActor
    public func perform(on host: some SessionCommandHost) async -> Outcome {
        let id = session.sessionID
        switch self {
        case .restart:
            do {
                return .restarted(try await host.restartSession(id))
            } catch HostConnectionError.rejected(let error) where error.code == TetherError.sessionLaunchFailed.wireCode {
                return .failed("\(session.displayTitle) couldn't start again: its folder or command is no longer there.")
            } catch HostConnectionError.rejected(let error) where error.code == TetherError.sessionNotFound.wireCode {
                return .gone
            } catch {
                return .failed("Couldn't restart \(session.displayTitle). Check that \(host.name) is reachable and try again.")
            }
        case .delete:
            do {
                try await host.removeSession(id)
                return .deleted
            } catch {
                return .failed("Couldn't delete \(session.displayTitle). Check that \(host.name) is reachable and try again.")
            }
        }
    }
}

extension View {
    /// The confirmation for a running session's Restart or Delete, and the alert when a command fails.
    public func sessionCommandDialogs(pending: Binding<SessionCommand?>, failure: Binding<String?>,
                                      run: @escaping (SessionCommand) -> Void) -> some View {
        confirmationDialog(pending.wrappedValue?.confirmationTitle ?? "",
                           isPresented: Binding(get: { pending.wrappedValue != nil },
                                                set: { if !$0 { pending.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: pending.wrappedValue) { command in
            Button(command.actionTitle, role: .destructive) { run(command) }
        } message: { command in
            Text(command.confirmationMessage)
        }
        .sessionCommandFailureAlert(failure)
    }

    /// The alert when a Restart or Delete fails.
    public func sessionCommandFailureAlert(_ failure: Binding<String?>) -> some View {
        alert("Couldn't complete", isPresented: Binding(get: { failure.wrappedValue != nil },
                                                         set: { if !$0 { failure.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure.wrappedValue ?? "")
        }
    }
}

/// The New Session form on a host: the Mac's presets (Claude Code, Codex, OpenCode, Shell, a custom command) and an
/// optional folder on the host. The host runs it through the owner's login shell.
@MainActor @Observable
public final class NewSessionModel {
    public var preset: SessionPreset = .claudeCode
    public var customCommand = ""
    /// A full path or `~/…`; empty starts in the home folder.
    public var directory = ""
    /// Start was sent and the host has not answered yet (no Cancel then: the session would open anyway).
    public private(set) var starting = false
    public private(set) var failure: String?

    public init() {}

    public func canStart(on host: some SessionCommandHost) -> Bool {
        !starting && host.canCreateSessions && preset.argv(customCommand: customCommand) != nil
    }

    /// "Folder on {host}".
    public func folderHeader(on host: some SessionCommandHost) -> String { "Folder on \(host.name)" }

    public func folderFooter(on host: some SessionCommandHost) -> String {
        host.canListFolders
            ? "Browse the folders on \(host.name), or type a full path or ~/…. Empty starts in your home folder."
            : "A full path, or ~/ for your home folder. Leave it empty to start in your home folder."
    }

    /// Start: marks the form as starting at once (Start and Cancel disable before the next frame), then asks the host;
    /// it stays starting once a session started (the sheet then closes), and is reset when none did.
    /// The task ends with the new session, or `nil` when nothing started (`failure` says why, or the custom command
    /// was empty).
    public func begin(on host: some SessionCommandHost) -> Task<SessionInfo?, Never> {
        starting = true
        failure = nil
        let preset = preset, customCommand = customCommand, directory = directory
        return Task { @MainActor in
            // A started session stays `starting`: the sheet is going away, and Start must not send a second create.
            do {
                let session = try await host.createSession(preset, customCommand: customCommand, directory: directory)
                if session == nil { starting = false }
                return session
            } catch HostConnectionError.rejected(let error) where error.code == TetherError.sessionLaunchFailed.wireCode {
                // The login shell always starts; a missing program shows in the terminal (exit 127). This is the folder.
                failure = "\(preset.title) couldn't start: check that the folder exists on \(host.name)."
            } catch {
                failure = "Couldn't start the session. Check that \(host.name) is reachable and try again."
            }
            starting = false
            return nil
        }
    }

    /// `begin(on:)`, awaited.
    public func start(on host: some SessionCommandHost) async -> SessionInfo? {
        await begin(on: host).value
    }
}

/// Picks a New Session's working directory by browsing the host's folders (`FolderList`) instead of typing a path:
/// tap a folder to go in, Up goes to the parent, Use This Folder hands the path back.
@MainActor @Observable
public final class FolderBrowserModel {
    public private(set) var listing: FolderListing?
    public private(set) var loading = false
    public private(set) var failure: String?
    /// A typed folder that could not be opened, shown above home instead.
    public private(set) var notice: String?
    public var showHidden = false
    /// Bumped by each load: only the latest one may show its answer (a slow folder must not land after Home).
    private var generation = 0
    private let host: any SessionCommandHost

    public init(host: any SessionCommandHost) {
        self.host = host
    }

    public var visibleFolders: [String] {
        guard let listing else { return [] }
        return showHidden ? listing.folders : listing.folders.filter { !$0.hasPrefix(".") }
    }

    /// The screen's title: the shown folder's last component.
    public var title: String { listing.map { Self.lastComponent($0.path) } ?? "Folders" }

    /// Opens `path` (`nil`: the home folder): loading at once (the list disables before the next frame), the answer
    /// when the host gives it. A typed folder that cannot be opened on the first load shows home instead, with a
    /// notice.
    @discardableResult
    public func open(_ path: String?) -> Task<Void, Never> {
        generation += 1
        let current = generation
        loading = true
        failure = nil
        return Task { @MainActor in await fetch(path, generation: current) }
    }

    /// `open(_:)`, awaited.
    public func load(_ path: String?) async {
        await open(path).value
    }

    private func fetch(_ path: String?, generation current: Int) async {
        let answer: FolderListing?
        var problem: String?
        var note: String?
        do {
            answer = try await host.listFolders(path)
        } catch HostConnectionError.rejected(let error) where error.code == TetherError.folderUnreadable.wireCode {
            // A typed folder that is missing or unreadable: show home rather than an empty screen, and say why.
            if listing == nil, let path, let home = try? await host.listFolders(nil) {
                answer = home
                note = "Couldn't open \(path) on \(host.name); showing the home folder."
            } else {
                answer = nil
                problem = "Tether can't open this folder on \(host.name)."
            }
        } catch {
            answer = nil
            problem = "Couldn't list folders. Check that \(host.name) is reachable and try again."
        }
        guard current == generation else { return }
        if let answer { listing = answer }
        failure = problem
        notice = note
        loading = false
    }

    public static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    public static func lastComponent(_ path: String) -> String {
        path == "/" ? "/" : String(path.split(separator: "/").last ?? "/")
    }
}
