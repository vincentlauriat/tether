# Host storage — on-disk layout of `tetherd`

Status: canonical (spine contract index, "Host on-disk layout", owner E01).
Governing decisions: arch spine AD-4, AD-7, AD-13, AD-14 and the consistency conventions.
Implemented by `Packages/TetherHost/Sources/TetherHost/Storage/` (`HostStorage`, `HostSettings`, `SessionMeta`,
`JournalWriter`) and `Session/SessionRegistry.swift`.

When this document and the code disagree, that is a bug in one of them.

## 1. Root and permissions

- Root: `~/Library/Application Support/Tether/` (`HostStorage.defaultRoot`). Tests use a temporary root.
- Every directory under the root, the root included, is mode **0700**. The host resets the mode of the root and of
  `sessions/` to 0700 when it opens them.
- Every file is mode **0600**. Files are created with that mode explicitly, never through the umask.
- JSON files use `snake_case` keys. Optional keys are omitted rather than written as `null`. Unknown keys are ignored
  on read, so a newer host can add keys.
- Times in files are ISO 8601 strings with an offset, in UTC with milliseconds (`2026-12-01T09:30:00.123Z`).
  The wire uses Unix milliseconds instead (TSP §2.2).
- **Atomic write**: the host writes a 0600 temporary file `.<name>.tmp-<uuid>` in the same directory, calls
  `fsync`, then renames it over the target. A reader sees the old file or the new one, never a partial one.
- Secrets never live here: identity keys (the host's raw P-256 key is a Keychain generic password, service
  `fr.lauriat.tether.identity`, account `host`; its certificate is minted in memory at each start, story 1.8), the hook token, the APNs `.p8` key and per-device push keys are in the
  Keychain only (AD-13, INV-8).

## 2. Layout

```text
~/Library/Application Support/Tether/          0700
├── host.json                                  0600  settings (non-secret)          read: 1.4, written: 1.6
├── devices.json                               0600  paired devices, push tokens     owner: 1.9 (pairing), E03 (push)
├── tetherd.sock                               0600  local TSP socket (AD-3)         owner: 1.5
├── hooks.sock                                 0600  Claude Code hook socket (AD-10)  owner: E03 story 1
├── events.jsonl                               0600  host event log                  owner: E03 story 1
├── events.1.jsonl                             0600  previous event log (rotation)   owner: E03 story 1
├── metrics.jsonl                              0600  local OKR metrics               owner: 1.10 (soak), E03
└── sessions/                                  0700
    └── <session_id>/                          0700  one folder per session (UUIDv7, lowercase)
        ├── meta.json                          0600  session record (atomic)          owner: 1.4
        └── scrollback.log                     0600  PTY output journal               owner: 1.4
```

Story 1.4 writes `sessions/` and reads `host.json`. The other files are named here so their owners add them
to this layout without inventing another one; each owner extends the matching section below.

### `tetherd.sock` (story 1.5)

The local TSP socket (`docs/protocol/tsp-v1.md` §1), served by `TSPServer` over `TetherTransport.UnixSocketListener`.

- The path must fit in `sun_path` with its terminating NUL (at most 103 bytes). Tests use a short `/tmp` path.
- At start an existing socket at the path is unlinked; any other file type there (regular file, directory,
  symlink, checked with `lstat`) is refused and left alone.
- `bind`, then `chmod 0600`, then `listen`, so no peer can connect before the mode is set. Every socket is
  close-on-exec and non-blocking, and accepted sockets set `SO_NOSIGPIPE`.
- A peer whose `getpeereid` uid differs from the host's is closed before a byte is read or written. A same-uid peer
  is the device `local`.
- The host unlinks the path when it stops listening (only if it is still the socket it bound).

### `hooks.sock` (E03 story 1, amended by the 2026-12-03 security review)

The Claude Code hook listener (`docs/contracts/hook-api-v1.md` §2), served by `HookListener` with swift-nio. The
installed command hooks reach it with `curl --unix-socket "$TETHER_HOOK_SOCKET"`; there is no TCP port for hooks.

- Same rules as `tetherd.sock`: at most 103 bytes, an existing socket is replaced and any other file refused,
  mode 0600 right after `bind` (inside the 0700 root), a peer of another uid closed at accept, unlinked on stop
  only if it is still the socket the listener bound. `tetherd --hook-socket PATH` moves it (tests, e2es).
- When it cannot be bound, `tetherd` keeps running without hooks: sessions get no `TETHER_HOOK_SOCKET`, and Claude
  Code shows its own prompts.

## 3. `host.json`

A JSON object. Story 1.4 reads the session keys below and story 1.8 `tsp_port`; a missing file, a missing key or an unreadable file
gives the default. Other stories add keys (ports, power assertion and so on) to the same object.

| Key | Type | Default | Rule |
|---|---|---|---|
| `ring_bytes` | int | 8 388 608 (8 MiB) | In-memory output ring per session; clamped to 1 MiB…64 MiB (AD-7) |
| `journal_cap_bytes` | int | 67 108 864 (64 MiB) | Maximum size of each `scrollback.log` (§6) |
| `retention_days` | int | 7 | Exited sessions older than this are pruned at host start (§7) |
| `tsp_port` | int | 7341 | TCP port of the remote mutual-TLS TSP listener (AD-5, story 1.8) |
| `hook_port` | int | — | Ignored since the 2026-12-03 security review: the hooks use `hooks.sock` (§2), not a TCP port. An older file that has it still reads |
| `hook_silent_seconds` | number | 60 | Seconds without a hook event before a `working` session is marked hook-silent (UXQ-5); a value that is not positive gives 60 |
| `prevent_idle_sleep` | bool | true | Hold the idle-sleep assertion while an agent works or waits (AD-17) |

Writing `host.json` (atomically, 0600) belongs to story 1.6 (`host.settings_set`).

## 4. `devices.json`, `events.jsonl`, `metrics.jsonl`

- `devices.json`: paired devices and, from E03, their push tokens (`token`, `environment`, `bundle_id`). Written
  atomically. Fields below belong to story 1.9 (pairing, `docs/protocol/pairing-v1.md`); E03 adds push keys.
- `events.jsonl`: the host event log, one TSP `Event` JSON object per line (`ev_seq` included), behind the `ev_seq`
  ring (AD-7). Created 0600 with `O_APPEND`; one `write` per line. Before a line would take it past 16 MiB it is
  renamed `events.1.jsonl` (replacing the previous one) and a new file starts. At start the host continues `ev_seq`
  after the last line. Fields and rules: `docs/contracts/agent-events-v1.md` §1, §5.
- `metrics.jsonl`: local metrics, one JSON object per line (`os_signpost` interval results for the OKRs). Nothing is
  uploaded (INV-2). Created 0600 with `O_APPEND`; one `write` per line. Every line has a `metric` key; the other keys
  depend on it. Further metrics belong to story 1.10 (soak) and E03.

### `devices.json` (story 1.9)

`{"devices": [ … ]}`, one object per paired device, oldest first. Owned by `PairingStore` (actor): read at host
start (every `spki` is pinned for the TLS listener), rewritten atomically on each pairing and each revocation.
A missing file means no device; an unreadable or invalid file is an error (`PairingError.storage`), not an empty list.

| Key | Type | | Meaning |
|---|---|---|---|
| `device_id` | string | R | Base32 id of `spki` (AD-9) |
| `spki` | b64u string | R | SHA-256 of the device certificate SPKI (32 bytes): the TLS pin |
| `name` | string | R | Device name from `PairComplete`, cleaned (≤ 64 characters) |
| `paired_at` | ISO 8601 | R | |

| `push` | object | O | The device's APNs registration (E03 story 4), from its last valid `PushRegister` |

`push` holds `token` (lowercase hex), `environment` (`sandbox` or `production`), `bundle_id`, `registered_at`
(ISO 8601) and, once APNs answered that the token is dead, `invalid_at` (ISO 8601). A device whose `push` is missing
or has `invalid_at` is not reachable by push. A new `PushRegister` replaces the object. Rules:
`docs/contracts/push-payload.md` §5, §6. The APNs `.p8` key is never here (Keychain only).

Unknown keys are ignored on read and not carried over by the next rewrite. The pairing code is never written here
or anywhere under the root.

### `resume` line (story 1.5, R10 / OKR-2 host side)

One line per resume: an `Attach`, or one `Hello.resume` cursor, whose first `Replay` or `SnapshotBegin` was written
to the socket. It mirrors the `os_signpost` interval `resume` (subsystem `fr.lauriat.tether`, category `resume`),
begun at `resume.start` and ended at `first.frame`. A resume cut short (detach, close) before its first frame writes
no line.

| Key | Type | Meaning |
|---|---|---|
| `metric` | string | `resume` |
| `at` | int | Unix ms of `resume.start` |
| `session_id` | uuid string | |
| `device_id` | string | `local` on the Unix socket |
| `trigger` | string | `attach` or `hello` |
| `from_out_seq` | u64 | The client's offset |
| `path` | string | `replay` or `snapshot` |
| `duration_ms` | number | `resume.start` → `first.frame`, in ms (µs precision) |

## 5. `sessions/<session_id>/meta.json`

| Key | Type | | Meaning |
|---|---|---|---|
| `session_id` | uuid string | R | Same as the folder name |
| `argv` | [string] | R | Command as launched |
| `cwd` | string | O | Working directory |
| `created_at` | ISO 8601 | R | |
| `ended_at` | ISO 8601 | O | Set when the state becomes `exited` |
| `state` | string | R | `starting`, `running` or `exited` |
| `exit_reason` | string | O | `process_exited`, `killed`, `host_restarted` (TSP `ExitReason`) |
| `exit_code` | int | O | `WEXITSTATUS`, or 128 + signal number when the child was signalled |
| `journal_start_seq` | u64 | R | `out_seq` of the first byte of `scrollback.log` |
| `out_seq` | u64 | R | Output head when the file was last written; exact once `exited` |
| `cols` | int | R | Terminal size |
| `rows` | int | R | |

- `starting` is host-internal: a spawned session whose first output has not been read yet. The wire maps it to
  `running`; TSP has only `running` and `exited`.
- The file is rewritten atomically on creation, on the first output, on resize, after every journal head
  truncation and at exit. It is not rewritten for every output byte, so while a session runs `out_seq` may be stale;
  the journal gives the true value (§7).

## 6. `sessions/<session_id>/scrollback.log`

The session's PTY output, append-only, raw bytes.

- **Invariant**: the file holds exactly `output[journal_start_seq ..< journal_start_seq + file size]`.
- **Flush**: output is buffered in the session actor and written when 64 KiB are pending, or by a timer 1 s after
  the first unwritten byte (AD-13), and on exit or shutdown. No timer runs while nothing is pending.
- **Cap**: when a flush leaves the file above `journal_cap_bytes`, the host rewrites it with its last ¾ of the cap
  (hysteresis: a full journal is not rewritten on every flush), atomically (§1), then advances `journal_start_seq` by
  the dropped length and rewrites `meta.json`.
- Exit is recorded only after the child has exited **and** the PTY reader has reached EOF (or 1 s after the exit
  when another process still holds the terminal open), so the journal holds every byte the host read.

## 7. Host start, restart and pruning

On start, for every `sessions/<id>/` whose name is a session id and whose `meta.json` is readable:

1. **Not `exited`** (`starting` or `running`): its PTY died with the previous host (AD-4). The host sets `state`
   `exited`, `exit_reason` `host_restarted`, `ended_at` = now, drops `exit_code`, sets `out_seq` =
   `journal_start_seq` + the size of `scrollback.log`, and rewrites `meta.json`. The journal is left untouched.
2. **`exited` and older than `retention_days`** (by `ended_at`, else `created_at`): the folder is removed.
3. Otherwise the session is kept and listed as it is.

Folders whose name is not a session id, or whose `meta.json` is unreadable, are left in place.

**Graceful shutdown** (host teardown): for each live session the host flushes the journal and writes `meta.json`
with `out_seq`, then closes the PTY master and sends `SIGHUP` to the child's process group, sends `SIGKILL` after 2 s
if the child is still alive, reaps it, and flushes and records any bytes read meanwhile. `meta.json` keeps `state`
`running` throughout. The next start then applies rule 1, the same as
after a crash, so a crash and a clean restart list sessions identically.
