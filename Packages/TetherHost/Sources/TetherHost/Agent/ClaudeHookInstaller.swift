#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import TetherCore

/// Installs and removes Tether's Claude Code hooks in a `settings.json`, merge-only, idempotent and reversible
/// (AD-18; entry shapes in `docs/contracts/hook-api-v1.md` §5).
///
/// - Every entry is a `command` hook that exits 0 at once, printing nothing, unless the environment carries
///   `TETHER_SESSION_ID` and a `TETHER_HOOK_SOCKET` that is a socket: it then posts its stdin to `tetherd` with
///   `curl --unix-socket`. Claude Code sessions Tether did not launch never reach anything.
/// - A Tether entry is a command hook that posts to `http://localhost/v1/claude/` through `$TETHER_HOOK_SOCKET`, or an
///   entry of the earlier loopback-TCP shape (`url` or `command` with `http://127.0.0.1:<legacyPort>/v1/`).
/// - Install removes every Tether entry that is not exactly the current one for its event (the migration from the
///   loopback-TCP hooks), then appends one matcher-less group per event that has no current entry. Uninstall removes
///   every Tether handler and drops only the groups, event arrays and `hooks` object that the removal emptied.
/// - Nothing is written for a file that is not JSON or not shaped like Claude Code settings, and nothing is written
///   when the file changed after it was read. A write backs the file up first and replaces it atomically.
///
/// The settings path is always given by the caller: this type has no default location.
public struct ClaudeHookInstaller: Sendable {
    /// Events Tether hooks, in install order.
    public static let events = ["PermissionRequest", "SessionStart", "UserPromptSubmit", "PostToolUse",
                                "Notification", "Stop", "SubagentStop", "SessionEnd"]
    /// Seconds Claude Code waits on the `PermissionRequest` hook (AD-10).
    public static let permissionTimeout = 600
    /// Seconds the `PermissionRequest` command gives curl: below `permissionTimeout`, above the broker's
    /// `permissionTimeout − 30 s` expiry, so the host's answer (or its "no decision") always lands first.
    public static let permissionCurlTimeout = 590
    /// Seconds Claude Code waits on an event hook. The listener answers at once, and a wedged daemon must not stall
    /// every prompt (`UserPromptSubmit` defaults to 30 s) or every exit (a `SessionEnd` timeout raises its budget).
    public static let eventTimeout = 5
    /// Seconds an event hook gives curl.
    public static let eventCurlTimeout = 2
    public static let backupInfix = ".tether-backup-"
    /// The URL the hooks post to; curl reaches it through the Unix socket, so the host name is never resolved.
    public static let socketURLPrefix = "http://localhost/v1/claude/"

    public let settingsURL: URL
    /// The port of the earlier loopback-TCP hooks, recognized so install replaces them and uninstall removes them.
    public let legacyPort: UInt16
    /// Test seam: runs after the new file is staged and before the final check and rename.
    public var beforeCommit: (@Sendable () -> Void)?

    public init(settingsURL: URL, legacyPort: UInt16 = TetherConstants.hookPort) {
        self.settingsURL = settingsURL
        self.legacyPort = legacyPort
    }

    /// Prefix of the earlier loopback-TCP hook URLs.
    public var legacyURLPrefix: String { "http://127.0.0.1:\(legacyPort)/v1/" }

    // MARK: Entries

    /// The hook handler Tether installs for `event`.
    public func handler(for event: String) -> SettingsJSON {
        let permission = event == "PermissionRequest"
        return .object([
            .init("type", .string("command")),
            .init("command", .string(permission ? Self.permissionCommand : Self.eventCommand)),
            .init("timeout", .number(String(permission ? Self.permissionTimeout : Self.eventTimeout))),
        ])
    }

    /// Exits 0 with no output unless this is a Tether session whose hook socket exists.
    private static var guardClause: String {
        "[ -n \"$\(SessionRegistry.sessionEnvironmentKey)\" ] && [ -S \"$\(SessionRegistry.hookSocketEnvironmentKey)\" ]"
            + " || exit 0; "
    }

    /// curl posting stdin to `route` through the hook socket. The token and the session id come from the environment
    /// through `--variable %NAME` (curl ≥ 8.3), so neither appears in argv; an unset one makes curl fail, silently.
    private static func curl(flags: String, timeout: Int, route: String) -> String {
        let token = HookToken.environmentKey
        let session = SessionRegistry.sessionEnvironmentKey
        return "/usr/bin/curl \(flags) -m \(timeout) --unix-socket \"$\(SessionRegistry.hookSocketEnvironmentKey)\" -X POST"
            + " --variable %\(token) --variable %\(session)"
            + " --expand-header 'Authorization: Bearer {{\(token)}}'"
            + " --expand-header '\(HookListener.sessionHeader): {{\(session)}}'"
            + " -H 'Content-Type: application/json' --data-binary @- \(socketURLPrefix)\(route)"
    }

    /// Every event but `PermissionRequest`: posts the hook input and prints nothing (`SessionStart` and
    /// `UserPromptSubmit` stdout would be added to Claude's context), always exits 0.
    public static var eventCommand: String {
        guardClause + curl(flags: "-s -o /dev/null", timeout: eventCurlTimeout, route: "event")
            + " >/dev/null 2>&1; exit 0"
    }

    /// `PermissionRequest`: prints the host's answer, the decision JSON or nothing, and always exits 0. curl's output
    /// is printed only when curl succeeded with a 2xx (`-f`), so a 401, a dead daemon or a timeout prints nothing:
    /// "no decision", and Claude Code shows its own prompt.
    public static var permissionCommand: String {
        guardClause + "out=$(" + curl(flags: "-sf", timeout: permissionCurlTimeout, route: "permission")
            + " 2>/dev/null) && printf '%s' \"$out\"; exit 0"
    }

    /// Whether `handler` is one of Tether's, current or earlier.
    public func isTetherHandler(_ handler: SettingsJSON) -> Bool {
        isTether(url: handler["url"]?.stringValue, command: handler["command"]?.stringValue)
    }

    /// Whether `handler` is exactly the entry Tether installs for `event` now.
    public func isCurrentHandler(_ handler: SettingsJSON, event: String) -> Bool {
        handler == self.handler(for: event)
    }

    private func isTether(url: String?, command: String?) -> Bool {
        if let url, url.hasPrefix(legacyURLPrefix) { return true }
        guard let command else { return false }
        if command.contains(legacyURLPrefix) { return true }
        return command.contains(Self.socketURLPrefix) && command.contains("$\(SessionRegistry.hookSocketEnvironmentKey)")
    }

    // MARK: Status

    public enum State: String, Sendable, Equatable {
        case installed
        case partial
        case notInstalled = "not_installed"
    }

    public struct Status: Sendable, Equatable {
        public var settingsPath: String
        public var fileExists: Bool
        /// Events whose hooks are exactly Tether's current entry.
        public var installedEvents: [String]
        /// Events without the current entry, or with an earlier Tether entry still there: Install fixes them.
        public var missingEvents: [String]
        /// Events that still carry an earlier Tether entry (the loopback-TCP shape), which Install replaces.
        public var outdatedEvents: [String] = []

        public var state: State {
            if missingEvents.isEmpty { return .installed }
            return installedEvents.isEmpty && outdatedEvents.isEmpty ? .notInstalled : .partial
        }
    }

    public func status() throws(ClaudeHookInstallerError) -> Status {
        let url = resolvedURL
        let data = try Self.read(url)
        let root = try data.map { data throws(ClaudeHookInstallerError) in try parseSettings(data, url: url) } ?? .object([])
        let outdated = Self.events.filter { outdatedHandlers(in: root, event: $0) > 0 }
        let missing = Self.events.filter { currentHandlers(in: root, event: $0) == 0 || outdated.contains($0) }
        return Status(settingsPath: url.path(percentEncoded: false), fileExists: data != nil,
                      installedEvents: Self.events.filter { !missing.contains($0) }, missingEvents: missing,
                      outdatedEvents: outdated)
    }

    // MARK: Planning

    public enum Action: String, Sendable { case install, uninstall }

    /// A computed edit: the exact bytes that would be written and their diff against the file as read.
    public struct Change: Sendable {
        public var action: Action
        /// The file written: the settings path with symlinks resolved.
        public var fileURL: URL
        /// The file's bytes when read, `nil` when it did not exist.
        public var originalData: Data?
        public var newData: Data
        /// Unified diff of the file; empty when nothing changes.
        public var diff: String
        /// Events whose Tether entry is added (install) or removed (uninstall).
        public var events: [String]
        public var isNoOp: Bool { events.isEmpty }

        /// SHA-256 of the file as read (lowercase hex), or `absent`. A caller that showed the diff passes it back
        /// so the write happens only on the file the owner reviewed.
        public var originalSHA256: String {
            guard let originalData else { return "absent" }
            return SHA256.hash(data: originalData).map { String(format: "%02x", $0) }.joined()
        }
    }

    public func planInstall() throws(ClaudeHookInstallerError) -> Change {
        let url = resolvedURL
        let original = try Self.read(url)
        let parsed = try original.map { data throws(ClaudeHookInstallerError) in try parseSettings(data, url: url) } ?? .object([])
        let outdated = Self.events.filter { outdatedHandlers(in: parsed, event: $0) > 0 }
        // The migration: every Tether entry that is not the current one goes first.
        let (root, _) = strip(parsed) { handler, event in self.isTetherHandler(handler) && !self.isCurrentHandler(handler, event: event) }
        guard case .object(var members) = root else { throw .unexpectedShape(url.path(percentEncoded: false), "not an object") }
        let missing = Self.events.filter { currentHandlers(in: root, event: $0) == 0 }
        guard !missing.isEmpty || !outdated.isEmpty else { return Self.noChange(.install, url: url, original: original) }

        var hooks: [SettingsJSON.Member] = []
        let hooksIndex = members.firstIndex { $0.key == "hooks" }
        if let hooksIndex, case .object(let existing) = members[hooksIndex].value { hooks = existing }
        for event in missing {
            let group = SettingsJSON.object([.init("hooks", .array([handler(for: event)]))])
            if let i = hooks.firstIndex(where: { $0.key == event }), case .array(var groups) = hooks[i].value {
                groups.append(group)
                hooks[i].value = .array(groups)
            } else {
                hooks.append(.init(event, .array([group])))
            }
        }
        if let hooksIndex {
            members[hooksIndex].value = .object(hooks)
        } else if !hooks.isEmpty {
            members.append(.init("hooks", .object(hooks)))
        }
        let touched = Self.events.filter { missing.contains($0) || outdated.contains($0) }
        return try makeChange(.install, url: url, original: original, value: .object(members), events: touched)
    }

    public func planUninstall() throws(ClaudeHookInstallerError) -> Change {
        let url = resolvedURL
        guard let original = try Self.read(url) else { return Self.noChange(.uninstall, url: url, original: nil) }
        let root = try parseSettings(original, url: url)
        var eventKeys: [String] = []
        if case .object(let events)? = root["hooks"] { eventKeys = events.map(\.key) }
        let present = eventKeys.filter { tetherHandlers(in: root, event: $0) > 0 }
        let (stripped, removed) = strip(root) { handler, _ in self.isTetherHandler(handler) }
        guard removed > 0 else { return Self.noChange(.uninstall, url: url, original: original) }
        return try makeChange(.uninstall, url: url, original: original, value: stripped, events: present)
    }

    private static func noChange(_ action: Action, url: URL, original: Data?) -> Change {
        Change(action: action, fileURL: url, originalData: original, newData: original ?? Data(), diff: "", events: [])
    }

    private func makeChange(_ action: Action, url: URL, original: Data?, value: SettingsJSON,
                            events: [String]) throws(ClaudeHookInstallerError) -> Change {
        let originalText = original.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let keepsNoFinalNewline = original != nil && !originalText.isEmpty && !originalText.hasSuffix("\n")
        let newText = value.printed() + (keepsNoFinalNewline ? "" : "\n")
        let newData = Data(newText.utf8)
        try verify(action: action, original: original, new: newData)
        let path = url.path(percentEncoded: false)
        let diff = UnifiedDiff.make(old: originalText, new: newText, oldName: original == nil ? "/dev/null" : path,
                                    newName: path)
        return Change(action: action, fileURL: url, originalData: original, newData: newData, diff: diff, events: events)
    }

    // MARK: Writing

    public struct ApplyResult: Sendable, Equatable {
        public var written: Bool
        public var backupURL: URL?
    }

    /// Writes `change`: backup, staged temp file, final check that the file is still as read, atomic rename.
    @discardableResult
    public func apply(_ change: Change, now: Date = Date()) throws(ClaudeHookInstallerError) -> ApplyResult {
        guard !change.isNoOp else { return ApplyResult(written: false, backupURL: nil) }
        let url = change.fileURL
        let path = url.path(percentEncoded: false)
        guard try Self.read(url) == change.originalData else { throw .concurrentModification(path) }

        let directory = url.deletingLastPathComponent()
        var mode: mode_t = 0o600
        var backupURL: URL?
        if let original = change.originalData {
            var info = stat()
            if stat(path, &info) == 0 { mode = info.st_mode & 0o7777 }
            backupURL = try Self.writeBackup(original, for: url, now: now)
        } else {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                throw .io(directory.path(percentEncoded: false), error.localizedDescription)
            }
        }

        let temp = directory.appending(path: ".\(url.lastPathComponent).tether-tmp-\(UUID().uuidString)")
        let tempPath = temp.path(percentEncoded: false)
        do {
            try Self.writeExclusive(change.newData, to: tempPath, mode: mode)
        } catch {
            if let backupURL { unlink(backupURL.path(percentEncoded: false)) }
            throw error
        }
        beforeCommit?()
        let current: Data?
        do {
            current = try Self.read(url)
        } catch {
            unlink(tempPath)
            if let backupURL { unlink(backupURL.path(percentEncoded: false)) }
            throw error
        }
        guard current == change.originalData else {
            unlink(tempPath)
            if let backupURL { unlink(backupURL.path(percentEncoded: false)) }
            throw .concurrentModification(path)
        }
        guard rename(tempPath, path) == 0 else {
            let reason = String(cString: strerror(errno))
            unlink(tempPath)
            if let backupURL { unlink(backupURL.path(percentEncoded: false)) }
            throw .io(path, reason)
        }
        let dirFD = open(directory.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        if dirFD >= 0 {
            fsync(dirFD)
            close(dirFD)
        }
        return ApplyResult(written: true, backupURL: backupURL)
    }

    // MARK: Internals

    /// The settings path with symlinks resolved, so a linked dotfile is written through, never replaced.
    var resolvedURL: URL { settingsURL.standardizedFileURL.resolvingSymlinksInPath() }

    func parseSettings(_ data: Data, url: URL) throws(ClaudeHookInstallerError) -> SettingsJSON {
        let path = url.path(percentEncoded: false)
        let root: SettingsJSON
        do {
            root = try SettingsJSON.parse(data)
        } catch {
            throw .malformed(path, error.description)
        }
        guard case .object = root else { throw .unexpectedShape(path, "the top level is not an object") }
        guard let hooks = root["hooks"] else { return root }
        guard case .object(let events) = hooks else { throw .unexpectedShape(path, "\"hooks\" is not an object") }
        for event in events {
            guard case .array(let groups) = event.value else {
                throw .unexpectedShape(path, "\"hooks.\(event.key)\" is not an array")
            }
            for (i, group) in groups.enumerated() {
                guard case .object = group, case .array? = group["hooks"] else {
                    throw .unexpectedShape(path, "\"hooks.\(event.key)[\(i)]\" has no \"hooks\" array")
                }
            }
        }
        return root
    }

    func tetherHandlers(in root: SettingsJSON, event: String) -> Int {
        handlers(in: root, event: event, where: isTetherHandler)
    }

    func currentHandlers(in root: SettingsJSON, event: String) -> Int {
        handlers(in: root, event: event) { isCurrentHandler($0, event: event) }
    }

    func outdatedHandlers(in root: SettingsJSON, event: String) -> Int {
        handlers(in: root, event: event) { isTetherHandler($0) && !isCurrentHandler($0, event: event) }
    }

    private func handlers(in root: SettingsJSON, event: String, where matches: (SettingsJSON) -> Bool) -> Int {
        guard case .array(let groups)? = root["hooks"]?[event] else { return 0 }
        return groups.reduce(0) { count, group in
            guard case .array(let handlers)? = group["hooks"] else { return count }
            return count + handlers.filter(matches).count
        }
    }

    /// `root` without the handlers `remove` picks (given the handler and its event), dropping only the containers
    /// that their removal emptied.
    func strip(_ root: SettingsJSON,
               removing remove: (SettingsJSON, String) -> Bool) -> (value: SettingsJSON, removed: Int) {
        guard case .object(var members) = root, let hooksIndex = members.firstIndex(where: { $0.key == "hooks" }),
              case .object(let events) = members[hooksIndex].value else { return (root, 0) }
        var removed = 0
        var newEvents: [SettingsJSON.Member] = []
        for event in events {
            guard case .array(let groups) = event.value else {
                newEvents.append(event)
                continue
            }
            var newGroups: [SettingsJSON] = []
            for group in groups {
                guard case .object(var groupMembers) = group,
                      let i = groupMembers.firstIndex(where: { $0.key == "hooks" }),
                      case .array(let handlers) = groupMembers[i].value else {
                    newGroups.append(group)
                    continue
                }
                let kept = handlers.filter { !remove($0, event.key) }
                removed += handlers.count - kept.count
                if kept.isEmpty, !handlers.isEmpty { continue }
                groupMembers[i].value = .array(kept)
                newGroups.append(.object(groupMembers))
            }
            if newGroups.isEmpty, !groups.isEmpty { continue }
            newEvents.append(.init(event.key, .array(newGroups)))
        }
        if newEvents.isEmpty, !events.isEmpty {
            members.remove(at: hooksIndex)
        } else {
            members[hooksIndex].value = .object(newEvents)
        }
        return (.object(members), removed)
    }

    /// Independent check of the bytes about to be written, through `JSONSerialization`: apart from Tether's handlers
    /// the file means exactly what it meant, and Tether's handlers are exactly the §5 shapes.
    private func verify(action: Action, original: Data?, new: Data) throws(ClaudeHookInstallerError) {
        func fail(_ why: String) -> ClaudeHookInstallerError { .verificationFailed(why) }
        guard let newValue = try? JSONSerialization.jsonObject(with: new, options: [.fragmentsAllowed]) else {
            throw fail("the new file does not parse")
        }
        let originalValue: Any
        if let original {
            guard let value = try? JSONSerialization.jsonObject(with: original, options: [.fragmentsAllowed]) else {
                throw fail("the original file does not parse")
            }
            originalValue = value
        } else {
            originalValue = NSDictionary()
        }
        guard Self.deepEqual(foundationStrip(newValue), foundationStrip(originalValue)) else {
            throw fail("settings other than Tether's hooks would change")
        }
        for event in Self.events {
            let added = foundationTetherHandlers(newValue, event: event)
            switch action {
            case .uninstall:
                guard added.isEmpty else { throw fail("a Tether hook on \(event) would remain") }
            case .install:
                guard let desired = try? JSONSerialization.jsonObject(with: Data(handler(for: event).printed().utf8)) else {
                    throw fail("the \(event) entry does not parse")
                }
                // Earlier entries are gone; current ones stay as they were, or the current entry is added.
                let kept = foundationTetherHandlers(originalValue, event: event).filter { Self.deepEqual($0, desired) }
                let expected: [Any] = kept.isEmpty ? [desired] : kept
                guard Self.deepEqual(added as NSArray, expected as NSArray) else {
                    throw fail("the Tether hook on \(event) is not the expected entry")
                }
            }
        }
    }

    private func foundationIsTether(_ handler: Any) -> Bool {
        guard let handler = handler as? NSDictionary else { return false }
        return isTether(url: handler["url"] as? String, command: handler["command"] as? String)
    }

    private func foundationTetherHandlers(_ root: Any, event: String) -> [Any] {
        guard let groups = ((root as? NSDictionary)?["hooks"] as? NSDictionary)?[event] as? NSArray else { return [] }
        return groups.flatMap { group -> [Any] in
            guard let handlers = (group as? NSDictionary)?["hooks"] as? NSArray else { return [] }
            return handlers.filter(foundationIsTether)
        }
    }

    private func foundationStrip(_ root: Any) -> Any {
        guard var out = root as? [String: Any], let events = out["hooks"] as? [String: Any] else { return root }
        var newEvents: [String: Any] = [:]
        for (key, value) in events {
            guard let groups = value as? [Any] else {
                newEvents[key] = value
                continue
            }
            var newGroups: [Any] = []
            for group in groups {
                guard var groupDict = group as? [String: Any], let handlers = groupDict["hooks"] as? [Any] else {
                    newGroups.append(group)
                    continue
                }
                let kept = handlers.filter { !foundationIsTether($0) }
                if kept.isEmpty, !handlers.isEmpty { continue }
                groupDict["hooks"] = kept
                newGroups.append(groupDict)
            }
            if newGroups.isEmpty, !groups.isEmpty { continue }
            newEvents[key] = newGroups
        }
        if newEvents.isEmpty, !events.isEmpty {
            out.removeValue(forKey: "hooks")
        } else {
            out["hooks"] = newEvents
        }
        return out
    }

    /// Structural equality that tells `true` from `1` (`NSNumber` equality does not).
    static func deepEqual(_ a: Any, _ b: Any) -> Bool {
        switch (a, b) {
        case (let a as NSDictionary, let b as NSDictionary):
            guard a.count == b.count else { return false }
            for (key, value) in a {
                guard let other = b[key], deepEqual(value, other) else { return false }
            }
            return true
        case (let a as NSArray, let b as NSArray):
            return a.count == b.count && zip(a, b).allSatisfy { deepEqual($0, $1) }
        case (let a as String, let b as String):
            return a == b
        case (is NSNull, is NSNull):
            return true
        #if canImport(Darwin)
        case (let a as NSNumber, let b as NSNumber):
            let aBool = CFGetTypeID(a) == CFBooleanGetTypeID()
            let bBool = CFGetTypeID(b) == CFBooleanGetTypeID()
            return aBool == bBool && a == b
        #else
        // swift-corelibs-foundation's JSONSerialization yields Swift `Bool` for JSON booleans, never `NSNumber`.
        case (let a as Bool, let b as Bool):
            return a == b
        case (is Bool, _), (_, is Bool):
            return false
        case (let a as NSNumber, let b as NSNumber):
            return a == b
        #endif
        default:
            return false
        }
    }

    static func read(_ url: URL) throws(ClaudeHookInstallerError) -> Data? {
        let path = url.path(percentEncoded: false)
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw .io(path, String(cString: strerror(errno)))
        }
        defer { close(fd) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = buffer.withUnsafeMutableBytes { Foundation.read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                throw .io(path, String(cString: strerror(errno)))
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return data
    }

    static func writeExclusive(_ data: Data, to path: String, mode: mode_t) throws(ClaudeHookInstallerError) {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard fd >= 0 else { throw .io(path, String(cString: strerror(errno))) }
        var failure: String?
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    failure = String(cString: strerror(errno))
                    return
                }
                offset += n
            }
        }
        if failure == nil, fchmod(fd, mode) != 0 || fsync(fd) != 0 { failure = String(cString: strerror(errno)) }
        close(fd)
        if let failure {
            unlink(path)
            throw .io(path, failure)
        }
    }

    /// Copies the file as read to `settings.json.tether-backup-<UTC ms timestamp>` (mode 0600), next to it.
    static func writeBackup(_ data: Data, for url: URL, now: Date) throws(ClaudeHookInstallerError) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        let base = url.lastPathComponent + backupInfix + formatter.string(from: now)
        let directory = url.deletingLastPathComponent()
        for attempt in 0..<100 {
            let candidate = directory.appending(path: attempt == 0 ? base : "\(base)-\(attempt)")
            if access(candidate.path(percentEncoded: false), F_OK) == 0 { continue }
            try writeExclusive(data, to: candidate.path(percentEncoded: false), mode: 0o600)
            return candidate
        }
        throw .io(directory.path(percentEncoded: false), "no free backup name for \(base)")
    }
}

public enum ClaudeHookInstallerError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The file is not valid JSON; nothing was written.
    case malformed(String, String)
    /// The file is JSON but not shaped like Claude Code settings; nothing was written.
    case unexpectedShape(String, String)
    /// The file changed after it was read; nothing was written.
    case concurrentModification(String)
    /// The computed file failed the independent check; nothing was written.
    case verificationFailed(String)
    case io(String, String)

    public var description: String {
        switch self {
        case .malformed(let path, let detail): "\(path) is not valid JSON (\(detail)); nothing was written."
        case .unexpectedShape(let path, let detail):
            "\(path) is not shaped like Claude Code settings: \(detail); nothing was written."
        case .concurrentModification(let path):
            "\(path) changed while Tether was editing it; nothing was written. Try again."
        case .verificationFailed(let detail): "The edit failed its safety check (\(detail)); nothing was written."
        case .io(let path, let detail): "\(path): \(detail)"
        }
    }
}
