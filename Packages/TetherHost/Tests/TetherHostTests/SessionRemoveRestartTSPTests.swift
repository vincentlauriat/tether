import Foundation
import Testing
#if canImport(TetherClient)
import TetherClient
#endif
import TetherCore
@testable import TetherHost

/// `SessionRemove` and `SessionRestart` over a real connection (the local socket; remote devices reach the same
/// `ConnectionActor` dispatch).
extension HostSessionTests {
    @Suite struct RemoveAndRestartOverTSPTests {
        @Test func welcomeListsTheFeatures() async throws {
            try await withServer { server, _, _ in
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                let welcome = try await raw.hello()
                #expect(welcome.supports(HostFeature.sessionRemove))
                #expect(welcome.supports(HostFeature.sessionRestart))
            }
        }

        @Test func restartAnswersSessionCreatedAndRemoveDropsTheSession() async throws {
            try await withServer(killGrace: .milliseconds(500)) { server, registry, _ in
                let old = try await registry.create(argv: ["/bin/sh", "-c", "echo ready; exec cat"], name: "agent")
                try await waitForOutput(old, containing: "ready")
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                _ = try await raw.hello()

                let request = WireID.makeV7()
                raw.send(.sessionRestart(SessionRestart(requestID: request, sessionID: old.id, cols: 60, rows: 20)))
                let frames = try await raw.receive { if case .sessionCreated = $0 { true } else { false } }
                guard case .sessionCreated(let created) = frames.last else {
                    Issue.record("expected SessionCreated")
                    return
                }
                #expect(created.requestID == request)
                #expect(created.session.sessionID != old.id)
                #expect(created.session.name == "agent")
                #expect(created.session.cols == 60 && created.session.rows == 20)
                let fresh = created.session.sessionID
                #expect(await registry.list().map(\.sessionID) == [fresh])

                raw.send(.sessionRemove(SessionRemove(sessionID: fresh)))
                _ = try await raw.receive {
                    if case .sessionUpdate(let update) = $0 { update.sessionID == fresh && update.removed == true } else { false }
                }
                #expect(await registry.list().isEmpty)
            }
        }

        @Test func unknownIdsAndFailedLaunchesKeepTheConnection() async throws {
            try await withTempRoot { root in
                let gone = root.appending(path: "gone")
                try FileManager.default.createDirectory(at: gone, withIntermediateDirectories: true)
                try await withServer(root: root.appending(path: "host")) { server, registry, _ in
                    let session = try await registry.create(argv: ["/bin/sh", "-c", "exit 0"],
                                                            cwd: gone.path(percentEncoded: false))
                    _ = await session.waitForExit()
                    try FileManager.default.removeItem(at: gone)
                    let raw = try RawClient(server.socketPath)
                    defer { raw.close() }
                    _ = try await raw.hello()

                    let unknown = WireID.makeV7()
                    raw.send(.sessionRemove(SessionRemove(sessionID: unknown)))
                    guard case .error(let notFound) = try await raw.receive() else {
                        Issue.record("expected Error")
                        return
                    }
                    #expect(notFound.code == "session.not_found" && !notFound.fatal && notFound.ref == unknown.string)

                    let unknownRequest = WireID.makeV7()
                    raw.send(.sessionRestart(SessionRestart(requestID: unknownRequest, sessionID: unknown, cols: 80, rows: 24)))
                    guard case .error(let restartNotFound) = try await raw.receive() else {
                        Issue.record("expected Error")
                        return
                    }
                    #expect(restartNotFound.code == "session.not_found" && restartNotFound.ref == unknownRequest.string,
                            "the restart's request id, which the client waits on")

                    let request = WireID.makeV7()
                    raw.send(.sessionRestart(SessionRestart(requestID: request, sessionID: session.id, cols: 80, rows: 24)))
                    let frames = try await raw.receive { if case .error = $0 { true } else { false } }
                    guard case .error(let failed) = frames.last else {
                        Issue.record("expected Error")
                        return
                    }
                    #expect(failed.code == "session.launch_failed" && !failed.fatal && failed.ref == request.string)
                    #expect(await registry.list().map(\.sessionID) == [session.id], "the old session stays")

                    raw.send(.ping(Ping(id: 9, sentAt: 1)))
                    _ = try await raw.receive { $0 == .pong(Pong(id: 9, sentAt: 1)) }
                }
            }
        }

        #if canImport(TetherClient)
        @Test func hostConnectionRestartsAndRemoves() async throws {
            try await withServer(killGrace: .milliseconds(500)) { server, registry, _ in
                let old = try await registry.create(argv: ["/bin/sh", "-c", "echo ready; exec cat"], name: "agent")
                try await waitForOutput(old, containing: "ready")
                try await withClient(server) { client, log, _ in
                    let fresh = try await client.restartSession(old.id, cols: 70, rows: 22)
                    #expect(fresh.sessionID != old.id && fresh.name == "agent")
                    await #expect(throws: HostConnectionError.self) {
                        _ = try await client.restartSession(WireID.makeV7())
                    }
                    try await client.removeSession(fresh.sessionID)
                    try await log.wait("removed") {
                        $0 == .sessionUpdate(SessionUpdate(sessionID: fresh.sessionID, removed: true)) ? true : nil
                    }
                }
            }
        }
        #endif
    }
}
