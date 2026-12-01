---
title: "The owner installs and removes Tether's Claude Code hooks without touching his other settings"
type: feature
ticket: '2'
created: '2026-12-01'
status: blocked
baseline_revision: 'e4de32d859d90e87f2a51911713ec749736e5eba'
route: full
route_source: auto
risk: high
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-agent-approvals-push/tickets/story-the-owner-installs-and-removes-tether-s-claude-code-hooks-wi.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md'
  - '{project-root}/docs/contracts/hook-api-v1.md'
warnings: [oversized]
deferred:
  - summary: >-
      The Mac Settings → Agents row, the diff sheet and the error row with Details (story AC1, AC2 UI, AC6 UI) are not built.
    evidence: |-
      TetherMac cannot be compiled until the owner trusts SwiftTerm's build-tool plugin in Xcode; no uncompiled SwiftUI was
      written. The row must call `tether-hooks status --json`, `install --dry-run --json`, then
      `install --yes --if-sha256 <original_sha256> --json` (hook-api-v1.md §5); TetherMac may not link TetherHost.
    location: >-
      Apps/TetherMac (Settings → Agents)
    severity: medium
  - summary: >-
      tetherd has no `hooks` subcommand yet; only the `tether-hooks` executable of the TetherHost package exists.
    evidence: |-
      Apps/tetherd/main.swift was left alone because it builds only through xcodebuild; wire it with E01 story 1.6.
    location: >-
      Apps/tetherd/main.swift
    severity: low
  - summary: >-
      In a Claude Code session Tether did not launch, or with tetherd stopped, the http event hooks still fire and fail as non-blocking errors.
    evidence: |-
      AD-10 consequence (hook-api-v1.md §1): http hooks cannot be skipped on an empty env var. Whether Claude Code shows
      those errors outside verbose mode is to be observed in the hitl session.
    location: >-
      docs/contracts/hook-api-v1.md §5
    severity: low (unverified)
blocked_at: "2026-12-01"
blocked_reason: "Mac Settings > Agents row (AC1, AC2 sheet, AC6 error row) waits on the TetherMac xcodebuild (SwiftTerm plugin trust); AC7 waits on E01 story 1.6 (tetherd does not start the hook listener on 7342 yet) and the hitl install. Installer and tether-hooks CLI built and tested."
---

<intent-contract>

## Intent

**Problem:** Story 1's listener receives nothing until Tether's hooks are in `~/.claude/settings.json`, and that file already holds the owner's OMC, superpowers and RTK hooks, a statusLine and permissions; a bad write breaks his whole Claude Code setup (AD-18).

**Approach:** A merge-only, idempotent, reversible `ClaudeHookInstaller` in TetherHost (order-preserving JSON, backup, verified atomic write) plus a `tether-hooks` CLI (`status|install|uninstall`, `--settings-path`, `--dry-run`, `--yes`, `--json`) that the Mac app and `tetherd` will call. The Mac Settings → Agents row waits on the TetherMac build (plugin trust).

## Boundaries & Constraints

**Always:**
- AD-18: back up to `settings.json.tether-backup-<ts>` before any write; parse as JSON, never text substitution; write atomically (temp file in the same directory + `rename`), keeping the file mode; a symlinked file is written through to its target.
- AD-10 / hook-api-v1 §5: `PermissionRequest` http hook exactly as AD-10 (timeout 600, bearer + `X-Tether-Session` headers from `$TETHER_HOOK_TOKEN` / `$TETHER_SESSION_ID`, `allowedEnvVars`), never `onFailure`. Event hooks `UserPromptSubmit`, `PostToolUse`, `Notification`, `Stop`, `SubagentStop`, `SessionEnd` are http to `/v1/claude/event` with `timeout: 2`. `SessionStart` is a `command` hook (docs: SessionStart supports only command/mcp_tool) that POSTs stdin with `/usr/bin/curl`, prints nothing, always exits 0, skips when `$TETHER_SESSION_ID` is empty, and reads the token from the environment (`--variable %TETHER_HOOK_TOKEN --expand-header`) so it is never in argv.
- A Tether entry is an http handler whose `url` starts with `http://127.0.0.1:<port>/v1/`, or a command handler whose `command` contains that prefix. Install appends one matcher-less group per event lacking one; uninstall removes Tether handlers anywhere and drops only the groups / event arrays / `hooks` object it emptied.
- Before writing: re-parse the output with `JSONSerialization`, check it equals the input plus exactly Tether's entries (bool-aware comparison); otherwise refuse. Re-read the file just before `rename`; if it changed since the read, abort with nothing written.
- The library takes the settings path as a required argument. Tests and manual runs use temp directories only; the real `~/.claude/settings.json` is never read or written by this build.

**Never:** edit `Apps/tetherd/main.swift` or TetherMac code (cannot compile; tetherd dispatch → E01 story 1.6, Settings → Agents row → follow-up once xcodebuild runs); `~/.codex/*` or the statusLine wrapper (later, same contract); the approval round-trip (story 3.3); the name `tether-hook` (spine reserves it for Codex).

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|---|---|---|---|
| Missing file | no settings.json | install creates it (and its folder) with only `hooks`; no backup | — |
| Empty / rich file | `{}` or OMC+superpowers+RTK hooks, statusLine, permissions, env | backup, Tether groups appended, everything else identical | — |
| Re-install | all 7 present | no write, no backup, "already installed" | — |
| Partial | some events present | only missing events added; status `partial` | — |
| Uninstall | installed | result equals pre-install file (strict and `jq -S`) | — |
| Uninstall, not installed | no Tether entries | no write, no backup | — |
| Malformed | invalid JSON, 0-byte file, non-object root, `hooks` not object, event not array, group without `hooks` array, duplicate keys | file untouched, no backup | error with line/column, exit 2 |
| Concurrent edit | file changes between read and commit | nothing written by us; other writer's bytes kept | `concurrentModification`, exit 3 |

</intent-contract>

## Code Map

- `Packages/TetherHost/Sources/TetherHost/Agent/HookListener.swift` -- reuse `eventPath`, `permissionPath`, `sessionHeader`, `loopbackHost`.
- `Packages/TetherHost/Sources/TetherHost/Agent/HookToken.swift` -- reuse `environmentKey`.
- `Packages/TetherHost/Sources/TetherHost/Session/SessionRegistry.swift` -- add `sessionEnvironmentKey` constant, use it in `create`.
- `Packages/TetherHost/Sources/TetherHost/Storage/HostSettings.swift` -- `defaultHookPort`.
- `Packages/TetherHost/Package.swift` -- add `.executableTarget("tether-hooks")` + product, `strictSettings`.
- `Scripts/check-boundaries.sh` -- skips deps check for non-regular targets; settings must still pass.
- `Packages/TetherHost/Tests/TetherHostTests/AgentTestSupport.swift` -- `RecordedPayloads.sessionStart`, `HookListener(port: 0, ...)` pattern for the live SessionStart test.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherHost/Sources/TetherHost/Agent/SettingsJSON.swift` -- order-preserving JSON value (raw number lexemes), strict parser (line/column errors, duplicate-key refusal), printer in Claude Code's 2-space style -- minimal, reviewable diff.
- [x] `Packages/TetherHost/Sources/TetherHost/Agent/ClaudeHookInstaller.swift` -- desired entries, status, plan (install/uninstall → new text + unified diff), verified atomic commit with backup and concurrency check -- AD-18.
- [x] `Packages/TetherHost/Sources/tether-hooks/main.swift` -- CLI; path from `--settings-path`, else `$CLAUDE_CONFIG_DIR/settings.json`, else `~/.claude/settings.json`; install/uninstall print the diff and write only with `--yes` or a `y` on a TTY.
- [x] `Packages/TetherHost/Package.swift`, `SessionRegistry.swift` -- target, constant.
- [x] `Packages/TetherHost/Tests/TetherHostTests/ClaudeHookInstallerTests.swift` -- the matrix above, rich fixture, §5 shapes, no token/`onFailure` written, live SessionStart command against a real listener (listener up and down), CLI dry-run via built binary in a temp dir; a guard fails any test path under the real `~/.claude`.
- [x] `docs/contracts/hook-api-v1.md` §5 -- installed entries, identification rule, event timeouts, CLI.

**Acceptance Criteria:**
- Given a rich settings fixture, when `tether-hooks install --yes --settings-path <tmp>` runs, then a backup equal to the original exists, the 8 Tether groups are added (one per event), and `jq -S` of the file minus Tether entries equals `jq -S` of the backup.
- Given hooks installed, when install runs again, then the file bytes are unchanged and no new backup appears.
- Given hooks installed, when `uninstall --yes` runs, then `jq -S` of the result equals `jq -S` of the pre-install file.
- Given malformed settings, when install or uninstall runs, then the file bytes and directory listing are unchanged and the exit code is 2 with a plain message.
- Given `install` without `--yes` on a non-TTY, then the diff is printed and nothing is written.
- Mac Settings → Agents row, diff sheet, error row (story AC1, AC2, AC6 UI): pending the TetherMac build.
- hitl (AC7 and the real install): the owner runs `swift run --package-path Packages/TetherHost tether-hooks install --settings-path ~/.claude/settings.json`, reviews the diff, answers `y`, then runs one Claude Code session in Tether and sees its agent state change.

## Implementation Notes

- Deviation (caller): implemented inline, no subagents, quick review done inline; route stays `full` by size.
- Branch is `feat/e01-host-daemon` (E01) while this is E03: the caller put E03 work on it (story 3.1 landed there).
- 8 events, not 7: `PermissionRequest`, `SessionStart` and the six event hooks.
- Added `ClaudeHookInstaller.swift`, `SettingsJSON.swift`, `UnifiedDiff.swift`, `HookInstallerCLI.swift` (TetherHost/Agent),
  `Sources/tether-hooks/main.swift` + executable product, `SessionRegistry.sessionEnvironmentKey`; §5 of hook-api-v1.md rewritten.
- curl 8.14.1 on this Mac supports `--variable %NAME` / `--expand-header`; the live test proves the bearer reaches the listener.
- Surprise: blocking `Process` waits on the Swift concurrency pool made unrelated timing tests flaky (2 of 3 runs); the shell
  helper now waits on a dispatch thread, and the full suite passed 7 runs in a row afterwards. Baseline passed 3/3.
- Uninstall drops an empty `hooks` object or event array that existed before install (no effect in Claude Code); documented.
- The real `~/.claude/settings.json` was never written: tests use temp dirs and a guard; it still holds no Tether entry.
- Ticket note refused by `tickets.py note` (the ticket already has a plan); the owner command lives here and in the report.

## Plan Change Log

## Review Triage Log

### 2026-12-01 — Review pass
- verdicts: 5 findings — high 0, medium 1, low 1, false 2, maybe-false 1
- findings:
  - `[medium]` `[patch]` The UI flow `--dry-run` then `--yes` re-plans, so the confirmed write could differ from the diff the owner saw (AC2) — added `original_sha256` to the dry-run JSON and `--if-sha256` (exit 3 on mismatch), tested both ways.
  - `[low]` `[patch]` `CLIRun` defaulted to an empty environment, so a future CLI test without `--settings-path` would resolve to the real `~/.claude` — default HOME now points at a nonexistent path.
  - `[false]` `[reject]` Temp file mode subject to umask — `writeExclusive` calls `fchmod(mode)` after `open`, test checks 0644 kept.
  - `[false]` `[reject]` A failed write leaves a stray backup — every failure path after the backup unlinks it; concurrency tests assert the directory holds only `settings.json`.
  - `[maybe-false]` `[defer]` Non-Tether Claude sessions get non-blocking hook errors from the http event hooks — inherent to AD-10; settle by observing the hitl session (deferred, low unverified).

## Design Notes

Order-preserving JSON rather than `JSONSerialization`: the latter reorders keys, so the owner's diff (AC2, hitl) would be the whole file. `JSONSerialization` is kept as the independent check before the write.

SessionStart command (one line in the file):
```sh
[ -n "$TETHER_SESSION_ID" ] || exit 0; /usr/bin/curl -s -o /dev/null -m 2 -X POST --variable %TETHER_HOOK_TOKEN --variable %TETHER_SESSION_ID --expand-header 'Authorization: Bearer {{TETHER_HOOK_TOKEN}}' --expand-header 'X-Tether-Session: {{TETHER_SESSION_ID}}' -H 'Content-Type: application/json' --data-binary @- http://127.0.0.1:7342/v1/claude/event; exit 0
```
Event hook timeout 2 s (not 600): UserPromptSubmit defaults to 30 s and SessionEnd's per-hook timeout raises the exit budget (docs § SessionEnd), so a wedged daemon must not stall every prompt or exit. Sources: https://code.claude.com/docs/en/hooks (hook structure, http fields, SessionStart types, SessionEnd budget, env inheritance; read 2026-12-01) and https://code.claude.com/docs/en/settings (user file location, `CLAUDE_CONFIG_DIR`, hooks reloaded on edit).

## Verification

Owner's real install (hitl, from the repo root): `swift run --package-path Packages/TetherHost tether-hooks install --settings-path ~/.claude/settings.json`, then `y`.

**Commands:**
- `swift test --package-path Packages/TetherHost` -- all pass
- `swift test --package-path Packages/TetherCore`, `Packages/TetherClient`, `Packages/TetherUI` -- all pass
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh && Scripts/tests/run-gate-tests.sh` -- OK
- `git status --porcelain` -- only intended files; no backups/temp files left in the repo

## Auto Run Result

Status: blocked
Blocking condition: Mac Settings → Agents row (AC1, AC2 sheet, AC6 error row) waits on the TetherMac xcodebuild (SwiftTerm plugin trust); AC7 waits on E01 story 1.6 (tetherd does not start the hook listener yet) and the hitl install.

- Summary: merge-only, idempotent, reversible installer for Tether's 8 Claude Code hook entries (AD-18), order-preserving
  JSON so the diff shows only Tether's lines, backup + independent JSONSerialization check + staged atomic rename with
  concurrent-edit abort, and the `tether-hooks status|install|uninstall` CLI the Mac app and tetherd will call.
- Files: `Packages/TetherHost/Sources/TetherHost/Agent/{ClaudeHookInstaller,SettingsJSON,UnifiedDiff,HookInstallerCLI}.swift`
  (installer, JSON, diff, CLI), `Packages/TetherHost/Sources/tether-hooks/main.swift` (executable), `Package.swift`
  (product), `SessionRegistry.swift` (env key constant), `Tests/TetherHostTests/ClaudeHookInstallerTests.swift`
  (24 tests, 11 malformed cases), `docs/contracts/hook-api-v1.md` §5.
- Review: 2 patches (1 medium, 1 low), 1 deferred (maybe-false), 2 rejected as false (see triage log).
- Follow-up review: false (one medium patched, no high).
- Verification: `swift test` TetherHost 116/116 (7 consecutive green runs), TetherCore, TetherClient, TetherUI green;
  check-boundaries, check-licenses, check-telemetry OK; gate self-test 16/16; CLI smoke run on a scratch copy; no temp
  dirs left; real `~/.claude/settings.json` unchanged (no Tether entry, no backup).
- AC status: AC3, AC4, AC5 and AC6 "file untouched" pass at package level; AC1, AC2 (UI), AC6 (UI) blocked on the
  TetherMac build; AC7 waits on E01 story 1.6 and the hitl.
- Real-file check: a scratch copy of the owner's `~/.claude/settings.json` parsed, its dry-run diff had 0 removed and
  128 added lines, and install → uninstall gave back identical bytes (copy deleted; the real file was only read).
- Owner: install only once tetherd serves 127.0.0.1:7342; undo with
  `swift run --package-path Packages/TetherHost tether-hooks uninstall --settings-path ~/.claude/settings.json`.
- Residual risks: the 3 deferred items; a writer racing the final read-to-rename window (microseconds) is not detected.
