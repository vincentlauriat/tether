import Foundation
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

/// A host that answers New Session, Restart, Delete and FolderList from a script.
@MainActor private final class FakeCommandHost: SessionCommandHost {
    let hostID = "h1"
    let name = "azuredev"
    var canCreateSessions = true
    var canRestartSessions = true
    var canRemoveSessions = true
    var canListFolders = true
    var restartResult: Result<SessionInfo, HostConnectionError> = .failure(.notConnected)
    var removeError: HostConnectionError?
    var createResult: Result<SessionInfo?, HostConnectionError> = .success(nil)
    var created: [(SessionPreset, String, String?)] = []
    /// Folder answers by path (`nil` key: home); a missing entry throws `folder.unreadable`.
    var folders: [String?: FolderListing] = [:]
    var folderError: HostConnectionError?
    /// Held folder answers: the test resumes them.
    var held: [String: CheckedContinuation<Void, Never>] = [:]
    var holdPaths: Set<String> = []

    func restartSession(_ id: WireID) async throws -> SessionInfo { try restartResult.get() }

    func removeSession(_ id: WireID) async throws {
        if let removeError { throw removeError }
    }

    func createSession(_ preset: SessionPreset, customCommand: String, directory: String?) async throws -> SessionInfo? {
        created.append((preset, customCommand, directory))
        return try createResult.get()
    }

    func listFolders(_ path: String?) async throws -> FolderListing {
        if let path, holdPaths.contains(path) {
            await withCheckedContinuation { held[path] = $0 }
        }
        if let folderError { throw folderError }
        guard let listing = folders[path] else {
            throw HostConnectionError.rejected(ProtocolError(code: TetherError.folderUnreadable.wireCode,
                                                             message: "no", fatal: false))
        }
        return listing
    }
}

@MainActor @Suite struct SessionCommandsTests {
    let running = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 1,
                              name: "api")
    let ended = SessionInfo(sessionID: WireID.makeV7(), state: .exited, cols: 80, rows: 24, outSeq: 0, createdAt: 2,
                            name: "tests", exitCode: 1)

    static func rejected(_ error: TetherError) -> HostConnectionError {
        .rejected(ProtocolError(code: error.wireCode, message: "x", fatal: false))
    }

    @Test func confirmationsAreTheiOSSentences() {
        #expect(SessionCommand.restart(running).confirmationTitle == "Restart api?")
        #expect(SessionCommand.delete(running).confirmationTitle == "Delete api?")
        #expect(SessionCommand.restart(running).confirmationMessage
            == "The running command is ended, then started again in the same folder.")
        #expect(SessionCommand.delete(running).confirmationMessage
            == "The running command is ended and its output is deleted from the host.")
        #expect(SessionCommand.restart(running).actionTitle == "Restart")
        #expect(SessionCommand.delete(running).actionTitle == "Delete")
        #expect(SessionCommand.delete(running).needsConfirmation, "a running session asks first")
        #expect(!SessionCommand.delete(ended).needsConfirmation, "an ended one runs at once")
    }

    @Test func restartOutcomesAndFailureSentences() async {
        let host = FakeCommandHost()
        let fresh = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0,
                                createdAt: 3, name: "api")
        host.restartResult = .success(fresh)
        #expect(await SessionCommand.restart(running).perform(on: host) == .restarted(fresh))
        host.restartResult = .failure(Self.rejected(.sessionLaunchFailed))
        #expect(await SessionCommand.restart(running).perform(on: host)
            == .failed("api couldn't start again: its folder or command is no longer there."))
        host.restartResult = .failure(Self.rejected(.sessionNotFound))
        #expect(await SessionCommand.restart(running).perform(on: host) == .gone, "already gone: nothing to say")
        host.restartResult = .failure(.connectionClosed)
        #expect(await SessionCommand.restart(running).perform(on: host).failure
            == "Couldn't restart api. Check that azuredev is reachable and try again.")
    }

    @Test func deleteOutcomesAndFailureSentence() async {
        let host = FakeCommandHost()
        #expect(await SessionCommand.delete(running).perform(on: host) == .deleted)
        host.removeError = Self.rejected(.sessionNotFound)
        #expect(await SessionCommand.delete(running).perform(on: host)
            == .failed("Couldn't delete api. Check that azuredev is reachable and try again."),
                "Delete has no not-found case on iOS")
    }

    @Test func newSessionStartsFromAPresetAndAFolder() async {
        let host = FakeCommandHost()
        let model = NewSessionModel()
        let session = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0,
                                  createdAt: 4, name: "Claude Code")
        host.createResult = .success(session)
        model.directory = "/srv/api"
        #expect(model.canStart(on: host))
        #expect(await model.start(on: host) == session)
        #expect(host.created.first?.0 == .claudeCode)
        #expect(host.created.first?.2 == "/srv/api")
        #expect(model.failure == nil)
        #expect(model.starting, "started: stays disabled while the sheet closes (no second create)")
        model.preset = .custom
        model.customCommand = "make"
        host.createResult = .success(nil)
        #expect(await model.start(on: host) == nil)
        #expect(!model.starting, "nothing started: the form is usable again")
        model.customCommand = ""

        model.preset = .custom
        #expect(!model.canStart(on: host), "an empty custom command has nothing to run")
        host.canCreateSessions = false
        model.preset = .shell
        #expect(!model.canStart(on: host), "not offered without session.create")
    }

    @Test func newSessionFailuresAreTheiOSSentences() async {
        let host = FakeCommandHost()
        let model = NewSessionModel()
        model.preset = .codex
        host.createResult = .failure(Self.rejected(.sessionLaunchFailed))
        #expect(await model.start(on: host) == nil)
        #expect(model.failure == "Codex couldn't start: check that the folder exists on azuredev.")
        #expect(!model.starting, "a failure re-enables Start")
        host.createResult = .failure(.connectionClosed)
        #expect(await model.start(on: host) == nil)
        #expect(model.failure == "Couldn't start the session. Check that azuredev is reachable and try again.")
        #expect(model.folderHeader(on: host) == "Folder on azuredev")
        #expect(model.folderFooter(on: host)
            == "Browse the folders on azuredev, or type a full path or ~/…. Empty starts in your home folder.")
        host.canListFolders = false
        #expect(model.folderFooter(on: host)
            == "A full path, or ~/ for your home folder. Leave it empty to start in your home folder.")
    }

    @Test func theFolderBrowserFallsBackHomeForATypedFolderItCannotOpen() async {
        let host = FakeCommandHost()
        let home = FolderListing(requestID: WireID.makeV7(), path: "/home/vincent", folders: ["api", ".cache"])
        host.folders[nil] = home
        let browser = FolderBrowserModel(host: host)
        await browser.load("/nope")
        #expect(browser.listing == home)
        #expect(browser.notice == "Couldn't open /nope on azuredev; showing the home folder.")
        #expect(browser.visibleFolders == ["api"], "hidden folders stay hidden")
        browser.showHidden = true
        #expect(browser.visibleFolders == ["api", ".cache"])
        #expect(browser.title == "vincent")

        await browser.load("/home/vincent/missing")
        #expect(browser.failure == "Tether can't open this folder on azuredev.", "only the first load falls back")
        #expect(browser.listing == home)
        host.folderError = .connectionClosed
        await browser.load(nil)
        #expect(browser.failure == "Couldn't list folders. Check that azuredev is reachable and try again.")
    }

    @Test func aSlowFolderNeverLandsAfterALaterOne() async {
        let host = FakeCommandHost()
        let slow = FolderListing(requestID: WireID.makeV7(), path: "/slow", folders: [])
        let home = FolderListing(requestID: WireID.makeV7(), path: "/home/vincent", folders: [])
        host.folders["/slow"] = slow
        host.folders[nil] = home
        host.holdPaths = ["/slow"]
        let browser = FolderBrowserModel(host: host)
        let first = Task { await browser.load("/slow") }
        while host.held["/slow"] == nil { await Task.yield() }
        await browser.load(nil)
        #expect(browser.listing == home)
        host.held["/slow"]?.resume()
        await first.value
        #expect(browser.listing == home, "the slow answer is dropped")
        #expect(!browser.loading)
    }

    @Test func pathsJoinAndNameTheirLastComponent() {
        #expect(FolderBrowserModel.join("/", "srv") == "/srv")
        #expect(FolderBrowserModel.join("/home/vincent", "api") == "/home/vincent/api")
        #expect(FolderBrowserModel.lastComponent("/") == "/")
        #expect(FolderBrowserModel.lastComponent("/home/vincent/api") == "api")
    }
}
