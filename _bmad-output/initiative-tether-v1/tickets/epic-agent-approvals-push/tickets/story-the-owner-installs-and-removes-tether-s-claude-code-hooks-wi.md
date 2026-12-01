---
id: 2
type: story
title: "The owner installs and removes Tether's Claude Code hooks without touching his other settings"
parent: epic-agent-approvals-push
covers: [R2]
after: [1]
refined: true
hitl: true
risk: high
---

# The owner installs and removes Tether's Claude Code hooks without touching his other settings

## Description

Mac Settings → Agents shows whether the Claude Code hooks are installed, shows the diff before writing, and installs or removes exactly Tether's entries in ~/.claude/settings.json with a backup; a person confirms the install on his real settings file.

Connects real Claude Code sessions to story 1's listener under AD-18. A person confirms the install against his real `~/.claude/settings.json`, which already holds OMC and superpowers hooks and a statusLine.

## Requirements

1. **Agents settings shows the state** (R2)
   **Given** Mac Settings → Agents
   **When** the owner opens it
   **Then** the Claude Code row shows whether Tether's hooks are installed; when they are not it reads "Claude Code: approvals off. Install hook."

2. **Install shows the diff and asks** (R2)
   **Given** hooks not installed
   **When** the owner clicks Install
   **Then** the app shows the exact diff of `~/.claude/settings.json` and writes nothing until he confirms.

3. **Install merges, never overwrites** (R2)
   **Given** a settings file with other hooks and a statusLine
   **When** the install runs
   **Then** it writes `settings.json.tether-backup-<ts>` first, parses the file as JSON, appends Tether's `PermissionRequest` http hook exactly as AD-10 shapes it (timeout 600, bearer and `X-Tether-Session` headers, `allowedEnvVars`, no `onFailure: "block"`) and the event hooks of story 1, and writes the file atomically
   **And** every other hook and the statusLine are byte-for-byte unchanged in meaning.

4. **Install is idempotent** (R2)
   **Given** hooks already installed
   **When** Install runs again
   **Then** no entry is added twice: an entry whose URL starts with `http://127.0.0.1:7342/v1/` counts as present.

5. **Uninstall removes exactly Tether's entries** (R2)
   **Given** hooks installed
   **When** the owner clicks Remove
   **Then** only entries with that URL prefix are removed, and the result equals the backup apart from them.

6. **Broken settings are left alone** (R2)
   **Given** a `settings.json` that is not valid JSON
   **When** Install or Remove runs
   **Then** the file is not touched and the row shows a plain error with a Details disclosure.

7. **Real sessions report their state** (R2)
   **Given** hooks installed on the owner's Mac
   **When** he runs Claude Code in a Tether session and gives it a task
   **Then** the session's agent state changes on the host as story 1 defines.

## Boundaries

- Out: `~/.codex/*` and the statusLine chain wrapper (later, same contract).
- Must not change: any key of the owner's settings file other than Tether's own hook entries.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-agent-approvals-push/epic-agent-approvals-push.md, section Requirements (R2)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-10, AD-18)
- contract — docs/contracts/hook-api-v1.md (written by story 1)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#mac
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#empty-and-error-states

## Notes

- Verify: `swift test --package-path Packages/TetherHost` (installer on fixture settings files: existing OMC and superpowers hooks and statusLine kept, idempotent re-install, exact uninstall, backup written, malformed JSON refused); `xcodegen generate`, then `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`.
- hitl: the owner reviews the diff and confirms the install on his real settings file, then runs one Claude Code session to see its state change.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Handoff: epic-multi-agent-cockpit story 1 waits on this story's edits of the TetherMac Settings window.
- Risk high: a bad write breaks the owner's whole Claude Code setup. Extra check: compare the post-uninstall file with the backup using `jq -S` and expect no difference.
- E03 story 1 (2026-12-01, hook-api-v1.md §1): the Claude Code docs say SessionStart supports only command and mcp_tool hooks, not http; install SessionStart as a command hook that POSTs its stdin to /v1/claude/event with the same Authorization and X-Tether-Session headers (or omit it). Never set onFailure (it denies on PermissionRequest).
