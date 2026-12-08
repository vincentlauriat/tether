import Foundation
import TetherCore

/// Answers `FolderList`: the sub-folders of a host path, for a device picking a new session's working directory.
///
/// The path is read as `SessionCreate.cwd` is (`SessionRegistry.workingDirectory`), then `.` and `..` are resolved
/// lexically; symbolic links stay as named, so the path a device sends back is the one it browsed.
enum FolderLister {
    struct Failure: Error, Equatable {
        var path: String
    }

    struct Result: Equatable {
        var path: String
        var folders: [String]
        var truncated: Bool
    }

    static func list(
        _ path: String?, home: String = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false),
        limit: Int = FolderListing.maxFolders
    ) throws(Failure) -> Result {
        let resolved = absolute(SessionRegistry.workingDirectory(path, home: home))
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: resolved, isDirectory: &isDirectory), isDirectory.boolValue,
              let names = try? fm.contentsOfDirectory(atPath: resolved) else {
            throw Failure(path: resolved)
        }
        let base = resolved == "/" ? "" : resolved
        let folders = names.filter { name in
            var dir: ObjCBool = false
            return fm.fileExists(atPath: base + "/" + name, isDirectory: &dir) && dir.boolValue
        }.sorted { a, b in
            let (la, lb) = (a.lowercased(), b.lowercased())
            return la == lb ? a < b : la < lb
        }
        return Result(path: resolved, folders: Array(folders.prefix(limit)), truncated: folders.count > limit)
    }

    /// `.` and `..` resolved without following links; no trailing slash except for the root.
    static func absolute(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }
}
