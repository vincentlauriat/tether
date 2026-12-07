import Foundation
import Testing
import TetherCore
@testable import TetherHost

/// `SessionCreate` from a client that may be a paired device: the host lists `session.create`, and a command that
/// cannot start is answered `session.launch_failed` without closing the connection.
extension HostSessionTests {
    @Suite struct SessionCreateOverTSPTests {
        @Test func welcomeListsSessionCreate() async throws {
            try await withServer { server, _, _ in
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                let welcome = try await raw.hello()
                #expect(welcome.supports(HostFeature.sessionCreate))
            }
        }

        @Test func aLaunchThatFailsIsAnsweredAndTheConnectionCarriesOn() async throws {
            try await withTempRoot { root in
                try FileManager.default.createDirectory(at: root.appending(path: "host"), withIntermediateDirectories: true)
                try await withServer(root: root.appending(path: "host")) { server, registry, _ in
                    let raw = try RawClient(server.socketPath)
                    defer { raw.close() }
                    _ = try await raw.hello()

                    let request = WireID.makeV7()
                    let missing = root.appending(path: "no-such-folder").path(percentEncoded: false)
                    raw.send(.sessionCreate(SessionCreate(requestID: request, argv: ["/bin/sh", "-c", "exit 0"],
                                                          cols: 80, rows: 24, cwd: missing)))
                    let frames = try await raw.receive { if case .error = $0 { true } else { false } }
                    guard case .error(let failed) = frames.last else {
                        Issue.record("expected Error")
                        return
                    }
                    #expect(failed.code == "session.launch_failed" && !failed.fatal && failed.ref == request.string)
                    #expect(await registry.list().isEmpty)

                    raw.send(.ping(Ping(id: 7, sentAt: 1)))
                    _ = try await raw.receive { $0 == .pong(Pong(id: 7, sentAt: 1)) }

                    let second = WireID.makeV7()
                    raw.send(.sessionCreate(SessionCreate(requestID: second, argv: ["/bin/sh", "-c", "exec cat"],
                                                          cols: 80, rows: 24, name: "agent")))
                    let created = try await raw.receive { if case .sessionCreated = $0 { true } else { false } }
                    guard case .sessionCreated(let answer) = created.last else {
                        Issue.record("expected SessionCreated")
                        return
                    }
                    #expect(answer.requestID == second && answer.session.name == "agent")
                }
            }
        }
    }
}

/// A folder typed on the phone: `~`, `~/x` and relative paths start from the host user's home.
@Suite struct WorkingDirectoryTests {
    @Test func homeRelativeFoldersExpandOnTheHost() {
        let home = "/home/owner"
        #expect(SessionRegistry.workingDirectory(nil, home: home) == home)
        #expect(SessionRegistry.workingDirectory("", home: home) == home)
        #expect(SessionRegistry.workingDirectory("  ", home: home) == home)
        #expect(SessionRegistry.workingDirectory("\n", home: home) == home)
        #expect(SessionRegistry.workingDirectory("~", home: home) == home)
        #expect(SessionRegistry.workingDirectory("~/", home: home) == "/home/owner/")
        #expect(SessionRegistry.workingDirectory("~/src/app", home: home) == "/home/owner/src/app")
        #expect(SessionRegistry.workingDirectory("src/app", home: home) == "/home/owner/src/app")
        #expect(SessionRegistry.workingDirectory("/srv/data", home: home) == "/srv/data")
        #expect(SessionRegistry.workingDirectory("~other/x", home: home) == "/home/owner/~other/x",
                "another user's home is not looked up: it is a relative name")
    }
}
