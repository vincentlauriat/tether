import Foundation

// Folder browsing (codes 0x0080–0x0081): lets a paired device pick a session's working directory on the host
// instead of typing it. Sent only to hosts that list `HostFeature.folderList`.

/// `FolderList` (C→H): asks for the sub-folders of `path` on the host.
///
/// `path` follows `SessionCreate.cwd`: absent or blank is the home folder; `~`, `~/…` and relative paths start from
/// the home folder. The host answers `FolderListing{request_id}`, or a non-fatal `Error(folder.unreadable,
/// ref: request_id)` when the path is missing, not a folder, or cannot be read.
public struct FolderList: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var path: String?

    public init(requestID: WireID, path: String? = nil) {
        self.requestID = requestID
        self.path = path
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case path
    }
}

/// `FolderListing` (H→C): the answer to `FolderList{request_id}`.
///
/// `path` is the resolved absolute path (what to send back as `SessionCreate.cwd`). `folders` holds the names of the
/// sub-folders, sorted case-insensitively, hidden ones included (the client chooses whether to show them); symbolic
/// links that resolve to a folder count as folders. `truncated` is true when the host capped the list.
public struct FolderListing: Sendable, Equatable, Codable {
    /// Most names a host sends in one listing, keeping the frame far below the 1 MiB cap.
    public static let maxFolders = 2_000

    public var requestID: WireID
    public var path: String
    public var folders: [String]
    public var truncated: Bool

    public init(requestID: WireID, path: String, folders: [String], truncated: Bool = false) {
        self.requestID = requestID
        self.path = path
        self.folders = folders
        self.truncated = truncated
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try c.decode(WireID.self, forKey: .requestID)
        path = try c.decode(String.self, forKey: .path)
        folders = try c.decode([String].self, forKey: .folders)
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(requestID, forKey: .requestID)
        try c.encode(path, forKey: .path)
        try c.encode(folders, forKey: .folders)
        if truncated { try c.encode(true, forKey: .truncated) }
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case path
        case folders
        case truncated
    }

    /// The parent folder of `path`, or `nil` at the root.
    public var parent: String? {
        guard path != "/", !path.isEmpty else { return nil }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/") else { return nil }
        let up = String(trimmed[..<slash])
        return up.isEmpty ? "/" : up
    }
}
