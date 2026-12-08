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

    /// `listing` trimmed to its longest prefix that encodes within one frame (names escape up to 6× in JSON, so the
    /// name cap alone does not bound the size), marked `truncated` when names were dropped.
    static func fitted(_ listing: FolderListing) -> FolderListing {
        func fits(_ count: Int) -> Bool {
            var trial = listing
            trial.folders = Array(listing.folders.prefix(count))
            trial.truncated = listing.truncated || count < listing.folders.count
            return (try? TSPMessage.folderListing(trial).encodedFrame()) != nil
        }
        guard !fits(listing.folders.count) else { return listing }
        var (low, high) = (0, listing.folders.count)  // fits(low) holds, fits(high) does not
        while high - low > 1 {
            let mid = (low + high) / 2
            if fits(mid) { low = mid } else { high = mid }
        }
        var trimmed = listing
        trimmed.folders = Array(listing.folders.prefix(low))
        trimmed.truncated = true
        return trimmed
    }

    /// Lists on its own GCD queue, not Swift's cooperative pool: a hung network mount or a pending privacy prompt
    /// blocks this call in the kernel, and must not take a pool thread the host's actors need.
    static func listOffPool(_ path: String?) async -> Swift.Result<Result, Failure> {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Swift.Result { () throws(Failure) in try list(path) })
            }
        }
    }

    private static let queue = DispatchQueue(label: "tether.folder-lister", qos: .userInitiated, attributes: .concurrent)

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
