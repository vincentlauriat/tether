// Vendored by Tether: generated once from SwiftTerm v1.99.4 (b30669619244453a66b14a6b10ec859e3016d6fd)
// by Sources/SwiftTermBuildInfoGenerator with the arguments SwiftTermBuildInfoPlugin passes,
// replacing the build-tool plugin. Regenerate on update; see Vendor/SwiftTerm/VENDORED.md.
#if !SWIFTTERM_EMBEDDED
// This file is generated. Do not edit it.

/// Source-control information for this SwiftTerm build.
public enum SwiftTermBuildInfo {
    /// The Git branch, if the build uses a branch checkout.
    public static let branch: String? = nil

    /// The exact Git tag for the current commit, if one is available.
    public static let tag: String? = "v1.99.4"

    /// The full Git commit identifier, if one is available.
    public static let commit: String? = "b30669619244453a66b14a6b10ec859e3016d6fd"

    /// Whether the repository had uncommitted changes during the build.
    ///
    /// This value is `nil` when neither Git nor an environment fallback
    /// can determine the worktree state.
    public static let hasUncommittedChanges: Bool? = false

    /// A value suitable for display in logs and diagnostic output.
    ///
    /// This value uses the exact tag when available. Otherwise, it uses the
    /// first 12 characters of the commit identifier. It is `"unknown"` when
    /// the package has no Git information. Modified builds have a `-modified`
    /// suffix.
    public static let version: String = {
        let base = tag ?? commit.map { String($0.prefix(12)) } ?? "unknown"
        return hasUncommittedChanges == true ? "\(base)-modified" : base
    }()
}

#endif
