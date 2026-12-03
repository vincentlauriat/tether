# Hook API v1 — the hook socket Claude Code posts to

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

**Command hooks (2026-12-03).** The hooks are now `command` hooks (§5) that run curl against a Unix socket. The
same page (read 2026-12-03) says, for that handler type:

| Question | The docs say | What it means for Tether |
|---|---|---|
| Exit 0, no output | "Exit code 0 with no output means the hook has no decision to report, so the tool call continues through the normal permission flow. The hook can deny the call, but staying silent doesn't approve it." (§ How a hook resolves) | Every path that is not a host decision prints nothing and exits 0: the local prompt shows. |
| The decision | "`PermissionRequest` hooks can allow or deny permission requests. In addition to the JSON output fields available to all hooks, your hook script can return a `decision` object" and "Claude Code applies any JSON output fields your hook printed" on exit 0 (§ PermissionRequest decision control, § Exit code output) | The permission command prints the host's body (the §6 JSON) on stdout and exits 0. |
| Other exit codes | "**Non-blocking error**: your hook exits with any other code, or fails in some other way, such as not starting or printing invalid JSON. The action goes ahead" (§ Exit code output); on `PermissionRequest`, "Claude Code doesn't read exit code 2 as a decision on this event." | A failing curl could only fall back to the prompt; the commands exit 0 anyway. |
| Timeout | "Claude Code cancels a `command`, `http`, or `mcp_tool` hook that reaches its `timeout`, discarding the hook's output, so on most events a timed-out hook renders no decision." Default "600 for `command`" (§ Timeouts, § Common fields) | The permission hook keeps `"timeout":600`; its curl gives up at 590 s, after the broker's own expiry at 570 s. |
| Non-JSON stdout | "Output that doesn't start with `{` … plain text"; plain text is added as context only on `UserPromptSubmit`, `UserPromptExpansion`, `SessionStart` and `PostModelSwitch` (§ Exit code 0) | Event commands send curl's output to `/dev/null`: nothing reaches Claude's context. |
| `onFailure` | "With `"block"` set, a failure does what exit code 2 does on that event, except on `PermissionRequest`, where it denies the request." | Never set: a dead daemon must never deny. |
| Environment, shell | "A hook process inherits the parent environment"; the shell form runs through "`sh -c` on macOS" (§ Hook input and output, § Exec form and shell form) | `TETHER_SESSION_ID`, `TETHER_HOOK_TOKEN` and `TETHER_HOOK_SOCKET` reach the command from the session's PTY. |

**Verdict:** the docs agree with AD-10 — empty 2xx is "no decision" and the local prompt shows; a timeout, a non-2xx
answer and a connection failure all let the normal flow go ahead. No `Source conflict`. Story 3 adds the live check
on a real Claude Code session (with the daemon stopped, the local prompt still shows).

"SessionStart runs on every session, so keep these hooks fast. Only `type: "command"` and `type: "mcp_tool"` hooks
are supported." (§ SessionStart). Every Tether hook is now a command hook, `SessionStart` included.

## 2. Endpoint

- HTTP/1.1 on a Unix socket, `<data dir>/hooks.sock` (`~/Library/Application Support/Tether/hooks.sock`;
  `tetherd --hook-socket PATH` for tests and e2es), served with swift-nio (`NIOHTTP1`). **No TCP port.** The earlier
  listener on `127.0.0.1:7342` could be bound first by any local process (another user, a sandboxed app with the
  network-server entitlement), which would then have received every Claude Code session's prompts and tool I/O and
  could have answered `allow`.
- **Upgrade window.** Until the owner installs the current hooks, Claude Code's settings keep an earlier Tether's
  `http` hooks to `127.0.0.1:7342`, and they fire from every Claude Code session on the Mac. `tetherd` never edits
  the settings on its own; instead `LegacyHookGuard` reads them (read only, `ClaudeHookInstaller.status()`) at boot and
  every 30 s, and while they carry such entries it holds `127.0.0.1:7342` itself (`LegacyHookSink`): every request is
  answered `200` with an empty body (no decision, so Claude Code's own prompt shows) as soon as its head has arrived,
  the body is never read, and nothing is stored or logged. The port is released once no earlier entry remains. A port
  it cannot bind is logged and retried at the next check; it never fails the boot. `tetherd --claude-settings PATH`
  (default: the installer's path, `$CLAUDE_CONFIG_DIR/settings.json` or `~/.claude/settings.json`),
  `--legacy-hook-port N` and `--legacy-hook-check SECONDS` exist for tests and e2es; every script points its tetherd
  at a temp settings file.
- The socket sits in the 0700 data directory. It is bound inside a private 0700 staging directory next to it (`.hXXXXXX`), set to 0600, then renamed
  into place, so it is never reachable with the process umask's mode. A connection whose peer uid
  (`LOCAL_PEERCRED`) is not the daemon's is closed before a byte is read. An existing socket at the path is replaced;
  any other file there is refused (`HookListenerError.notASocket`) and never removed. `stop` removes the socket only if
  it is still the listener's (same inode).
- At most 32 connections at once; one past that is closed at accept.
- Content-Length and chunked bodies are both read; `Expect: 100-continue` gets an interim `100 Continue` (after the
  token check); keep-alive connections are served request after request, in order. The listener keeps reading while
  a request is parked, so a client that closes (curl killed at Claude Code's timeout) cancels its request at once.
- Bodies over 8 MiB are drained and dropped (answered 200, empty).
- Unparseable HTTP framing closes the connection without an answer. No 400 is ever sent.
- A socket that cannot be bound (path too long, another file there) does not stop `tetherd`: the TSP listeners and
  the PTYs run, sessions get no `TETHER_HOOK_SOCKET`, the hooks stay silent, and Claude Code shows its own prompts.

## 3. Authentication

- Every request needs `Authorization: Bearer <hook token>` (exactly, scheme case included). Otherwise the answer is
  **401** with an empty body and `Connection: close`, sent as soon as the request head arrives: the body is never
  read or buffered, and nothing is recorded.
- The hook token is 256 random bits, created once and stored only in the Keychain: a generic password, service
  `fr.lauriat.tether.hook`, account `hook`, accessible after first unlock, this device only (AD-13, INV-8).
- It reaches Claude Code through the environment of each session the host launches: `TETHER_HOOK_TOKEN` (64
  lowercase hex digits) beside `TETHER_SESSION_ID` (the session's UUIDv7) and `TETHER_HOOK_SOCKET` (the socket's
  path, exported only while the listener serves). A registry without a token removes any inherited
  `TETHER_HOOK_TOKEN`, and an inherited `TETHER_HOOK_SOCKET` is removed when the listener does not serve.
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
through the `tether-hooks` command (AD-18). Every entry is a `command` hook; none sets `onFailure` (AD-10). Claude
Code runs it with `sh -c`, the session's environment and the hook input on stdin. Outside a Tether session (no
`TETHER_SESSION_ID`, or no socket at `TETHER_HOOK_SOCKET`) it exits 0 at once and prints nothing, so the hooks cost
other Claude Code sessions one shell start and reach nothing. curl reads the token and the session id from the
environment through `--variable %NAME` (curl ≥ 8.3; macOS ships 8.14), so neither appears in argv, and an unset one
makes curl fail silently.

`PermissionRequest`, `"timeout":600`. It prints the host's answer only when curl got a 2xx (`-f`): the §6 decision
JSON, or nothing (no decision). A 401, a stopped daemon or a timeout prints nothing either:

```sh
[ -n "$TETHER_SESSION_ID" ] && [ -S "$TETHER_HOOK_SOCKET" ] || exit 0; out=$(/usr/bin/curl -sf -m 590 --unix-socket "$TETHER_HOOK_SOCKET" -X POST --variable %TETHER_HOOK_TOKEN --variable %TETHER_SESSION_ID --expand-header 'Authorization: Bearer {{TETHER_HOOK_TOKEN}}' --expand-header 'X-Tether-Session: {{TETHER_SESSION_ID}}' -H 'Content-Type: application/json' --data-binary @- http://localhost/v1/claude/permission 2>/dev/null) && printf '%s' "$out"; exit 0
```

`SessionStart`, `UserPromptSubmit`, `PostToolUse`, `Notification`, `Stop`, `SubagentStop`, `SessionEnd`,
`"timeout":5`. It never prints (`SessionStart` and `UserPromptSubmit` stdout is added to Claude's context) and always
exits 0. Its curl gives up after 2 s, so a wedged daemon cannot stall every prompt (`UserPromptSubmit` defaults to
30 s) or every exit (a per-hook timeout raises the `SessionEnd` budget, 1.5 s by default):

```sh
[ -n "$TETHER_SESSION_ID" ] && [ -S "$TETHER_HOOK_SOCKET" ] || exit 0; /usr/bin/curl -s -o /dev/null -m 2 --unix-socket "$TETHER_HOOK_SOCKET" -X POST --variable %TETHER_HOOK_TOKEN --variable %TETHER_SESSION_ID --expand-header 'Authorization: Bearer {{TETHER_HOOK_TOKEN}}' --expand-header 'X-Tether-Session: {{TETHER_SESSION_ID}}' -H 'Content-Type: application/json' --data-binary @- http://localhost/v1/claude/event >/dev/null 2>&1; exit 0
```

`localhost` is never resolved: `--unix-socket` carries the request.

**What counts as a Tether entry:** a command hook that posts to `http://localhost/v1/claude/` through
`$TETHER_HOOK_SOCKET`, or an entry of the earlier loopback-TCP shape: a handler whose `url` starts with
`http://127.0.0.1:<legacy port>/v1/`, or whose `command` contains that prefix (`--port`, 7342 by default). An entry
that is not exactly the current one for its event is *outdated*. Install removes every outdated Tether entry (the
migration from the `http` hooks), then appends one matcher-less group `{"hooks":[<entry>]}` to each event that has
no current entry; it never edits the owner's handlers. Uninstall removes every Tether handler, current or earlier,
wherever it is, and drops only the groups, event arrays and `hooks` object that the removal emptied. An empty
`hooks` object or event array the owner had before install does not come back, because it has no effect in Claude
Code.

**Safety:**
- The file is parsed as strict JSON, with object key order and number lexemes kept. A file that is not JSON, or
  not shaped like settings (`hooks` not an object, an event not an array, a group without a `hooks` array,
  duplicate keys), is refused and nothing is written.
- Before any write, the file is copied to `settings.json.tether-backup-<yyyyMMddTHHmmss.SSSZ>` (mode 0600)
  beside it.
- The new bytes go through an independent `JSONSerialization` check: the file minus Tether's entries (current and
  earlier) must equal the original minus them, and each event's Tether entries must be exactly the current entry
  (or the current entries that were already there). Otherwise nothing is written.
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
- `--port N` is the port of the earlier loopback-TCP hooks, so their entries are recognized (7342 by default).
- `--json` prints one object: `state`, `installed`, `missing` and `outdated` for status (`partial` with a non-empty
  `outdated` means an earlier Tether's entries are there), or `diff`, `events`, `written`,
  `original_sha256` (dry run) and `backup_path` for an edit, or `error` and `message` on failure.

**Mac Settings → Agents** (story 2): the Claude Code row runs `Tether.app/Contents/MacOS/tetherd hooks status --json`
and shows "Claude Code: approvals off. Install hook.", "approvals partly set up" (with the missing events),
"approvals need an update. Install hook." (earlier Tether entries, which Install replaces) or "approvals on.". Install and Remove run `install|uninstall --dry-run --json`, show the returned `diff` verbatim in a
sheet, and write only on the sheet's confirm button with `--yes --if-sha256 <original_sha256> --json`. Exit 3 reads
"Claude Code's settings changed after you reviewed them. Nothing was written."; a refused file reads "Claude Code:
settings can't be read." with the installer's `message` under Details. The app passes `--settings-path` and `--port`
only when launched with `-TetherHookSettingsPath` / `-TetherHookPort` (the e2e's temp file); hosted by XCTest it runs
no installer at all. `Scripts/e2e-mac-hooks.sh` drives install, a changed-after-review refusal, remove, the
migration of seeded earlier entries and a malformed file through the app on a temp copy of
`Scripts/fixtures/claude-settings/settings.json`.

**Outdated hooks on the Mac** (the upgrade window): while the status reads outdated, the menu bar panel shows
"Claude Code hooks need an update", and once per launch an alert says why with "Review update…" (Settings → Agents
with the install diff on screen) and "Later". Nothing is written without the sheet's confirm. The e2e relaunches the
app over seeded earlier entries, captures the alert, checks that tetherd answers the earlier port with an empty 200,
and that it releases the port after the reviewed install.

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
