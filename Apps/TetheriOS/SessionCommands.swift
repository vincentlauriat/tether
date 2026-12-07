import SwiftUI
import TetherClient
import TetherCore
import TetherUI

/// Restart and Delete from the iPhone or iPad (a running session is confirmed first): the session list's swipe and
/// context menu, and the exited-session footer.
enum SessionCommand: Identifiable {
    case restart(SessionInfo)
    case delete(SessionInfo)

    var id: String {
        switch self {
        case .restart(let session): "restart-\(session.sessionID.string)"
        case .delete(let session): "delete-\(session.sessionID.string)"
        }
    }

    var session: SessionInfo {
        switch self {
        case .restart(let session), .delete(let session): session
        }
    }

    /// Confirmation title for a running session.
    var confirmationTitle: String {
        switch self {
        case .restart(let session): "Restart \(session.displayTitle)?"
        case .delete(let session): "Delete \(session.displayTitle)?"
        }
    }

    var confirmationMessage: String {
        switch self {
        case .restart: "The running command is ended, then started again in the same folder."
        case .delete: "The running command is ended and its output is deleted from the host."
        }
    }

    var actionTitle: String {
        switch self {
        case .restart: "Restart"
        case .delete: "Delete"
        }
    }

    /// Only a running session asks first: ending it loses its process.
    var needsConfirmation: Bool { session.state != .exited }

    /// Runs the command on `link`. A restarted session that is open (or `follow`) is replaced by the new one; a
    /// deleted session that is open closes. Returns the message to show when it fails; `nil` also when the session
    /// is already gone (another device or window removed or restarted it).
    @MainActor
    func run(on link: RemoteHostLink, navigation: WindowNavigation, follow: Bool = false) async -> String? {
        let id = session.sessionID
        let isOpen = navigation.selected?.session.sessionID == id
        switch self {
        case .restart:
            do {
                let fresh = try await link.restartSession(id)
                if follow || isOpen { navigation.select(SessionRoute(hostID: link.hostID, session: fresh)) }
                return nil
            } catch HostConnectionError.rejected(let error) where error.code == TetherError.sessionLaunchFailed.wireCode {
                return "\(session.displayTitle) couldn't start again: its folder or command is no longer there."
            } catch HostConnectionError.rejected(let error) where error.code == TetherError.sessionNotFound.wireCode {
                return nil
            } catch {
                return "Couldn't restart \(session.displayTitle). Check that \(link.name) is reachable and try again."
            }
        case .delete:
            do {
                try await link.removeSession(id)
                if isOpen { navigation.path = [] }
                return nil
            } catch {
                return "Couldn't delete \(session.displayTitle). Check that \(link.name) is reachable and try again."
            }
        }
    }
}

extension View {
    /// The confirmation for a running session's Restart or Delete, and the alert when a command fails.
    func sessionCommandDialogs(pending: Binding<SessionCommand?>, failure: Binding<String?>,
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
    func sessionCommandFailureAlert(_ failure: Binding<String?>) -> some View {
        alert("Couldn't complete", isPresented: Binding(get: { failure.wrappedValue != nil },
                                                         set: { if !$0 { failure.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure.wrappedValue ?? "")
        }
    }
}
