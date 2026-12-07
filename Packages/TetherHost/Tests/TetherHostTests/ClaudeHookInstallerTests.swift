#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Synchronization
import Testing
@testable import TetherHost

/// E03 story 2: Tether's Claude Code hooks are merged into a settings file and removed from it without touching
/// anything else (AD-18, `docs/contracts/hook-api-v1.md` §5).
///
/// Every test works on a settings file in a fresh temporary directory; `HookFixture.directory()` refuses a path
/// under the real `~/.claude`.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct ClaudeHookInstallerTests {}

enum HookFixture {
    /// A settings file shaped like the owner's: OMC, superpowers and RTK hooks on the events Tether also uses, a
    /// statusLine, permissions, env, plugins. Printed in Claude Code's own style (`JSON.stringify(_, null, 2)`).
    static let rich = #"""
    {
      "$schema": "https://json.schemastore.org/claude-code-settings.json",
      "env": {
        "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "64000",
        "OMC_STATE_DIR": "~/.omc"
      },
      "permissions": {
        "allow": [
          "Bash(npm run lint)",
          "Bash(rtk *)"
        ],
        "deny": [
          "Read(./.env)"
        ],
        "defaultMode": "default"
      },
      "statusLine": {
        "type": "command",
        "command": "~/.claude/hud/omc-hud.mjs | rtk statusline",
        "padding": 0
      },
      "hooks": {
        "SessionStart": [
          {
            "matcher": "startup|resume|clear|compact",
            "hooks": [
              {
                "type": "command",
                "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/session-start.sh\"",
                "timeout": 10
              }
            ]
          },
          {
            "hooks": [
              {
                "type": "command",
                "command": "node ~/.omc/hooks/session-start.mjs"
              }
            ]
          }
        ],
        "UserPromptSubmit": [
          {
            "hooks": [
              {
                "type": "command",
                "command": "node ~/.omc/hooks/keyword-detector.mjs",
                "timeout": 5
              }
            ]
          }
        ],
        "PreToolUse": [
          {
            "matcher": "Bash",
            "hooks": [
              {
                "type": "command",
                "command": "rtk hook pre-bash"
              }
            ]
          }
        ],
        "PostToolUse": [
          {
            "matcher": "*",
            "hooks": [
              {
                "type": "command",
                "command": "node ~/.omc/hooks/post-tool.mjs",
                "async": true
              }
            ]
          }
        ],
        "Stop": [
          {
            "hooks": [
              {
                "type": "command",
                "command": "node ~/.omc/hooks/persistent-mode.mjs"
              },
              {
                "type": "http",
                "url": "http://127.0.0.1:9999/stop",
                "timeout": 3
              }
            ]
          }
        ]
      },
      "enabledPlugins": {
        "superpowers@claude-plugins-official": true,
        "oh-my-claudecode@omc": true,
        "legacy@old": false
      },
      "cleanupPeriodDays": 30,
      "feedbackSurveyRate": 0.05,
      "model": null,
      "outputStyle": "Expliqué — café ☕ 🚀",
      "additionalDirectories": [],
      "spinnerVerbs": {}
    }

    """#

    /// Valid JSON in a style the printer does not reproduce: compact, escaped slash and surrogate pair, `1.0`, `1E3`.
    static let compact = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"a\/b \ud83d\ude00"}]}]},"n":1.0,"e":1E3,"x":null,"t":true,"arr":[],"o":{}}"#

    static var realClaudeDirectory: String {
        FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath()
            .path(percentEncoded: false) + "/.claude"
    }

    /// A fresh temporary directory, removed by the caller; never under the real `~/.claude`.
    static func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "tether-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let resolved = dir.resolvingSymlinksInPath().path(percentEncoded: false)
        try #require(!resolved.hasPrefix(realClaudeDirectory), "test settings must never be under the real ~/.claude")
        return dir
    }

    static func withSettings<T>(_ content: String?, _ body: (URL, ClaudeHookInstaller) throws -> T) throws -> T {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "settings.json")
        if let content { try Data(content.utf8).write(to: url) }
        let installer = ClaudeHookInstaller(settingsURL: url)
        try #require(!installer.resolvedURL.path(percentEncoded: false).hasPrefix(realClaudeDirectory))
        return try body(url, installer)
    }

    static func listing(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)).sorted()
    }

    static func backups(_ dir: URL) throws -> [String] {
        try listing(dir).filter { $0.contains(ClaudeHookInstaller.backupInfix) }
    }

    static func foundation(_ data: Data) throws -> Any {
        try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// `jq -S .` of a file, or `nil` when jq is not installed.
    static func jqSorted(_ url: URL) throws -> String? {
        let candidates = ["/opt/homebrew/bin/jq", "/usr/local/bin/jq", "/usr/bin/jq"]
        guard let jq = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let process = Process()
        process.executableURL = URL(filePath: jq)
        process.arguments = ["-S", ".", url.path(percentEncoded: false)]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self)
    }

    /// The §5 commands as `docs/contracts/hook-api-v1.md` spells them, independent of the installer's code.
    static let contractEventCommand = #"[ -n "$TETHER_SESSION_ID" ] && [ -S "$TETHER_HOOK_SOCKET" ] || exit 0; "#
        + #"/usr/bin/curl -s -o /dev/null -m 2 --unix-socket "$TETHER_HOOK_SOCKET" -X POST --variable %TETHER_HOOK_TOKEN "#
        + #"--variable %TETHER_SESSION_ID --expand-header 'Authorization: Bearer {{TETHER_HOOK_TOKEN}}' "#
        + #"--expand-header 'X-Tether-Session: {{TETHER_SESSION_ID}}' -H 'Content-Type: application/json' "#
        + #"--data-binary @- http://localhost/v1/claude/event >/dev/null 2>&1; exit 0"#
    static let contractPermissionCommand = #"[ -n "$TETHER_SESSION_ID" ] && [ -S "$TETHER_HOOK_SOCKET" ] || exit 0; "#
        + #"out=$(/usr/bin/curl -sf -m 590 --unix-socket "$TETHER_HOOK_SOCKET" -X POST --variable %TETHER_HOOK_TOKEN "#
        + #"--variable %TETHER_SESSION_ID --expand-header 'Authorization: Bearer {{TETHER_HOOK_TOKEN}}' "#
        + #"--expand-header 'X-Tether-Session: {{TETHER_SESSION_ID}}' -H 'Content-Type: application/json' "#
        + #"--data-binary @- http://localhost/v1/claude/permission 2>/dev/null) && printf '%s' "$out"; exit 0"#

    static func contractEntry(command: String, timeout: Int) throws -> Any {
        try foundation(JSONSerialization.data(withJSONObject: ["type": "command", "command": command, "timeout": timeout]))
    }

    /// The loopback-TCP entries an earlier Tether installed, as that version's contract spelled them.
    static func legacyHTTP(path: String, timeout: Int, port: Int = 7342) -> String {
        #"{"type":"http","url":"http://127.0.0.1:\#(port)\#(path)","timeout":\#(timeout),"#
            + #""headers":{"Authorization":"Bearer $TETHER_HOOK_TOKEN","X-Tether-Session":"$TETHER_SESSION_ID"},"#
            + #""allowedEnvVars":["TETHER_HOOK_TOKEN","TETHER_SESSION_ID"]}"#
    }

    static let legacySessionStart = #"{"type":"command","command":"[ -n \"$TETHER_SESSION_ID\" ] || exit 0; "#
        + #"/usr/bin/curl -s -o /dev/null -m 2 -X POST --variable %TETHER_HOOK_TOKEN --variable %TETHER_SESSION_ID "#
        + #"--expand-header 'Authorization: Bearer {{TETHER_HOOK_TOKEN}}' --expand-header 'X-Tether-Session: "#
        + #"{{TETHER_SESSION_ID}}' -H 'Content-Type: application/json' --data-binary @- "#
        + #"http://127.0.0.1:7342/v1/claude/event >/dev/null 2>&1; exit 0","timeout":5}"#

    /// `rich` with the earlier Tether's eight entries appended, one matcher-less group per event.
    static var richWithLegacyHooks: String {
        var root = try! SettingsJSON.parse(Data(rich.utf8))
        guard case .object(var members) = root, let i = members.firstIndex(where: { $0.key == "hooks" }),
              case .object(var events) = members[i].value else { return rich }
        for event in ClaudeHookInstaller.events {
            let text = switch event {
            case "PermissionRequest": legacyHTTP(path: "/v1/claude/permission", timeout: 600)
            case "SessionStart": legacySessionStart
            default: legacyHTTP(path: "/v1/claude/event", timeout: 2)
            }
            let group = SettingsJSON.object([.init("hooks", .array([try! SettingsJSON.parse(Data(text.utf8))]))])
            if let j = events.firstIndex(where: { $0.key == event }), case .array(var groups) = events[j].value {
                groups.append(group)
                events[j].value = .array(groups)
            } else {
                events.append(.init(event, .array([group])))
            }
        }
        members[i].value = .object(events)
        root = .object(members)
        return root.printed() + "\n"
    }

    static func handlers(_ root: Any, _ event: String) -> [NSDictionary] {
        let groups = ((root as? NSDictionary)?["hooks"] as? NSDictionary)?[event] as? [NSDictionary] ?? []
        return groups.flatMap { $0["hooks"] as? [NSDictionary] ?? [] }
    }
}

// MARK: - The order-preserving JSON

extension ClaudeHookInstallerTests {
    @Suite struct SettingsJSONTests {
        @Test func richFixtureIsInClaudeCodeStyle() throws {
            let value = try SettingsJSON.parse(Data(HookFixture.rich.utf8))
            #expect(value.printed() + "\n" == HookFixture.rich)
        }

        @Test func keepsOrderAndNumberLexemes() throws {
            let value = try SettingsJSON.parse(Data(#"{"b":1.0,"a":1E3,"c":-0.5e-2,"d":"\u001b\"\\\/é"}"#.utf8))
            #expect(value.printed() == "{\n  \"b\": 1.0,\n  \"a\": 1E3,\n  \"c\": -0.5e-2,\n  \"d\": \"\\u001b\\\"\\\\/é\"\n}")
        }

        @Test func refusesWhatItCannotKeepExactly() {
            for text in ["", " ", "{\"a\":1,\"a\":2}", "\u{FEFF}{}", "{\"a\":\"\\ud800\"}", "{\"a\":01}", "{\"a\":1.}",
                         "{\"a\":\"x\ny\"}", "{\"a\":1,}", "// c\n{}", "{} {}", "{\"a\" 1}", "[1,]", "nul"] {
                #expect(throws: SettingsJSONError.self, "\(text.debugDescription)") {
                    _ = try SettingsJSON.parse(Data(text.utf8))
                }
            }
        }

        @Test func errorsCarryLineAndColumn() {
            do {
                _ = try SettingsJSON.parse(Data("{\n  \"a\": 1,\n  \"b\": ,\n}".utf8))
                Issue.record("parsed")
            } catch {
                #expect(error.line == 3 && error.column == 8, "\(error)")
            }
        }
    }
}

// MARK: - AC 3: install merges, never overwrites

extension ClaudeHookInstallerTests {
    @Suite struct InstallTests {
        @Test func richFileKeepsEverythingAndGetsOneGroupPerEvent() throws {
            try HookFixture.withSettings(HookFixture.rich) { url, installer in
                chmod(url.path(percentEncoded: false), 0o644)
                let change = try installer.planInstall()
                #expect(change.events == ClaudeHookInstaller.events)
                // Only added lines: not one byte of the owner's file is rewritten.
                let body = change.diff.split(separator: "\n").dropFirst(2)
                #expect(!body.contains { $0.hasPrefix("-") }, "\(change.diff)")
                #expect(try FileHandle(forReadingFrom: url).readToEnd() == Data(HookFixture.rich.utf8), "plan writes nothing")

                let result = try installer.apply(change)
                let dir = url.deletingLastPathComponent()
                let backup = try #require(result.backupURL)
                #expect(backup.lastPathComponent.hasPrefix("settings.json.tether-backup-"))
                #expect(try Data(contentsOf: backup) == Data(HookFixture.rich.utf8))
                #expect(posixMode(backup) & 0o777 == 0o600)
                #expect(posixMode(url) & 0o777 == 0o644, "mode kept")
                #expect(try HookFixture.listing(dir) == ["settings.json", backup.lastPathComponent], "no temp file left")

                let before = try HookFixture.foundation(Data(HookFixture.rich.utf8)) as! NSDictionary
                let after = try HookFixture.foundation(Data(contentsOf: url)) as! NSDictionary
                for key in before.allKeys as! [String] where key != "hooks" {
                    #expect(ClaudeHookInstaller.deepEqual(before[key]!, after[key]!), "\(key) unchanged")
                }
                #expect(Set(after.allKeys as! [String]) == Set(before.allKeys as! [String]))
                let beforeHooks = before["hooks"] as! NSDictionary
                let afterHooks = after["hooks"] as! NSDictionary
                for event in Set(beforeHooks.allKeys as! [String]).union(ClaudeHookInstaller.events) {
                    let old = beforeHooks[event] as? [Any] ?? []
                    let new = afterHooks[event] as? [Any] ?? []
                    let tetherCount = ClaudeHookInstaller.events.contains(event) ? 1 : 0
                    #expect(new.count == old.count + tetherCount, "\(event)")
                    #expect(ClaudeHookInstaller.deepEqual(Array(new.prefix(old.count)) as NSArray, old as NSArray),
                            "\(event): the owner's groups are first and unchanged")
                    if tetherCount == 1 {
                        let group = try #require(new.last as? NSDictionary)
                        #expect(group["matcher"] == nil && (group["hooks"] as? [Any])?.count == 1)
                    }
                }
                #expect(try installer.status().state == .installed)
            }
        }

        @Test func entriesAreTheContractShapes() throws {
            try HookFixture.withSettings(nil) { url, installer in
                try installer.apply(try installer.planInstall())
                let root = try HookFixture.foundation(Data(contentsOf: url))
                let permission = try HookFixture.contractEntry(command: HookFixture.contractPermissionCommand, timeout: 600)
                let event = try HookFixture.contractEntry(command: HookFixture.contractEventCommand, timeout: 5)
                #expect(ClaudeHookInstaller.deepEqual(HookFixture.handlers(root, "PermissionRequest") as NSArray, [permission] as NSArray))
                for name in ["SessionStart", "UserPromptSubmit", "PostToolUse", "Notification", "Stop", "SubagentStop",
                             "SessionEnd"] {
                    #expect(ClaudeHookInstaller.deepEqual(HookFixture.handlers(root, name) as NSArray, [event] as NSArray), "\(name)")
                }

                let text = try String(contentsOf: url, encoding: .utf8)
                #expect(!text.contains("onFailure"))
                #expect(!text.contains("\"http\"") && !text.contains("127.0.0.1"), "no loopback TCP hook")
                #expect(text.range(of: "[0-9a-f]{64}", options: .regularExpression) == nil, "no token is written")
                #expect(!text.contains(HookToken.random().value))
            }
        }

        @Test func missingFileIsCreatedWithoutBackup() throws {
            let dir = try HookFixture.directory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "nested/.claude/settings.json")
            let installer = ClaudeHookInstaller(settingsURL: url)
            #expect(try installer.status() == .init(settingsPath: installer.resolvedURL.path(percentEncoded: false),
                                                    fileExists: false, installedEvents: [],
                                                    missingEvents: ClaudeHookInstaller.events))
            let change = try installer.planInstall()
            #expect(change.diff.hasPrefix("--- /dev/null\n"))
            let result = try installer.apply(change)
            #expect(result.written && result.backupURL == nil)
            let root = try HookFixture.foundation(Data(contentsOf: url)) as! NSDictionary
            #expect(root.allKeys as? [String] == ["hooks"])
            #expect(Set(((root["hooks"] as! NSDictionary).allKeys as! [String])) == Set(ClaudeHookInstaller.events))
        }

        @Test func emptyObjectGetsOnlyHooks() throws {
            try HookFixture.withSettings("{}\n") { url, installer in
                try installer.apply(try installer.planInstall())
                try installer.apply(try installer.planUninstall())
                #expect(try String(contentsOf: url, encoding: .utf8) == "{}\n")
            }
        }

        @Test func symlinkedSettingsAreWrittenThrough() throws {
            let dir = try HookFixture.directory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let dotfiles = dir.appending(path: "dotfiles")
            try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
            let target = dotfiles.appending(path: "settings.json")
            try Data(HookFixture.rich.utf8).write(to: target)
            let link = dir.appending(path: "settings.json")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            let installer = ClaudeHookInstaller(settingsURL: link)
            let result = try installer.apply(try installer.planInstall())
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false))
                    == target.path(percentEncoded: false), "the link is kept")
            #expect(result.backupURL?.deletingLastPathComponent().lastPathComponent == "dotfiles")
            #expect(try installer.status().state == .installed)
        }
    }
}

// MARK: - AC 4 and AC 5: idempotent install, exact uninstall

extension ClaudeHookInstallerTests {
    @Suite struct ReinstallAndUninstallTests {
        @Test func reinstallWritesNothing() throws {
            try HookFixture.withSettings(HookFixture.rich) { url, installer in
                try installer.apply(try installer.planInstall())
                let installed = try Data(contentsOf: url)
                let dir = url.deletingLastPathComponent()
                let backups = try HookFixture.backups(dir)
                let again = try installer.planInstall()
                #expect(again.isNoOp && again.diff.isEmpty)
                #expect(try installer.apply(again) == .init(written: false, backupURL: nil))
                #expect(try Data(contentsOf: url) == installed)
                #expect(try HookFixture.backups(dir) == backups)
            }
        }

        @Test func uninstallRestoresTheFileExactly() throws {
            try HookFixture.withSettings(HookFixture.rich) { url, installer in
                let first = try installer.apply(try installer.planInstall())
                let backup = try #require(first.backupURL)
                let removal = try installer.planUninstall()
                #expect(Set(removal.events) == Set(ClaudeHookInstaller.events))
                let second = try installer.apply(removal)
                #expect(second.backupURL != nil, "uninstall backs up too")
                #expect(try Data(contentsOf: url) == Data(HookFixture.rich.utf8))
                if let restored = try HookFixture.jqSorted(url), let original = try HookFixture.jqSorted(backup) {
                    #expect(restored == original, "jq -S of the result equals jq -S of the backup")
                }
                #expect(try installer.status().state == .notInstalled)
            }
        }

        @Test func foreignStyleFileRoundTripsInMeaning() throws {
            try HookFixture.withSettings(HookFixture.compact) { url, installer in
                let original = try HookFixture.foundation(Data(HookFixture.compact.utf8))
                try installer.apply(try installer.planInstall())
                try installer.apply(try installer.planUninstall())
                let restored = try HookFixture.foundation(Data(contentsOf: url))
                #expect(ClaudeHookInstaller.deepEqual(restored, original))
                let dir = url.deletingLastPathComponent()
                let originalCopy = dir.appending(path: "original.json")
                try Data(HookFixture.compact.utf8).write(to: originalCopy)
                if let a = try HookFixture.jqSorted(url), let b = try HookFixture.jqSorted(originalCopy) { #expect(a == b) }
            }
        }

        @Test func partialInstallFillsOnlyTheGapsAndUninstallKeepsTheOwnersGroup() throws {
            let installer = ClaudeHookInstaller(settingsURL: URL(filePath: "/unused"))
            let permission = installer.handler(for: "PermissionRequest").printed()
            let start = #"{"hooks":{"PermissionRequest":[{"matcher":"Bash","hooks":[{"type":"command","command":"x"},"#
                + permission + "]}]}}"
            try HookFixture.withSettings(start) { url, installer in
                let status = try installer.status()
                #expect(status.state == .partial && status.installedEvents == ["PermissionRequest"])
                let change = try installer.planInstall()
                #expect(change.events == Array(ClaudeHookInstaller.events.dropFirst()))
                try installer.apply(change)
                let root = try HookFixture.foundation(Data(contentsOf: url))
                #expect(HookFixture.handlers(root, "PermissionRequest").count == 2, "not added twice")
                try installer.apply(try installer.planUninstall())
                let after = try HookFixture.foundation(Data(contentsOf: url))
                let expected = try HookFixture.foundation(Data(
                    #"{"hooks":{"PermissionRequest":[{"matcher":"Bash","hooks":[{"type":"command","command":"x"}]}]}}"#.utf8))
                #expect(ClaudeHookInstaller.deepEqual(after, expected))
            }
        }

        @Test func uninstallWithoutTetherHooksWritesNothing() throws {
            try HookFixture.withSettings(HookFixture.rich) { url, installer in
                let change = try installer.planUninstall()
                #expect(change.isNoOp)
                #expect(try installer.apply(change) == .init(written: false, backupURL: nil))
                #expect(try HookFixture.listing(url.deletingLastPathComponent()) == ["settings.json"])
            }
            let dir = try HookFixture.directory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let missing = ClaudeHookInstaller(settingsURL: dir.appending(path: "settings.json"))
            #expect(try missing.planUninstall().isNoOp)
            #expect(try HookFixture.listing(dir).isEmpty)
        }

        @Test func anEarlierEntryOnAnotherPortIsNotTether() throws {
            try HookFixture.withSettings(HookFixture.richWithLegacyHooks) { _, installer throws in
                #expect(try installer.status().state == .partial)
                let other = ClaudeHookInstaller(settingsURL: installer.settingsURL, legacyPort: 7343)
                #expect(try other.status().state == .notInstalled)
                #expect(try other.planUninstall().isNoOp)
            }
        }
    }
}

// MARK: - Migration from the loopback-TCP hooks

extension ClaudeHookInstallerTests {
    @Suite struct MigrationTests {
        @Test func earlierEntriesReadOutdatedAndInstallReplacesThem() throws {
            try HookFixture.withSettings(HookFixture.richWithLegacyHooks) { url, installer in
                let status = try installer.status()
                #expect(status.state == .partial)
                #expect(status.outdatedEvents == ClaudeHookInstaller.events)
                #expect(status.missingEvents == ClaudeHookInstaller.events && status.installedEvents.isEmpty)

                let change = try installer.planInstall()
                #expect(change.events == ClaudeHookInstaller.events)
                #expect(change.diff.contains("-") && change.diff.contains("http://127.0.0.1:7342/v1/claude/permission"),
                        "the diff shows the old entries going")
                #expect(change.diff.contains("+") && change.diff.contains("--unix-socket"), "and the new ones coming")
                try installer.apply(change)

                // Exactly what a fresh install on the owner's file gives.
                let migrated = try HookFixture.foundation(Data(contentsOf: url))
                let fresh = try HookFixture.withSettings(HookFixture.rich) { freshURL, freshInstaller in
                    try freshInstaller.apply(try freshInstaller.planInstall())
                    return try HookFixture.foundation(Data(contentsOf: freshURL))
                }
                #expect(ClaudeHookInstaller.deepEqual(migrated, fresh))
                let text = try String(contentsOf: url, encoding: .utf8)
                #expect(!text.contains("127.0.0.1:7342"), "no earlier entry is left")
                #expect(try installer.status().state == .installed)
                #expect(try installer.planInstall().isNoOp)
            }
        }

        @Test func uninstallRemovesEarlierEntriesToo() throws {
            try HookFixture.withSettings(HookFixture.richWithLegacyHooks) { url, installer in
                let removal = try installer.planUninstall()
                #expect(Set(removal.events) == Set(ClaudeHookInstaller.events))
                try installer.apply(removal)
                #expect(try Data(contentsOf: url) == Data(HookFixture.rich.utf8))
            }
        }

        @Test func aMixOfCurrentAndEarlierEntriesKeepsOnlyTheCurrentOne() throws {
            let probe = ClaudeHookInstaller(settingsURL: URL(filePath: "/unused"))
            let current = probe.handler(for: "Stop").printed()
            let start = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"},"#
                + HookFixture.legacyHTTP(path: "/v1/claude/event", timeout: 2) + "," + current + "]}]}}"
            try HookFixture.withSettings(start) { url, installer throws in
                #expect(try installer.status().outdatedEvents == ["Stop"])
                try installer.apply(try installer.planInstall())
                let root = try HookFixture.foundation(Data(contentsOf: url))
                let stop = HookFixture.handlers(root, "Stop")
                #expect(stop.count == 2 && stop.first?["command"] as? String == "mine")
                #expect(stop.last?["command"] as? String == ClaudeHookInstaller.eventCommand)
                #expect(try installer.status().state == .installed)
            }
        }
    }
}

// MARK: - AC 6: broken settings are left alone

extension ClaudeHookInstallerTests {
    @Suite struct MalformedTests {
        static let broken: [(String, String)] = [
            ("invalid JSON", "{\"hooks\": }"),
            ("trailing comma", "{\"a\": 1,}\n"),
            ("comment", "// mine\n{}\n"),
            ("empty file", ""),
            ("byte-order mark", "\u{FEFF}{}"),
            ("duplicate keys", "{\"hooks\": {}, \"hooks\": {}}"),
            ("top level array", "[]"),
            ("hooks not an object", "{\"hooks\": []}"),
            ("event not an array", "{\"hooks\": {\"Stop\": {}}}"),
            ("group without hooks", "{\"hooks\": {\"Stop\": [{\"matcher\": \"x\"}]}}"),
            ("group not an object", "{\"hooks\": {\"Stop\": [1]}}"),
        ]

        @Test(arguments: broken.map(\.0))
        func refusedWithNothingWritten(name: String) throws {
            let content = Self.broken.first { $0.0 == name }!.1
            try HookFixture.withSettings(content) { (url: URL, installer: ClaudeHookInstaller) throws in
                let dir = url.deletingLastPathComponent()
                #expect(throws: ClaudeHookInstallerError.self) { _ = try installer.planInstall() }
                #expect(throws: ClaudeHookInstallerError.self) { _ = try installer.planUninstall() }
                #expect(throws: ClaudeHookInstallerError.self) { _ = try installer.status() }
                for command in ["install", "uninstall"] {
                    let run = CLIRun([command, "--yes", "--settings-path", url.path(percentEncoded: false)])
                    #expect(run.code == HookInstallerCLI.ExitCode.refused.rawValue, "\(command)")
                    #expect(run.err.contains("nothing was written"), "\(run.err)")
                }
                #expect(try Data(contentsOf: url) == Data(content.utf8))
                #expect(try HookFixture.listing(dir) == ["settings.json"])
            }
        }
    }
}

// MARK: - Atomic write and concurrent edits

extension ClaudeHookInstallerTests {
    @Suite struct ConcurrencyTests {
        @Test func editBetweenStagingAndRenameAborts() throws {
            try HookFixture.withSettings(HookFixture.rich) { url, plain in
                var installer = plain
                let theirs = Data("{\"theme\": \"dark\"}\n".utf8)
                installer.beforeCommit = { try? theirs.write(to: url) }
                let change = try installer.planInstall()
                #expect(throws: ClaudeHookInstallerError.concurrentModification(change.fileURL.path(percentEncoded: false))) {
                    try installer.apply(change)
                }
                #expect(try Data(contentsOf: url) == theirs, "the other writer's bytes are kept")
                #expect(try HookFixture.listing(url.deletingLastPathComponent()) == ["settings.json"], "no backup or temp left")
            }
        }

        @Test func editBetweenPlanAndApplyAborts() throws {
            try HookFixture.withSettings(HookFixture.rich) { url, installer in
                let change = try installer.planInstall()
                let theirs = Data(HookFixture.rich.replacingOccurrences(of: "\"cleanupPeriodDays\": 30", with: "\"cleanupPeriodDays\": 31").utf8)
                try theirs.write(to: url)
                #expect(throws: ClaudeHookInstallerError.self) { try installer.apply(change) }
                #expect(try Data(contentsOf: url) == theirs)
                #expect(try HookFixture.listing(url.deletingLastPathComponent()) == ["settings.json"])
            }
        }

        @Test func fileCreatedAfterPlanningIsNotOverwritten() throws {
            try HookFixture.withSettings(nil) { url, installer in
                let change = try installer.planInstall()
                try Data("{}".utf8).write(to: url)
                #expect(throws: ClaudeHookInstallerError.self) { try installer.apply(change) }
                #expect(try Data(contentsOf: url) == Data("{}".utf8))
            }
        }
    }
}

// MARK: - The SessionStart command hook against a real listener

extension ClaudeHookInstallerTests {
    final class Received: Sendable {
        let requests = Mutex<[HookRequest]>([])
        var all: [HookRequest] { requests.withLock { $0 } }
    }

    struct ShellResult {
        var code: Int32
        var stdout: Data
    }

    /// Runs `command` on a dispatch thread, so the wait never blocks a Swift concurrency thread other suites need.
    static func runShell(_ command: String, environment: [String: String], stdin: Data) async throws -> ShellResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result { try runShellBlocking(command, environment: environment, stdin: stdin) })
            }
        }
    }

    private static func runShellBlocking(_ command: String, environment: [String: String], stdin: Data) throws -> ShellResult {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = environment
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        // A command that exits without reading its input (outside a Tether session) closes the pipe first: the
        // broken pipe is expected, and Linux Foundation's non-throwing write would trap on it.
        try? input.fileHandleForWriting.write(contentsOf: stdin)
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ShellResult(code: process.terminationStatus, stdout: data)
    }

    /// The installed commands, run as Claude Code runs them (`sh -c`, hook input on stdin, the session's
    /// environment), against a real listener on a Unix socket whose path has a space.
    @Suite(.serialized) struct CommandHookTests {
        static let sessionID = "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b"
        static let allow = Data(#"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#.utf8)

        static func withListener(answer: Data?, _ body: (HookToken, String, Received) async throws -> Void) async throws {
            let token = HookToken.random()
            let received = Received()
            let path = "/tmp/tth-\(UUID().uuidString.prefix(8).lowercased()) hooks.sock"
            let listener = HookListener(socketPath: path, token: token) { request in
                received.requests.withLock { $0.append(request) }
                return request.route == .permission ? answer : nil
            }
            try await listener.start()
            do {
                try await body(token, path, received)
            } catch {
                await listener.stop()
                throw error
            }
            await listener.stop()
        }

        static func environment(token: HookToken, socket: String) -> [String: String] {
            ["PATH": "/usr/bin:/bin", HookToken.environmentKey: token.value,
             SessionRegistry.sessionEnvironmentKey: sessionID, SessionRegistry.hookSocketEnvironmentKey: socket]
        }

        @Test func everyEventHookPostsItsInputAndPrintsNothing() async throws {
            try await Self.withListener(answer: nil) { token, path, received in
                let installer = ClaudeHookInstaller(settingsURL: URL(filePath: "/unused"))
                for (index, event) in ClaudeHookInstaller.events.enumerated() where event != "PermissionRequest" {
                    let command = try #require(installer.handler(for: event)["command"]?.stringValue)
                    #expect(!command.contains(token.value))
                    let result = try await ClaudeHookInstallerTests.runShell(
                        command, environment: Self.environment(token: token, socket: path), stdin: RecordedPayloads.sessionStart)
                    #expect(result.code == 0 && result.stdout.isEmpty, "\(event)")
                    try await waitUntil("the \(event) post") { received.all.count == index }
                    let request = try #require(received.all.last)
                    #expect(request.route == .event && request.sessionHeader == Self.sessionID)
                    #expect(request.body == RecordedPayloads.sessionStart)
                }
            }
        }

        @Test func thePermissionHookPrintsTheHostsAnswerOnly() async throws {
            try await Self.withListener(answer: Self.allow) { token, path, received in
                let env = Self.environment(token: token, socket: path)
                let decided = try await ClaudeHookInstallerTests.runShell(
                    ClaudeHookInstaller.permissionCommand, environment: env, stdin: RecordedPayloads.permissionRequest)
                #expect(decided.code == 0 && decided.stdout == Self.allow, "the decision JSON, byte for byte")
                #expect(received.all.first?.route == .permission && received.all.first?.body == RecordedPayloads.permissionRequest)

                var wrong = env
                wrong[HookToken.environmentKey] = HookToken.random().value
                let unauthorized = try await ClaudeHookInstallerTests.runShell(
                    ClaudeHookInstaller.permissionCommand, environment: wrong, stdin: RecordedPayloads.permissionRequest)
                #expect(unauthorized.code == 0 && unauthorized.stdout.isEmpty, "a 401 prints nothing: no decision")
                #expect(received.all.count == 1)
            }
            try await Self.withListener(answer: nil) { token, path, _ in
                let silent = try await ClaudeHookInstallerTests.runShell(
                    ClaudeHookInstaller.permissionCommand, environment: Self.environment(token: token, socket: path),
                    stdin: RecordedPayloads.permissionRequest)
                #expect(silent.code == 0 && silent.stdout.isEmpty, "no decision prints nothing")
            }
        }

        @Test func outsideATetherSessionNothingIsReached() async throws {
            try await Self.withListener(answer: Self.allow) { token, path, received in
                let env = Self.environment(token: token, socket: path)
                var noSession = env
                noSession[SessionRegistry.sessionEnvironmentKey] = nil
                var emptySession = env
                emptySession[SessionRegistry.sessionEnvironmentKey] = ""
                var noSocket = env
                noSocket[SessionRegistry.hookSocketEnvironmentKey] = nil
                var notASocket = env
                notASocket[SessionRegistry.hookSocketEnvironmentKey] = "/etc/hosts"
                for (label, environment) in [("no session", noSession), ("empty session", emptySession),
                                             ("no socket", noSocket), ("not a socket", notASocket)] {
                    for command in [ClaudeHookInstaller.permissionCommand, ClaudeHookInstaller.eventCommand] {
                        let result = try await ClaudeHookInstallerTests.runShell(
                            command, environment: environment, stdin: RecordedPayloads.permissionRequest)
                        #expect(result.code == 0 && result.stdout.isEmpty, "\(label)")
                    }
                }
                #expect(received.all.isEmpty, "no request reached the listener")
            }
        }

        @Test func aStoppedDaemonIsSilent() async throws {
            var stopped: (HookToken, String)?
            try await Self.withListener(answer: Self.allow) { token, path, _ in stopped = (token, path) }
            let (token, path) = try #require(stopped)
            for command in [ClaudeHookInstaller.permissionCommand, ClaudeHookInstaller.eventCommand] {
                let result = try await ClaudeHookInstallerTests.runShell(
                    command, environment: Self.environment(token: token, socket: path), stdin: RecordedPayloads.permissionRequest)
                #expect(result.code == 0 && result.stdout.isEmpty)
            }
        }
    }
}

// MARK: - The command line

struct CLIRun {
    var code: Int32
    var out: String
    var err: String

    /// The default environment points HOME at a path that does not exist, so a run never reaches the real ~/.claude.
    init(_ arguments: [String], environment: [String: String] = ["HOME": "/nonexistent-tether-test-home"],
         terminal: Bool = false, answer: String? = nil) {
        let out = Mutex("")
        let err = Mutex("")
        let io = HookInstallerCLI.IO(out: { s in out.withLock { $0 += s + "\n" } },
                                     err: { s in err.withLock { $0 += s + "\n" } },
                                     readLine: { answer }, isTerminal: terminal)
        code = HookInstallerCLI.run(arguments, environment: environment, io: io)
        self.out = out.withLock { $0 }
        self.err = err.withLock { $0 }
    }
}

extension ClaudeHookInstallerTests {
    @Suite struct CLITests {
        @Test func dryRunAndUnconfirmedRunsWriteNothing() throws {
            try HookFixture.withSettings(HookFixture.rich) { url, _ in
                let path = url.path(percentEncoded: false)
                let dry = CLIRun(["install", "--dry-run", "--settings-path", path])
                #expect(dry.code == 0 && dry.out.contains("+++ ") && dry.out.contains("/v1/claude/permission"))
                let piped = CLIRun(["install", "--settings-path", path])
                #expect(piped.code == HookInstallerCLI.ExitCode.notConfirmed.rawValue && piped.err.contains("--yes"))
                let declined = CLIRun(["install", "--settings-path", path], terminal: true, answer: "n")
                #expect(declined.code == HookInstallerCLI.ExitCode.notConfirmed.rawValue)
                let json = CLIRun(["install", "--dry-run", "--json", "--settings-path", path])
                let object = try #require(try HookFixture.foundation(Data(json.out.utf8)) as? NSDictionary)
                #expect(object["written"] as? Bool == false && (object["diff"] as? String)?.isEmpty == false)
                let hash = try #require(object["original_sha256"] as? String)
                #expect(hash.count == 64)
                // The owner reviewed this file; it changes before he confirms, so the confirmed write is refused.
                let edited = Data(HookFixture.rich.replacingOccurrences(of: "\"legacy@old\": false", with: "\"legacy@old\": true").utf8)
                try edited.write(to: url)
                let stale = CLIRun(["install", "--yes", "--if-sha256", hash, "--settings-path", path])
                #expect(stale.code == HookInstallerCLI.ExitCode.concurrentModification.rawValue)
                #expect(try Data(contentsOf: url) == edited)
                try Data(HookFixture.rich.utf8).write(to: url)
                #expect(try Data(contentsOf: url) == Data(HookFixture.rich.utf8))
                #expect(try HookFixture.listing(url.deletingLastPathComponent()) == ["settings.json"])
            }
        }

        @Test func confirmedInstallStatusAndUninstall() throws {
            try HookFixture.withSettings(HookFixture.rich) { url, _ in
                let path = url.path(percentEncoded: false)
                let shown = CLIRun(["install", "--dry-run", "--json", "--settings-path", path])
                let hash = try #require((try HookFixture.foundation(Data(shown.out.utf8)) as? NSDictionary)?["original_sha256"] as? String)
                let accepted = CLIRun(["install", "--yes", "--if-sha256", hash, "--settings-path", path])
                #expect(accepted.code == 0 && accepted.out.contains("backup: "), "the reviewed file is written")
                let status = CLIRun(["status", "--json", "--settings-path", path])
                let object = try #require(try HookFixture.foundation(Data(status.out.utf8)) as? NSDictionary)
                #expect(object["state"] as? String == "installed")
                let again = CLIRun(["install", "--yes", "--settings-path", path])
                #expect(again.code == 0 && again.out.contains("already installed"))
                let removed = CLIRun(["uninstall", "--settings-path", path], terminal: true, answer: "y")
                #expect(removed.code == 0 && removed.err.contains("[y/N]") && removed.out.contains("backup: "))
                #expect(try Data(contentsOf: url) == Data(HookFixture.rich.utf8))
                #expect(CLIRun(["status", "--settings-path", path]).out.contains("not installed"))
            }
        }

        @Test func settingsPathPrecedence() throws {
            let dir = try HookFixture.directory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let base = dir.path(percentEncoded: false)
            let env = ["HOME": base + "/home", "CLAUDE_CONFIG_DIR": base + "/config"]
            #expect(HookInstallerCLI.resolveSettingsURL(explicit: base + "/x.json", environment: env).path(percentEncoded: false)
                    == base + "/x.json")
            #expect(HookInstallerCLI.resolveSettingsURL(explicit: "~/y.json", environment: env).path(percentEncoded: false)
                    == base + "/home/y.json")
            #expect(HookInstallerCLI.resolveSettingsURL(explicit: nil, environment: env).path(percentEncoded: false)
                    == base + "/config/settings.json")
            #expect(HookInstallerCLI.resolveSettingsURL(explicit: nil, environment: ["HOME": base + "/home"])
                .path(percentEncoded: false) == base + "/home/.claude/settings.json")

            let viaEnv = CLIRun(["install", "--yes"], environment: ["CLAUDE_CONFIG_DIR": base + "/config"])
            #expect(viaEnv.code == 0)
            #expect(FileManager.default.fileExists(atPath: base + "/config/settings.json"))
        }

        @Test func usageErrors() {
            for args in [[], ["frobnicate"], ["install", "--dry-run", "--yes"], ["status", "--yes"], ["install", "--port", "x"],
                         ["install", "--settings-path"], ["install", "--if-sha256", "abc"]] {
                #expect(CLIRun(args).code == HookInstallerCLI.ExitCode.usage.rawValue, "\(args)")
            }
        }
    }
}
