#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
import TetherCore
@testable import TetherHost

/// `SessionRemove` and `SessionRestart` at the registry: real PTYs, real storage.
extension HostSessionTests {
    @Suite struct RemoveAndRestartTests {
        /// The first update `registry` publishes that matches `predicate`, within 10 s.
        private func update(of registry: SessionRegistry,
                            where predicate: @escaping @Sendable (SessionUpdate) -> Bool) async throws -> SessionUpdate {
            let updates = registry.updates
            return try await withThrowingTaskGroup(of: SessionUpdate?.self) { group in
                group.addTask {
                    for await update in updates where predicate(update) { return update }
                    return nil
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(10))
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                guard let first else { throw TimeoutError(what: "session update") }
                return first
            }
        }

        private struct TimeoutError: Error { var what: String }

        @Test func removingAnExitedSessionDeletesItsFiles() async throws {
            try await withRegistry { registry, storage in
                let session = try await registry.create(argv: ["/bin/sh", "-c", "echo done"])
                _ = await session.waitForExit()
                let id = session.id
                #expect(FileManager.default.fileExists(atPath: storage.sessionDirectory(id).path(percentEncoded: false)))
                #expect(await registry.remove(id))
                let removed = try await update(of: registry) { $0.sessionID == id && $0.removed == true }
                #expect(removed == SessionUpdate(sessionID: id, removed: true))
                #expect(!FileManager.default.fileExists(atPath: storage.sessionDirectory(id).path(percentEncoded: false)))
                #expect(await registry.list().isEmpty)
                #expect(await registry.session(id) == nil)
                #expect(await registry.remove(id) == false, "already gone")
            }
        }

        @Test func removingARunningSessionEndsItFirst() async throws {
            try await withRegistry { registry, storage in
                let session = try await registry.create(argv: ["/bin/sh", "-c", "echo ready; exec cat"])
                try await waitForOutput(session, containing: "ready")
                #expect(await registry.remove(session.id))
                #expect(!isAlive(session.pid))
                #expect(!FileManager.default.fileExists(
                    atPath: storage.sessionDirectory(session.id).path(percentEncoded: false)))
                #expect(await registry.list().isEmpty)
            }
        }

        @Test func removingASessionOfAPreviousHostDeletesIt() async throws {
            try await withTempRoot { root in
                let id = try await withRegistry(root: root) { registry, _ in
                    let session = try await registry.create(argv: ["/bin/sh", "-c", "echo old"])
                    _ = await session.waitForExit()
                    return session.id
                }
                try await withRegistry(root: root) { registry, storage in
                    #expect(await registry.list().map(\.sessionID) == [id])
                    #expect(await registry.remove(id))
                    #expect(await registry.list().isEmpty)
                    #expect(!FileManager.default.fileExists(atPath: storage.sessionDirectory(id).path(percentEncoded: false)))
                }
            }
        }

        @Test func removingAnUnknownSessionAnswersFalse() async throws {
            try await withRegistry { registry, _ in
                #expect(await registry.remove(WireID.makeV7()) == false)
            }
        }

        @Test func restartRunsTheSameCommandInTheSameDirectoryUnderTheSameName() async throws {
            try await withTempRoot { root in
                let dir = root.appending(path: "work")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let cwd = dir.path(percentEncoded: false)
                try await withRegistry(root: root.appending(path: "host"), killGrace: .milliseconds(500)) { registry, storage in
                    let argv = ["/bin/sh", "-c", "echo \"run-in-$(pwd)\"; exec cat"]
                    let old = try await registry.create(argv: argv, cwd: cwd, name: "build")
                    try await waitForOutput(old, containing: "run-in-")
                    let fresh = try #require(try await registry.restart(old.id, cols: 70, rows: 20))
                    #expect(fresh.id != old.id)
                    #expect(!isAlive(old.pid), "the old process ended first")
                    try await waitForOutput(fresh, containing: "run-in-")
                    let info = await fresh.info
                    #expect(info.name == "build")
                    #expect(info.cols == 70 && info.rows == 20)
                    let meta = try readMetaFile(storage, fresh.id)
                    #expect(meta.argv == argv, "run as stored, not wrapped again")
                    #expect(meta.cwd == cwd)
                    #expect(await registry.list().map(\.sessionID) == [fresh.id], "the old session is gone")
                    #expect(!FileManager.default.fileExists(atPath: storage.sessionDirectory(old.id).path(percentEncoded: false)))
                }
            }
        }

        @Test func restartKeepsTheLaunchNameEvenAfterTheProgramSetATitle() async throws {
            try await withRegistry { registry, _ in
                let old = try await registry.create(
                    argv: ["/bin/sh", "-c", "printf '\\033]0;some title\\007'; echo ready; exec cat"], name: "agent")
                try await waitForOutput(old, containing: "ready")
                try await waitUntil("title") { await old.info.name == "some title" }
                let fresh = try #require(try await registry.restart(old.id, cols: 80, rows: 24))
                #expect(await fresh.launchCommand.name == "agent")
            }
        }

        @Test func concurrentRestartsAndRemovesOfOneSessionLaunchAtMostOnce() async throws {
            try await withTempRoot { root in
                try await withRegistry(root: root, killGrace: .milliseconds(400)) { registry, _ in
                    // Ignores SIGHUP, so every request waits the grace and they all overlap.
                    let old = try await registry.create(
                        argv: ["/bin/sh", "-c", "trap '' HUP; echo ready; while :; do sleep 0.1; done"])
                    try await waitForOutput(old, containing: "ready")
                    async let first = registry.restart(old.id, cols: 80, rows: 24)
                    async let second = registry.restart(old.id, cols: 80, rows: 24)
                    async let removed = registry.remove(old.id)
                    let launched = [try await first, try await second].compactMap { $0 }
                    let didRemove = await removed
                    #expect(launched.count <= 1, "one request wins")
                    #expect(launched.count + (didRemove ? 1 : 0) == 1)
                    #expect(await registry.list().count == launched.count, "nothing launched behind a delete")
                }
            }
        }

        @Test func restartOfAnExitedSessionRunsItAgain() async throws {
            try await withRegistry { registry, _ in
                let old = try await registry.create(argv: ["/bin/sh", "-c", "echo again; exec cat"])
                try await waitForOutput(old, containing: "again")
                await registry.kill(old.id)
                _ = await old.waitForExit()
                let fresh = try #require(try await registry.restart(old.id, cols: 80, rows: 24))
                try await waitForOutput(fresh, containing: "again")
                #expect(await fresh.info.state == .running)
                #expect(await registry.list().map(\.sessionID) == [fresh.id])
            }
        }

        @Test func restartOfAnUnknownSessionAnswersNil() async throws {
            try await withRegistry { registry, _ in
                let none = try await registry.restart(WireID.makeV7(), cols: 80, rows: 24)
                #expect(none == nil)
            }
        }
    }
}
