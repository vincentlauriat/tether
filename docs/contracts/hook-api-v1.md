# Hook API v1 — the loopback listener Claude Code posts to

Status: canonical (spine contract index, "Hook API", owner E03 story 1).
Governing decisions: arch spine AD-10, AD-13, AD-19; spine open question Q-3 (settled below).
Implemented by `Packages/TetherHost/Sources/TetherHost/Agent/` (`HookListener`, `HookToken`, `ClaudeAdapter`,
`AgentBridge`). Event kinds and the agent state table are in `docs/contracts/agent-events-v1.md`.

When this document and the code disagree, that is a bug in one of them.

## 1. Q-3: what Claude Code does with our answers

Source: Claude Code hooks reference, https://code.claude.com/docs/en/hooks (read 2026-12-01, from the page's
Markdown at https://code.claude.com/docs/en/hooks.md). Quotes are verbatim.

| Question | The docs say | What it means for Tether |
|---|---|---|
| 2xx with an empty body | "**2xx with an empty body**: success, equivalent to exit code 0 with no output" (§ HTTP response handling); and "Exit code 0 with no output means the hook has no decision to report, so the tool call continues through the normal permission flow. The hook can deny the call, but staying silent doesn't approve it." (§ How a hook resolves) | "No decision": on `PermissionRequest` the local prompt shows. **Agrees with AD-10.** |
| Timeout | "Claude Code cancels a `command`, `http`, or `mcp_tool` hook that reaches its `timeout`, discarding the hook's output, so on most events a timed-out hook renders no decision." (§ Timeouts) | A request the host never answers in time is "no decision" as well; the default http timeout is 600 s ("Defaults: 600 for `command`, `http`, and `mcp_tool`", § Common fields). Story 3 still answers at `timeout − 30 s` (AD-10). |
| Non-2xx status | "**Non-2xx status**: non-blocking error" and "After a non-blocking error, the action goes ahead unless the hook is one whose failure blocks the action." (§ HTTP response handling) | A 401 (wrong token) is a non-blocking error: the local prompt shows. |
| Connection failure | "**Connection failure**: non-blocking error" (§ HTTP response handling) | `tetherd` down means the local prompt (fail-safe). |
| Other 2xx bodies | "**2xx with any other body, such as plain text**: non-blocking error, handled the same as a non-2xx status." | Every non-401 answer has a truly empty body (`Content-Length: 0`). |
| `onFailure: "block"` | "With `"block"` set, a failure does what exit code 2 does on that event, except on `PermissionRequest`, where it denies the request." (§ Block the action when a hook fails) | Tether's hooks never set `onFailure` (AD-10): a dead daemon must never deny. |
| Header variables | "References to unlisted variables are replaced with empty strings. Required for any env var interpolation to work" (§ HTTP hook fields, `allowedEnvVars`) | An empty `X-Tether-Session` (a Claude session Tether did not launch) is treated as missing. |
| `-p` runs | "In a `-p` run outside `dontAsk` mode with neither a `--permission-prompt-tool` nor a `canUseTool` callback, nobody can answer a prompt. A call that would prompt you is denied there unless something approves it" (§ PermissionRequest) | Caveat, not a conflict: in a non-interactive run, "no decision" ends as a deny, exactly as without Tether. |

**Verdict:** the docs agree with AD-10 — empty 2xx is "no decision" and the local prompt shows; a timeout, a non-2xx
answer and a connection failure all let the normal flow go ahead. No `Source conflict`. Story 3 adds the live check
on a real Claude Code session (with the daemon stopped, the local prompt still shows).

**One discrepancy with the spine (not the Q-3 stop condition):** "SessionStart runs on every session, so keep these
hooks fast. Only `type: "command"` and `type: "mcp_tool"` hooks are supported." (§ SessionStart). AD-10 lists
`SessionStart` among the http event hooks. The listener still accepts a `SessionStart` payload on
`/v1/claude/event`; the installer (E03 story 2) must forward it with a `command` hook that posts the same body, or
leave it out. The other event hooks in AD-10 accept `http`.

## 2. Endpoint

- HTTP/1.1 on `127.0.0.1:<hook_port>` (`host.json`, default 7342), served with swift-nio (`NIOHTTP1`). The listener
  binds `127.0.0.1` only; any other bind address is refused at construction (`HookListenerError.nonLoopbackBind`),
  so the port is not reachable from another interface.
- Content-Length and chunked bodies are both read; `Expect: 100-continue` gets an interim `100 Continue`;
  keep-alive connections are served request after request.
- Bodies over 8 MiB are drained and dropped (answered 200, empty).
- Unparseable HTTP framing closes the connection without an answer (a connection failure for Claude Code, hence a
  non-blocking error). No 400 is ever sent.

## 3. Authentication

- Every request needs `Authorization: Bearer <hook token>` (exactly, scheme case included). Otherwise the answer is
  **401** with an empty body and nothing is recorded.
- The hook token is 256 random bits, created once and stored only in the Keychain: a generic password, service
  `fr.lauriat.tether.hook`, account `hook`, accessible after first unlock, this device only (AD-13, INV-8).
- It reaches Claude Code through the environment of each session the host launches: `TETHER_HOOK_TOKEN` (64
  lowercase hex digits) beside `TETHER_SESSION_ID` (the session's UUIDv7). A registry without a token removes any
  inherited `TETHER_HOOK_TOKEN`.
- The token is compared in constant time and is never logged (its `description` is redacted).

## 4. Routes

| Route | Body | Answer |
|---|---|---|
| `POST /v1/claude/event` | The Claude Code hook input JSON (any event) | 200, empty, after the event is folded |
| `POST /v1/claude/permission` | The `PermissionRequest` hook input JSON | 200, empty, at once (**no decision**) unless the `ApprovalBroker` parks it (§6); then 200 with the decision JSON, or empty on expiry |

Headers read: `Authorization`, `X-Tether-Session` (the Tether session id). Every other outcome — bad JSON, a body
that is not an object, no `hook_event_name`, an unknown route, a method other than `POST`, an unknown, empty or
exited session — is **200 with an empty body**. Nothing answers 4xx/5xx besides the 401.

A request for a live hosted session is folded into that session's agent state and logged as an `Event`
(`agent-events-v1.md`). Any other authenticated request is recorded as "observed, not hosted" and changes nothing
hosted.

## 5. Hook configuration (installed by E03 story 2)

Installed by `ClaudeHookInstaller` (`Packages/TetherHost/Sources/TetherHost/Agent/ClaudeHookInstaller.swift`)
through the `tether-hooks` command (AD-18). None of the entries sets `onFailure` (AD-10).

`PermissionRequest`, exactly as AD-10:

```json
{"type":"http","url":"http://127.0.0.1:7342/v1/claude/permission","timeout":600,
 "headers":{"Authorization":"Bearer $TETHER_HOOK_TOKEN","X-Tether-Session":"$TETHER_SESSION_ID"},
 "allowedEnvVars":["TETHER_HOOK_TOKEN","TETHER_SESSION_ID"]}
```

`UserPromptSubmit`, `PostToolUse`, `Notification`, `Stop`, `SubagentStop`, `SessionEnd`: the same shape with
`/v1/claude/event` and `"timeout":2`. The listener answers at once. A short timeout keeps a wedged daemon from
stalling every prompt (`UserPromptSubmit` defaults to 30 s) or every exit (a per-hook timeout raises the
`SessionEnd` budget, which is 1.5 s by default; hooks reference § SessionEnd).

`SessionStart` takes only `command` and `mcp_tool` hooks (§1), so it gets a command hook. Claude Code runs it in a
shell with the session's environment and passes the hook input on stdin:

```sh
[ -n "$TETHER_SESSION_ID" ] || exit 0; /usr/bin/curl -s -o /dev/null -m 2 -X POST --variable %TETHER_HOOK_TOKEN --variable %TETHER_SESSION_ID --expand-header 'Authorization: Bearer {{TETHER_HOOK_TOKEN}}' --expand-header 'X-Tether-Session: {{TETHER_SESSION_ID}}' -H 'Content-Type: application/json' --data-binary @- http://127.0.0.1:7342/v1/claude/event >/dev/null 2>&1; exit 0
```

It has `"timeout":5`. It prints nothing, because SessionStart stdout is added to Claude's context. It always exits
0, so a stopped daemon is silent. It does nothing outside a Tether session. It reads the token from the
environment through curl's `--variable %NAME` (curl ≥ 8.3), so the token never appears in argv.

**What counts as a Tether entry:** a hook handler whose `url` starts with `http://127.0.0.1:<hook_port>/v1/`, or
whose `command` contains that prefix. Install appends one matcher-less group `{"hooks":[<entry>]}` to each event
that has no Tether entry yet, and never edits the owner's groups. Uninstall removes every Tether handler wherever
it is, and drops only the groups, event arrays and `hooks` object that the removal emptied. An empty `hooks` object
or event array the owner had before install does not come back, because it has no effect in Claude Code.

**Safety:**
- The file is parsed as strict JSON, with object key order and number lexemes kept. A file that is not JSON, or
  not shaped like settings (`hooks` not an object, an event not an array, a group without a `hooks` array,
  duplicate keys), is refused and nothing is written.
- Before any write, the file is copied to `settings.json.tether-backup-<yyyyMMddTHHmmss.SSSZ>` (mode 0600)
  beside it.
- The new bytes go through an independent `JSONSerialization` check: the file minus Tether's entries must equal
  the original, and the entries must equal the shapes above. Otherwise nothing is written.
- The new bytes are staged in a temp file in the same folder and renamed over the file, keeping its mode. A
  symlinked file is written through to its target.
- When the file changed after it was read, the write is abandoned and its backup removed.

**Command** (`tether-hooks`, built with `swift build --package-path Packages/TetherHost`; the same command line is
`tetherd hooks …` inside Tether.app, which the Mac app runs because it may not link TetherHost):

```
tether-hooks status    [--settings-path P] [--port N] [--json]
tether-hooks install   [--settings-path P] [--port N] [--json] [--dry-run | --yes [--if-sha256 H]]
tether-hooks uninstall [--settings-path P] [--port N] [--json] [--dry-run | --yes [--if-sha256 H]]
```

- The file is `--settings-path`, else `$CLAUDE_CONFIG_DIR/settings.json`, else `~/.claude/settings.json`.
- `install` and `uninstall` print the unified diff and write only after `--yes`, or after a `y` typed on a
  terminal.
- A caller that shows the diff (the Mac Settings → Agents sheet) runs `--dry-run --json` and then passes the
  `original_sha256` it got back with `--yes --if-sha256`. The write then happens only on the file the owner
  reviewed; if the file changed in between, the command exits 3.
- Exit codes: 0 done or nothing to do; 1 not confirmed, so nothing was written; 2 the settings were refused;
  3 the file changed while it was being edited; 4 I/O error; 64 usage.
- `--json` prints one object: `state`, `installed` and `missing` for status, or `diff`, `events`, `written`,
  `original_sha256` (dry run) and `backup_path` for an edit, or `error` and `message` on failure.

**Mac Settings → Agents** (story 2): the Claude Code row runs `Tether.app/Contents/MacOS/tetherd hooks status --json`
and shows "Claude Code: approvals off. Install hook.", "approvals partly set up" (with the missing events) or
"approvals on.". Install and Remove run `install|uninstall --dry-run --json`, show the returned `diff` verbatim in a
sheet, and write only on the sheet's confirm button with `--yes --if-sha256 <original_sha256> --json`. Exit 3 reads
"Claude Code's settings changed after you reviewed them. Nothing was written."; a refused file reads "Claude Code:
settings can't be read." with the installer's `message` under Details. The app passes `--settings-path` and `--port`
only when launched with `-TetherHookSettingsPath` / `-TetherHookPort` (the e2e's temp file); hosted by XCTest it runs
no installer at all. `Scripts/e2e-mac-hooks.sh` drives install, a changed-after-review refusal, remove and a
malformed file through the app on a temp copy of `Scripts/fixtures/claude-settings/settings.json`.

## 6. Approvals (E03 story 3)

Implemented by `ApprovalBroker` (`Packages/TetherHost/Sources/TetherHost/Agent/ApprovalBroker.swift`, an actor,
AD-14). A `PermissionRequest` for a live hosted session is first folded into agent state (`permission_requested`,
so the session shows `waiting_for_approval` either way; an `approve` or `deny` answer moves it back to `working`
when no other Approval of the session is pending, `agent-events-v1.md` §3), then:

**No decision at once** (200, empty; the local prompt shows) when any of these holds (AD-10):
- the session header is missing, empty, unknown or names an exited session (§4);
- the session is in local-only mode (`ApprovalBroker.setMode(.localOnly, for:)`; every session Tether launched is
  opted in by default; the Mac surface that sets it is not built yet);
- the session's Mac window is focused (`host.session_focus`, `docs/protocol/tsp-v1.md` §6). The Mac app sends it when
  a terminal window becomes or stops being key, and again after each `Welcome`; the host forgets every focus when the
  Mac's last socket connection closes, so a quit or crash never leaves a session local-only;
- no remote device has a live TSP connection and no paired device is reachable by push
  (`PushService.reachableDeviceIDs()`: key ready, token valid). The Mac's own Unix-socket client does not count;
- the tool is `AskUserQuestion` or `ExitPlanMode`: Claude Code needs `updatedInput` with `allow` for them ("allow
  with updatedInput"), which a plain Approve cannot give;
- the encoded `ApprovalRequest` would exceed 512 KiB: the card must show the whole request (INV-7), and control
  frames stop at 1 MiB.

**Otherwise** the broker raises an Approval: a UUIDv7 `request_id`, a 16-byte random `nonce`,
`expires_at = created_at + (timeout − 30 s)` with the installed `timeout` of 600 s, the host-supplied session name,
cwd and agent kind. It sends `ApprovalRequest` to every client past `Hello` and an approval alert with the
`request_id` (`push-payload.md` §2), logs `approval_raised`, writes a `hook.in` line to `metrics.jsonl` and begins
an `approval` signpost interval, and holds the HTTP request open.

**The answer**, once resolved:

| Resolution | HTTP body |
|---|---|
| `approve` from a device that was sent the request | `{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}` |
| `deny` | `{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"<the answer's message, ≤ 1 KiB>"},"hookEventName":"PermissionRequest"}}` (`message` only when given) |
| nobody answered by `expires_at` (`expired`) | empty: no decision, the local prompt shows; never an approval (INV-7) |
| Claude Code closed the connection, or the session exited (`cancelled`) | empty (nobody reads it) |

The body has `Content-Type: application/json` and keys sorted. It never carries `updatedInput` or
`updatedPermissions`: Tether never rewrites a tool call and never adds a permission rule.

**First valid answer wins.** An `ApprovalAnswer` counts only when the request is still pending, the answering
device was sent it (live, or in the pending list after `Welcome`), the `nonce` matches (constant-time compare),
its `session_id`, when present, is the request's, and the decision is `approve` or `deny`. Anything else, and
every answer after the first valid one, gets `Error(approval.not_pending)` (non-fatal) and changes nothing. Every
resolution then goes to every client as `ApprovalResolved` (with `resolved_by` and the host-supplied
`resolved_by_name` when a device answered), is logged as `approval_resolved` and ends the signpost interval with a
`decision.out` line (`outcome`, `resolved_by`, `duration_ms`).

## 7. Secrecy

`tool_input`, `tool_response`, `prompt`, `last_assistant_message`, notification text, transcript paths and the token
never appear in logs above `.debug`, in `events.jsonl`, in `metrics.jsonl` or in `Event` frames. Only the adapter
reads the body; `tool_input` and the summary built from it leave the host only inside `ApprovalRequest` (§6).
