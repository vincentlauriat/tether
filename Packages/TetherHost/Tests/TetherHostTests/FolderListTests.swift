import Foundation
import Testing
#if canImport(TetherClient)
import TetherClient
#endif
import TetherCore
@testable import TetherHost

/// The folder picker of a new session: the host lists sub-folders of a path, read as `SessionCreate.cwd` reads it.
@Suite struct FolderListerTests {
    private func makeTree(_ root: URL) throws {
        let fm = FileManager.default
        for dir in ["src/app", "Docs", ".config", "zeta"] {
            try fm.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true)
        }
        try Data("x".utf8).write(to: root.appending(path: "notes.txt"))
        try fm.createSymbolicLink(at: root.appending(path: "link-to-src"), withDestinationURL: root.appending(path: "src"))
        try fm.createSymbolicLink(at: root.appending(path: "link-to-file"),
                                  withDestinationURL: root.appending(path: "notes.txt"))
    }

    @Test func listsOnlyFoldersSortedWithHiddenOnesAndFolderLinks() async throws {
        try await withTempRoot { root in
            try makeTree(root)
            let home = root.path(percentEncoded: false)
            let result = try FolderLister.list(nil, home: home)
            #expect(result.path == (home.hasSuffix("/") ? String(home.dropLast()) : home))
            #expect(result.folders == [".config", "Docs", "link-to-src", "src", "zeta"])
            #expect(!result.truncated)
        }
    }

    @Test func homeRelativePathsResolveToAnAbsolutePath() async throws {
        try await withTempRoot { root in
            try makeTree(root)
            let home = root.path(percentEncoded: false)
            let tilde = try FolderLister.list("~/src", home: home)
            let relative = try FolderLister.list("src", home: home)
            #expect(tilde.path.hasSuffix("/src") && tilde.path.hasPrefix("/"))
            #expect(tilde == relative)
            #expect(tilde.folders == ["app"])
        }
    }

    @Test func aMissingPathOrAFileIsUnreadable() async throws {
        try await withTempRoot { root in
            try makeTree(root)
            let home = root.path(percentEncoded: false)
            #expect(throws: FolderLister.Failure.self) { try FolderLister.list("nope", home: home) }
            #expect(throws: FolderLister.Failure.self) { try FolderLister.list("notes.txt", home: home) }
        }
    }

    @Test func theListIsCapped() async throws {
        try await withTempRoot { root in
            for i in 0..<5 {
                try FileManager.default.createDirectory(at: root.appending(path: "d\(i)"), withIntermediateDirectories: true)
            }
            let result = try FolderLister.list(nil, home: root.path(percentEncoded: false), limit: 3)
            #expect(result.folders == ["d0", "d1", "d2"] && result.truncated)
        }
    }

    @Test func aListingTooLargeForOneFrameIsTrimmedAndMarkedTruncated() throws {
        // 2 000 names of 255 control characters: each escapes to `\u00XX` in JSON, far past the 1 MiB frame cap.
        let long = String(repeating: "\u{01}", count: 250)
        let names = (0..<2_000).map { String(format: "%04d", $0) + long }
        let listing = FolderLister.fitted(FolderListing(requestID: WireID.makeV7(), path: "/x", folders: names))
        let frame = try TSPMessage.folderListing(listing).encodedFrame()
        #expect(frame.count <= TSPLimits.maxFrameLength)
        #expect(listing.truncated && !listing.folders.isEmpty && listing.folders.count < names.count)
        #expect(listing.folders == Array(names.prefix(listing.folders.count)), "the first names in order are kept")
    }

    @Test func aListingThatFitsIsUnchanged() {
        let small = FolderListing(requestID: WireID.makeV7(), path: "/x", folders: ["a", "b"])
        #expect(FolderLister.fitted(small) == small)
    }

    @Test func dotsInThePathAreResolved() async throws {
        try await withTempRoot { root in
            try makeTree(root)
            let home = root.path(percentEncoded: false)
            let up = try FolderLister.list("src/app/..", home: home)
            #expect(up.path.hasSuffix("/src") && up.folders == ["app"])
        }
    }
}

extension HostSessionTests {
    @Suite struct FolderListOverTSPTests {
        @Test func welcomeListsFolderList() async throws {
            try await withServer { server, _, _ in
                let raw = try RawClient(server.socketPath)
                defer { raw.close() }
                #expect(try await raw.hello().supports(HostFeature.folderList))
            }
        }

        @Test func aListingAnswersItsRequestAndAnUnreadablePathIsNotFatal() async throws {
            try await withTempRoot { root in
                try FileManager.default.createDirectory(at: root.appending(path: "host"), withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: root.appending(path: "pick/one"), withIntermediateDirectories: true)
                try await withServer(root: root.appending(path: "host")) { server, _, _ in
                    let raw = try RawClient(server.socketPath)
                    defer { raw.close() }
                    _ = try await raw.hello()

                    let missing = WireID.makeV7()
                    raw.send(.folderList(FolderList(requestID: missing,
                                                    path: root.appending(path: "nope").path(percentEncoded: false))))
                    let failed = try await raw.receive { if case .error = $0 { true } else { false } }
                    guard case .error(let error) = failed.last else {
                        Issue.record("expected Error")
                        return
                    }
                    #expect(error.code == "folder.unreadable" && !error.fatal && error.ref == missing.string)

                    let request = WireID.makeV7()
                    raw.send(.folderList(FolderList(requestID: request,
                                                    path: root.appending(path: "pick").path(percentEncoded: false))))
                    let frames = try await raw.receive { if case .folderListing = $0 { true } else { false } }
                    guard case .folderListing(let listing) = frames.last else {
                        Issue.record("expected FolderListing")
                        return
                    }
                    #expect(listing.requestID == request && listing.folders == ["one"] && listing.path.hasSuffix("/pick"))
                }
            }
        }

        #if canImport(TetherClient)
        @Test func hostConnectionListsFolders() async throws {
            try await withTempRoot { root in
                try FileManager.default.createDirectory(at: root.appending(path: "host"), withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: root.appending(path: "pick/one"), withIntermediateDirectories: true)
                try await withServer(root: root.appending(path: "host")) { server, _, _ in
                    try await withClient(server) { client, _, _ in
                        let listing = try await client.listFolders(root.appending(path: "pick").path(percentEncoded: false))
                        #expect(listing.folders == ["one"] && listing.path.hasSuffix("/pick"))
                        await #expect(throws: HostConnectionError.self) {
                            _ = try await client.listFolders(root.appending(path: "nope").path(percentEncoded: false))
                        }
                    }
                }
            }
        }
        #endif
    }
}
