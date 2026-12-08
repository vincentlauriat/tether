# TSP v1 — Tether Session Protocol, version 1

Status: canonical (closes spine deferral D-3). Implemented by `Packages/TetherCore/Sources/TetherCore/Protocol/` and `Resume/`.
Governing decisions: arch spine AD-3, AD-5, AD-6, AD-7, AD-8, AD-9, AD-12, AD-14 and the consistency conventions.

When this document and the code disagree, that is a bug in one of them; `MessageType.swift` and the test
`SpecCoverageTests` keep the type-code table below in step with the code.

## 1. Transport and connections

- Remote devices speak TSP over one TCP + mutual TLS 1.3 connection per device↔host pair (port 7341, AD-5).
  A connection that fails mutual TLS is dropped before any TSP byte is read.
- The Mac UI speaks the same TSP over the Unix socket `~/Library/Application Support/Tether/tetherd.sock`
  (mode 0600, peer uid checked, no TLS, AD-3). It is the implicit local device `local`.
- One connection carries every session the device attaches to.
- A session counts as authenticated only once `Hello`/`Welcome` has completed (TLS 1.3 client-certificate
  pitfall, spine Q-2).
- Remote connections (story 1.8): TLS 1.3 only, both sides present a self-signed P-256 certificate and pin the
  peer's SPKI SHA-256; the host accepts only SPKIs in its paired-device list and re-checks the verified peer
  certificate once the handshake completes. Session tickets are off in v1 (a resumption could skip the pin check).
  `Hello.device_id` must equal the id of the verified SPKI, otherwise `Error(auth.unauthorized, fatal)`.
  The host sends `Ping` every 10 s and closes a connection that has received no frame for 25 s.
  None of this applies to the Unix socket.
- Pairing-mode connections (story 1.9, `docs/protocol/pairing-v1.md`): while a pairing code is live, the host also
  completes the handshake with an unknown device certificate. Such a connection skips `Hello`: its first and only
  client frame is `PairComplete`, answered by `PairAccepted` or `Error(pair.failed)`, after which the host closes it.
  Any other frame gets `Error(auth.unauthorized, fatal)`. On a paired connection, `PairComplete` as the first frame
  (instead of `Hello`) is a re-pair handled the same way (`pairing-v1.md` §3); after `Hello`, and on the Unix socket,
  it gets `Error(auth.unauthorized, fatal)`.
- Discovery and address racing (E02 story 2.2): the host advertises `_tether._tcp` over Bonjour with the TXT record
  `id=<host_id>` (keys not listed here are ignored). A client dials a discovered service only when its `id` is a
  paired host, and pins that host's SPKI like any stored address; services of other hosts are never contacted
  (AD-19). A client browses only while in the foreground (AD-5). It races its stored addresses, then the matching
  service, 250 ms apart; the first pinned handshake wins and the attempts still in flight are cancelled.

## 2. Framing

Every frame, in both directions:

```text
+----------------+--------------+------------------------+
| length: u32 BE | type: u16 BE | payload (length − 2 B) |
+----------------+--------------+------------------------+
```

- `length` counts the type and the payload: `2 ≤ length ≤ 1 048 576` (1 MiB).
- A receiver checks `length` as soon as its four bytes arrive. Above 1 MiB it sends `Error(frame.too_large)`
  and closes, without buffering the payload. Below 2 it sends `Error(frame.malformed)` and closes.
- An encoder never produces a frame above 1 MiB (`frameTooLarge`).

### 2.1 Data frames

`Output`, `Replay`, `SnapshotChunk` and `Input` carry a fixed binary payload:

```text
+------------------------+-------------+---------------------+
| session_id: 16 B (raw) | seq: u64 BE | bytes (0…65 536 B)  |
+------------------------+-------------+---------------------+
```

- `session_id` is the session's UUID as 16 raw bytes (no version check on decode).
- `seq` is the offset of the first byte: `out_seq` for `Output`/`Replay`, `in_seq` for `Input`, and the
  offset within the snapshot stream for `SnapshotChunk` (starting at 0 after each `SnapshotBegin`).
- At most 64 KiB (65 536 bytes) of `bytes` per frame. The encoder refuses more (`payloadTooLarge`); a
  receiver treats a shorter-than-24-byte payload or more than 64 KiB of bytes as `frame.malformed`.
- Senders split longer runs with `DataChunker`.

### 2.2 Control frames

All other types carry a UTF-8 JSON object:

- Keys are `snake_case`. Optional fields are **omitted**, never `null`.
- Every control message has at least one required key, so an empty payload, `{}`, a non-object or invalid
  JSON is `payload.malformed`, as is a required key with the wrong type.
- Ids (`session_id`, `request_id`, `event_id`) are lowercase canonical UUID strings (UUIDv7 by convention;
  decoders accept any version and either case). `host_id` and `device_id` are the lowercase base32 SPKI-hash
  ids of AD-9, not UUIDs.
- Times are `Int64` Unix milliseconds UTC.
- Offsets and counters (`*_seq`, `out_ack`, `in_next`, `ev_ack`) are JSON integers up to `u64` max.
- Binary blobs (`nonce`, `proof`) are base64url without padding (RFC 4648 §5).
- Free-form bags (`attrs`, `tool_input`, `settings`) are arbitrary JSON; their keys are not schema.

## 3. Must-ignore, versioning and N / N−1

- **Unknown message type:** the receiver skips the frame (exactly `length` bytes) and carries on.
- **Unknown JSON key:** ignored, at any depth.
- **Unknown enum value** (session `state`, `agent_kind`, `agent_state`, `exit_reason`, event `kind`,
  `decision`, `outcome`, `environment`, error `code`): decoded as an opaque string and treated as
  "unknown"; never a reason to reject the frame.
- Within a major version, new fields are optional and type codes are never reused or repurposed.
- A breaking change bumps the major version. The host supports its current major **N and N−1**.
- Negotiation: the client sends `proto_min…proto_max` in `Hello`; the host picks the highest major it
  supports inside that range and answers `Welcome{proto}`. With none (or `proto_min > proto_max`) it sends
  `Error(proto.incompatible, fatal)` and closes. v1 hosts support `[1]`.

## 4. Lanes

Each connection's send queue has three lanes drained in strict order; FIFO within a lane:

| Lane | Messages |
|---|---|
| 1. control | Hello, Welcome, Error, Ping, Pong, Session*, Attach, Detach, Ack, Event, Approval*, PushRegister, PairComplete, `host.*` |
| 2. input | Input, InputAck, Resize |
| 3. bulk | Output, Replay, SnapshotBegin, SnapshotChunk, SnapshotEnd |

Bulk is chunked to 64 KiB before queuing, so an `ApprovalRequest` waits behind at most one bulk frame.
`SnapshotBegin`/`SnapshotEnd` ride bulk to stay ordered with their chunks and with `Replay`; `Resize`
rides input with `Input` because both make the sender the size owner (AD-8).

The host bounds what a peer that stops reading can make it queue on the control and input lanes (answers to its own
`Ping`, `Input`, … included). It closes the connection, without an `Error`, when more than 1 MiB of encoded frames
(in more than one frame) is queued there while one socket write has been in flight for 10 s, or when more than
32 MiB is queued at all. The `Hello` burst (`Welcome`, the event replay, the pending approvals) does not count: the
host's own state bounds it. A peer that reads, however slowly, keeps completing writes and is never cut. Bulk is
already bounded by the attachment windows.

## 5. Message catalogue

Direction: C→H client to host, H→C host to client. Codes are grouped by area and never reused.

| Code | Name | Dir | Lane | Encoding | Purpose |
|---|---|---|---|---|---|
| 0x0001 | Hello | C→H | control | JSON | First frame: versions, identity, resume cursors |
| 0x0002 | Welcome | H→C | control | JSON | Chosen version, host identity, sessions, event head |
| 0x0003 | Error | both | control | JSON | Typed error envelope |
| 0x0004 | Ping | both | control | JSON | Liveness (every 10 s; dead peer after 25 s) |
| 0x0005 | Pong | both | control | JSON | Echo of Ping |
| 0x0010 | SessionList | H→C | control | JSON | Full session list |
| 0x0011 | SessionUpdate | H→C | control | JSON | Session delta |
| 0x0012 | SessionCreate | C→H | control | JSON | Launch a command (local client or paired device) |
| 0x0013 | SessionCreated | H→C | control | JSON | Answer to SessionCreate |
| 0x0014 | SessionKill | C→H | control | JSON | SIGHUP, then SIGKILL after 5 s |
| 0x0015 | SessionRemove | C→H | control | JSON | Delete a session, ending it first (feature `session.remove`) |
| 0x0016 | SessionRestart | C→H | control | JSON | Run a session's command again (feature `session.restart`) |
| 0x0020 | Attach | C→H | control | JSON | Start streaming a session |
| 0x0021 | Detach | C→H | control | JSON | Stop streaming a session |
| 0x0022 | Ack | C→H | control | JSON | Output rendered so far |
| 0x0030 | Output | H→C | bulk | data | Live PTY bytes |
| 0x0031 | Replay | H→C | bulk | data | Missed bytes from the ring |
| 0x0032 | SnapshotBegin | H→C | bulk | JSON | Start of a VT repaint |
| 0x0033 | SnapshotChunk | H→C | bulk | data | Repaint bytes |
| 0x0034 | SnapshotEnd | H→C | bulk | JSON | End of a repaint |
| 0x0040 | Input | C→H | input | data | Keystrokes |
| 0x0041 | InputAck | H→C | input | JSON | Host input cursor |
| 0x0042 | Resize | C→H | input | JSON | Terminal size (owner only) |
| 0x0050 | Event | H→C | control | JSON | Normalized agent event, `ev_seq` numbered |
| 0x0060 | ApprovalRequest | H→C | control | JSON | Pending approval with real content |
| 0x0061 | ApprovalAnswer | C→H | control | JSON | Decision; idempotent |
| 0x0062 | ApprovalResolved | H→C | control | JSON | Final state, broadcast to every client |
| 0x0070 | PushRegister | C→H | control | JSON | APNs token |
| 0x0071 | PairComplete | C→H | control | JSON | Pairing proof (pairing-mode connections; first frame of a paired one: re-pair) |
| 0x0072 | PairAccepted | H→C | control | JSON | Pairing succeeded (answer to `PairComplete`) |
| 0x0080 | FolderList | C→H | control | JSON | List the sub-folders of a host path (feature `folder.list`) |
| 0x0081 | FolderListing | H→C | control | JSON | The sub-folders of that path |
| 0x0100 | host.key_import | C→H | control | JSON | Import the APNs `.p8` key |
| 0x0101 | host.pairing_issue | C→H | control | JSON | Ask for a pairing QR URI |
| 0x0102 | host.pairing_issued | H→C | control | JSON | The pairing URI |
| 0x0103 | host.device_list | C→H | control | JSON | Ask for paired devices |
| 0x0104 | host.devices | H→C | control | JSON | Paired devices |
| 0x0105 | host.device_revoke | C→H | control | JSON | Revoke a device |
| 0x0106 | host.settings_get | C→H | control | JSON | Ask for host settings |
| 0x0107 | host.settings_set | C→H | control | JSON | Change host settings |
| 0x0108 | host.settings | H→C | control | JSON | Host settings after get/set |
| 0x0109 | host.ok | H→C | control | JSON | Generic success |
| 0x010A | host.pairing_cancel | C→H | control | JSON | Invalidate the live pairing code |
| 0x010B | host.session_focus | C→H | control | JSON | A session's Mac window gained or lost focus (approvals stay local while focused; cleared when the Mac's last local connection closes) |
| 0x010C | host.push_status_get | C→H | control | JSON | Ask whether the host can send iPhone alerts |
| 0x010D | host.push_status | H→C | control | JSON | Push state: not configured, ready, or key rejected |

`0x0100–0x01FF` is the `host.*` range: accepted only on the local Unix socket. On a TCP connection the host
answers `Error(host.local_only, ref: request_id)` and ignores the request. The pairing handlers
(`host.pairing_issue`, `host.pairing_cancel`, `host.device_list`, `host.device_revoke`) landed with story 1.9 and
`host.key_import` with E03 story 4, `host.push_status_get` with its Mac row (E03 story 4, second pass); until the other handlers land (story 1.6) the host accepts the remaining
`host.*` requests on the Unix socket and ignores them: no answer, no error.

`PushRegister` is accepted only from a paired remote device; on the local socket or a pairing connection it is
ignored. An invalid field (token not hex, unknown environment, bundle id outside `fr.lauriat.tether.*`) is ignored
too, and the connection stays open (`docs/contracts/push-payload.md` §6).

## 6. Field lists

Notation: **R** required, **O** optional (omitted when absent). `uuid` = lowercase UUID string,
`ms` = Int64 Unix ms, `b64u` = unpadded base64url, `devid` = base32 SPKI-hash id.

### Records

**SessionInfo**

| Key | Type | | Meaning |
|---|---|---|---|
| session_id | uuid | R | |
| state | string | R | `running`, `exited` (open) |
| cols | u16 | R | Current size |
| rows | u16 | R | |
| out_seq | u64 | R | Host output head: exclusive end of bytes produced so far |
| created_at | ms | R | |
| name | string | O | Title |
| cwd | string | O | |
| agent_kind | string | O | `shell`, `claude_code`, `codex` (open) |
| agent_state | string | O | `unknown`, `working`, `waiting_for_input`, `waiting_for_approval`, `idle`, `done` (open, AD-12) |
| size_owner | devid | O | Current size owner (AD-8) |
| exit_reason | string | O | `process_exited`, `killed`, `host_restarted` (open) |
| exit_code | i32 | O | |
| hook_silent | bool | O | `true` while the agent is `working`, its PTY is alive and no hook event arrived for the host's threshold (`docs/contracts/agent-events-v1.md` §4); omitted otherwise |

An absent `agent_state` means no agent event has been seen for the session (`unknown`).

**ResumeCursor:** `session_id` uuid R; `out_ack` u64 R; `in_next` u64 R (same rule as `Attach.in_next`, §8).

**PairedDeviceInfo:** `device_id` devid R; `name` string R; `paired_at` ms R; `last_seen_at` ms O (when the device
last completed `Hello`/`Welcome` since tetherd started; absent before that).

### Connection

| Message | Key | Type | | Meaning |
|---|---|---|---|---|
| Hello | proto_min | u16 | R | Lowest major the client speaks |
| | proto_max | u16 | R | Highest major |
| | device_id | devid | R | The client's id (must match its TLS SPKI; `local` on the Unix socket) |
| | app_version | string | R | |
| | resume | [ResumeCursor] | R | One per session the client was attached to; may be empty |
| | ev_ack | u64 | O | Exclusive event cursor; omitted on a first connection |
| Welcome | proto | u16 | R | Chosen major |
| | host_id | devid | R | |
| | host_version | string | R | |
| | sessions | [SessionInfo] | R | Full list |
| | ev_seq | u64 | R | Next event number the host will assign |
| | host_name | string | O | The host's display name (the Mac's computer name, ≤ 64 characters); clients show it in their host list and keep the latest one. Older hosts omit it: clients fall back to the name stored at pairing |
| | host_addrs | [string] | O | Remote connections only: the host's current addresses, same form and order as the pairing `addrs` (`pairing-v1.md` §2). The device stores them first and keeps its earlier ones after them (at most 8), so a Mac that changed network stays reachable. Older hosts omit it |
| | features | [string] | O | What the host accepts beyond the base: `session.create`, `session.remove`, `session.restart`, `folder.list`. A host skips message types it does not know, so a client sends `SessionRemove`/`SessionRestart` only when the matching feature is listed. `session.create` means a paired device's `SessionCreate` is offered in its UI and a failed launch is non-fatal (below); an older host closes the connection on a failed one. Older hosts omit it |
| Error | code | string | R | Dotted code (§7); unknown codes accepted |
| | message | string | R | Human text, never secrets |
| | fatal | bool | R | Sender closes after this frame |
| | ref | string | O | The `request_id` / `session_id` it refers to |
| Ping | id | u64 | R | Sender-chosen |
| | sent_at | ms | R | |
| Pong | id | u64 | R | Echoed |
| | sent_at | ms | R | Echoed; the Ping sender measures RTT |

### Sessions

| Message | Key | Type | | Meaning |
|---|---|---|---|---|
| SessionList | sessions | [SessionInfo] | R | |
| SessionUpdate | session_id | uuid | R | |
| | state, name, cwd, agent_kind, agent_state, cols, rows, size_owner, exit_reason, exit_code | as SessionInfo | O | Only changed fields are present |
| | hook_silent | bool | O | The hook-silent mark changed: `true` set, `false` cleared |
| | removed | bool | O | The session left the list (pruned) |
| SessionCreate | request_id | uuid | R | |
| | argv | [string] | R | Run through the login shell |
| | cols | u16 | R | |
| | rows | u16 | R | |
| | cwd | string | O | |
| | agent_kind | string | O | |
| | name | string | O | |
| SessionCreated | request_id | uuid | R | |
| | session | SessionInfo | R | |
| SessionKill | session_id | uuid | R | |
| SessionRemove | session_id | uuid | R | |
| SessionRestart | request_id | uuid | R | Echoed in `SessionCreated` |
| | session_id | uuid | R | The session to run again |
| | cols | u16 | R | Size of the new PTY |
| | rows | u16 | R | |

Sizes: the host clamps every `cols` to 1–1000 and every `rows` to 1–500, in `SessionCreate` and in `Resize`
(a zero in `Resize` is ignored). The clamped size is the one the PTY gets, the one `SessionInfo`/`SessionUpdate`
report, and the one a device gets back when it claims the size again (AD-8).

`SessionKill` sends `SIGHUP` to the session's process group (the host keeps reading its output), then `SIGKILL`
after 5 s if the child is still alive. The session then becomes `exited` with `exit_reason` `killed` and `exit_code`
128 + the signal number. A `SessionCreate` the host cannot launch (missing working directory, or no login shell;
a missing program starts and exits 127 in the session) is answered with `Error(session.launch_failed,
ref: request_id)`, non-fatal: the connection carries on (hosts that list `session.create`; older ones answered
`Error(internal, fatal)`). On those hosts `cwd` is a path on the host: absent or blank is the user's home; `~`,
`~/…` and relative paths start from the home folder; another user's `~name` is not expanded. The host runs `argv`
through the user's login shell (`[]` is the login shell itself).

`SessionRemove` ends the session as `SessionKill` does if it still runs, waits for its exit, deletes its journal
and record, and sends every client `SessionUpdate{session_id, removed: true}`. `SessionRestart` ends the session
the same way if it runs, then launches the command it recorded (as launched, not wrapped again) in its working
directory, under its name, at `cols`×`rows`; it answers `SessionCreated{request_id}` with the new session, which
has a new `session_id`, and removes the old one as `SessionRemove` does. An unknown `session_id` gets
`Error(session.not_found)`: `ref` is the `session_id` for `SessionRemove` and the `request_id` for `SessionRestart`
(the client waits on it). A restart whose command cannot run again (its directory or program is gone) gets
`Error(session.launch_failed, ref: request_id)`, non-fatal: the old session stays, ended, and the connection
carries on. A session of a previous host instance has no name on record, so its restart is unnamed. "Its name" is
the name the session was created with, not a title the program set since. While a remove or restart of a session
is ending it, a second one for the same `session_id` gets `session.not_found` (one request wins). For a restart,
`SessionCreated` and `SessionUpdate{removed}` of the old session arrive in either order. The host answers both
messages off its read loop, so other traffic on the connection keeps flowing while a session ends.

### Folders

| Message | Key | Type | | Meaning |
|---|---|---|---|---|
| FolderList | request_id | uuid | R | Echoed in `FolderListing` or in the error's `ref` |
| | path | string | O | A host path, read as `SessionCreate.cwd`: absent or blank is home; `~`, `~/…` and relative paths start from home |
| FolderListing | request_id | uuid | R | |
| | path | string | R | The resolved absolute path, to send back as `SessionCreate.cwd` |
| | folders | [string] | R | Names of the sub-folders, sorted case-insensitively; hidden ones included; a symbolic link to a folder counts |
| | truncated | bool | O | `true` when the host capped the list (2 000 names); absent means `false` |

A device sends `FolderList` only to hosts that list `folder.list`, to let its user pick the working directory of a
new session. A path that is missing, not a folder, or unreadable gets `Error(folder.unreadable, ref: request_id)`,
non-fatal. `.` and `..` are resolved on the path's text, without following links, so the `path` returned is the one
browsed. A host reads one folder at a time per connection, off its read loop and its task pool; a second
`FolderList` while one is still being read gets `folder.unreadable`. A listing that would not fit in one frame is
cut short and marked `truncated`. Listing exposes nothing a paired device cannot already reach: it can run a shell
as the same user.

### Streams

| Message | Key | Type | | Meaning |
|---|---|---|---|---|
| Attach | session_id | uuid | R | |
| | from_out_seq | u64 | R | Exclusive: first byte not yet rendered |
| | in_next | u64 | R | Lowest `in_seq` the client still holds unacked; seeds the host cursor only if it has none (§8) |
| Detach | session_id | uuid | R | |
| Ack | session_id | uuid | R | |
| | out_ack | u64 | R | Exclusive: every byte below it is rendered (sent every 250 ms or 256 KiB) |
| Output / Replay / SnapshotChunk / Input | — | data frame (§2.1) | | |
| SnapshotBegin | session_id | uuid | R | |
| | snap_seq | u64 | R | Output offset the snapshot represents |
| | cols | u16 | R | Size to reset to |
| | rows | u16 | R | |
| | total_bytes | u64 | O | Snapshot length, if known |
| | line_feeds | u64 | O | Line feeds (0x0A) in the session's output below `snap_seq`; a client subtracts the line feeds it rendered to count the lines it never received (gap marker) |
| SnapshotEnd | session_id | uuid | R | |
| | snap_seq | u64 | R | Same value as SnapshotBegin |
| InputAck | session_id | uuid | R | |
| | in_next | u64 | R | Host's next expected `in_seq` (= last applied + 1) |
| Resize | session_id | uuid | R | |
| | cols | u16 | R | |
| | rows | u16 | R | |

### Agents, approvals, devices

| Message | Key | Type | | Meaning |
|---|---|---|---|---|
| Event | ev_seq | u64 | R | Host-wide event number |
| | event_id | uuid | R | |
| | kind | string | R | Open; list in `docs/contracts/agent-events-v1.md` (E03) |
| | at | ms | R | |
| | session_id | uuid | O | |
| | agent_kind | string | O | |
| | attrs | object | O | Free-form `JSONValue` bag |
| ApprovalRequest | request_id | uuid | R | |
| | session_id | uuid | R | |
| | nonce | b64u | R | Must be echoed in the answer |
| | tool | string | R | Agent-supplied; rendered inert |
| | summary | string | R | Agent-supplied; rendered inert |
| | created_at | ms | R | |
| | expires_at | ms | R | |
| | tool_input | any JSON | O | Agent-supplied; rendered inert |
| | session_name | string | O | Host-supplied |
| | cwd | string | O | Host-supplied |
| | agent_kind | string | O | Host-supplied (`claude_code`); the card's agent |
| ApprovalAnswer | request_id | uuid | R | |
| | nonce | b64u | R | |
| | decision | string | R | `approve`, `deny` |
| | message | string | O | Deny reason, passed to the agent |
| | session_id | uuid | O | Echo of the request's session; a different one is refused |
| ApprovalResolved | request_id | uuid | R | |
| | session_id | uuid | R | |
| | outcome | string | R | `approved`, `denied`, `expired`, `cancelled` (open) |
| | at | ms | R | |
| | resolved_by | devid | O | Answering device; another device's id means "answered elsewhere" |
| | resolved_by_name | string | O | Host-supplied name of the answering device |
| PushRegister | token | string | R | Hex APNs token |
| | environment | string | R | `sandbox`, `production` |
| | bundle_id | string | R | |
| PairComplete | device_name | string | R | |
| | nonce | b64u | R | |
| | proof | b64u | R | HMAC defined in `docs/protocol/pairing-v1.md` (story 1.9) |
| PairAccepted | host_id | devid | R | |
| | device_id | devid | R | The id of the newly paired SPKI |
| | paired_at | ms | R | |

### host.* (local Unix socket only)

Every request carries `request_id` (uuid, R). The host answers with the response listed, or with
`Error{ref: request_id}`. Field sets are minimal and may grow with optional keys within v1; the flows
belong to story 1.6 (handlers) and 1.9 (pairing).

| Message | Keys | Answer |
|---|---|---|
| host.key_import | request_id R; key_id string R; team_id string R; private_key_pem string R (never logged) | host.ok, or `Error(push.key_invalid)` (non-fatal) |
| host.pairing_issue | request_id R | host.pairing_issued |
| host.pairing_issued | request_id R; uri string R (`tether://pair?...`); expires_at ms R | — |
| host.pairing_cancel | request_id R | host.ok |
| host.session_focus | request_id R; session_id uuid R; focused bool R | host.ok, or `Error(session.not_found)` |
| host.device_list | request_id R | host.devices |
| host.devices | request_id R; devices [PairedDeviceInfo] R | — |
| host.device_revoke | request_id R; device_id devid R | host.ok |
| host.push_status_get | request_id R | host.push_status |
| host.push_status | request_id R; state string R (`not_configured`, `ready`, `rejected`: APNs refused the key, import again; open); key_id string O; team_id string O (both when a key is imported; not secret) | — |
| host.settings_get | request_id R | host.settings |
| host.settings_set | request_id R; settings object R (changed `host.json` keys) | host.settings |
| host.settings | request_id R; settings object R (full settings) | — |
| host.ok | request_id R | — |

## 7. Error codes

`Error{code, message, fatal, ref?}`. Swift: `TetherError.wireCode`. A fatal error closes the connection
after the frame is sent.

| Code | Fatal | When |
|---|---|---|
| `frame.too_large` | yes | `length` above 1 MiB |
| `frame.malformed` | yes | `length < 2`; data frame shorter than 24 bytes or above 64 KiB of bytes |
| `payload.malformed` | yes | Control payload not valid JSON for its type, or missing a required key |
| `payload.too_large` | yes | Data run above 64 KiB in one frame (encoder-side; never expected on the wire) |
| `proto.incompatible` | yes | No common major version |
| `seq.overflow` | yes | A sequence counter would pass `u64` max |
| `auth.unauthorized` | yes | Device not paired or message not allowed on this connection |
| `pair.failed` | yes | Pairing refused: proof did not verify, code expired, already used or cancelled |
| `internal` | yes | Unexpected failure on the sender |
| `session.not_found` | no | Unknown `session_id` (`ref` = the id; for `SessionRestart`, its `request_id`) |
| `folder.unreadable` | no | `FolderList` named a missing, non-folder or unreadable path; `ref` = `request_id` |
| `session.launch_failed` | no | `SessionCreate` could not launch the command, or `SessionRestart` could not launch it again (the old session stays, ended); `ref` = `request_id` |
| `approval.not_pending` | no | Late or replayed approval answer (`ref` = `request_id`) |
| `host.local_only` | no | `host.*` received on a TCP connection |
| `push.key_invalid` | no | `host.key_import` refused: team id, key id or `.p8` key not valid; nothing stored (`ref` = `request_id`) |

Receivers accept unknown codes and use `fatal` to decide whether to expect a close.

## 8. Resume semantics

### Output (`out_seq`)

- Each session numbers PTY output bytes with a monotonic u64 offset `out_seq` from 0.
- The host keeps a ring of the last N bytes (default 8 MiB, 1–64 MiB). With head H (exclusive end):
  `oldest = max(0, H − N)`, computed without underflow.
- `out_ack` and `from_out_seq` are **exclusive**: the first byte not yet rendered.
- On `Attach{from_out_seq: F}` (`ReplayDecision`):
  - `oldest ≤ F ≤ H` → `Replay` from F (zero bytes when F = H), then live `Output`.
  - `F < oldest` (fell out of the ring) or `F > H` (client ahead of the host, for example after a host
    restart) → `SnapshotBegin{snap_seq}`, `SnapshotChunk`s, `SnapshotEnd`, then `Replay` from `snap_seq`.
    The client resets its terminal on `SnapshotBegin`. A client that already shows output may instead keep it and
    mark the gap in its grid before the repaint (the repaint starts by clearing the screen): output is replayed or
    marked, never dropped silently.
- `Hello.resume[].out_ack` is the same exclusive cursor per session; the host treats it like an `Attach`.
- `Replay` always carries at least one frame: when nothing was missed (F = H, or right after a snapshot) the host
  sends one empty `Replay` at F (or `snap_seq`). It tells the client the resume is complete.
- A client that reads too slowly does not grow host memory: its stream pauses once a window (256 KiB) of bulk is
  queued, and resumes from its next offset through the ring, or through a new snapshot if that offset left the ring.
- Clients deduplicate output by offset: bytes below their rendered offset are dropped (frames still in flight from
  an earlier attachment may overlap the new `Replay`); a frame that starts above it is a protocol error.

### Input (`in_seq`)

- The client numbers input bytes per (device, session) with `in_seq` from 0 and keeps unacked bytes.
- The host keeps `in_next` (= last applied + 1) per (device, session) and, for each `Input{seq, bytes}`
  (`InputCursor.accept`):
  - applies only bytes at or after `in_next`, each exactly once; overlapping resends apply the new suffix;
  - drops a chunk wholly below `in_next` (duplicate);
  - drops an empty chunk (duplicate), whatever its `seq`;
  - drops a chunk starting after `in_next` (gap) and re-announces `InputAck{in_next}` so the client resends;
  - treats a chunk whose end would pass `u64` max as a gap.
- `InputAck{in_next}` lets the client discard acked input.
- Client `in_next` (`Attach.in_next`, `Hello.resume[].in_next`): when the host holds no input cursor for that
  (device, session), it seeds one with `InputCursor(nextInSeq: in_next)`. Otherwise it keeps its own cursor
  and ignores the client's value, including an `in_next` above the host's cursor: the host's cursor wins.
  In both cases it answers `InputAck{in_next: <host cursor>}` and the client resends unacked input from there.

### Events (`ev_seq`)

- Events carry a host-wide `ev_seq`. `Hello.ev_ack` is exclusive. The host replays from its ring of the
  last 10 000 events; a client older than the ring gets a fresh `SessionList` instead.
- `Welcome.ev_seq` is the next number the host will assign. With `ev_ack`, the replayed `Event`s (from `ev_ack` up
  to `Welcome.ev_seq`) or the fresh `SessionList` follow `Welcome` directly; live frames come after them. A
  connection never carries the same `ev_seq` twice and has no gap between replay and live events
  (`docs/contracts/agent-events-v1.md` §5).
- The Mac app sends `ev_ack` 0 on its first connection and its last seen `ev_seq` + 1 after that, and rebuilds the
  Inbox's 24 h approval history from the replayed `approval_raised` / `approval_resolved` events
  (epic-multi-agent-cockpit story 2). The ring is in memory: after a host restart, or past 10 000 events, the answer
  is a fresh `SessionList` and the history holds only what the client sees live.
- iPhone and iPad (epic-multi-agent-cockpit story 3) do the same over mutual TLS: `HostConnection` keeps the last
  `ev_seq` it received for the app's lifetime and sends it + 1 on every resume (0 on the first connection of a run),
  so the iOS Inbox has the same history and a resume replays only what was missed.

## 9. Connection sequence

```text
C → H  Hello{proto_min, proto_max, device_id, app_version, resume[], ev_ack?}
H → C  Welcome{proto, host_id, host_version, sessions[], ev_seq, host_name?, host_addrs?, features?}     (or Error(proto.incompatible) + close)
H → C  missed Events (or a fresh SessionList), then every pending ApprovalRequest
H → C  per resume cursor: InputAck, then Replay… or Snapshot*… + Replay…
C ↔ H  Ping/Pong every 10 s; Attach/Detach/Ack/Input/Resize; Output/SessionUpdate/Event/Approval*
```

Pending approvals follow a connect or resume (E03 story 3): right after `Welcome` and the event replay the host
sends every `ApprovalRequest` still pending, so a card that went stale while the client was away becomes live
again. An approval raised while `Hello` is being answered can reach the client twice; clients key approvals by
`request_id`. The host accepts an `ApprovalAnswer` only from a device it has sent that `ApprovalRequest` to
(INV-7: no blind approval), with the request's `nonce` and, when present, its `session_id`; anything else, and any
answer after the first valid one, gets `Error(approval.not_pending)` and changes nothing (AD-14).
