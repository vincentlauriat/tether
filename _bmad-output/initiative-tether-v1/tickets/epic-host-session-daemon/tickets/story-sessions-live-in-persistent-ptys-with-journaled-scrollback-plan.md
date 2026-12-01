---
title: 'Sessions live in persistent PTYs with journaled scrollback'
type: feature
ticket: '4'
created: '2026-12-01'
status: built
baseline_revision: '7bfade384041f466512f551c762e454ebf722994'
route: full
route_source: auto
risk: high
review: quick
review_source: pinned
lenses_ran: [quick]
review_loop_iteration: 0
followup_review_recommended: true
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/tickets/story-sessions-live-in-persistent-ptys-with-journaled-scrollback.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
warnings: [oversized]
deferred:
  - summary: >-
      Crash between journal head-truncation rename and meta.json update leaves a stale journal_start_seq.
    evidence: |-
      JournalWriter.truncateHead renames then SessionActor.appendToJournal writes meta; a crash in between misattributes offsets on boot.
    location: >-
      Packages/TetherHost/Sources/TetherHost/Storage/JournalWriter.swift
    severity: medium
  - summary: >-
      Journal compaction runs blocking I/O inside SessionActor.ingest.
    evidence: |-
      At the 64 MiB cap every 16 MiB of output triggers a ~48 MiB pread/write/fsync on the cooperative pool, stalling write/tap/snapshot.
    location: >-
      Packages/TetherHost/Sources/TetherHost/Storage/JournalWriter.swift
    severity: medium
  - summary: >-
      Snapshot repaint does not restore normal-buffer contents behind an active alternate buffer.
    evidence: |-
      repaint() serializes only the active buffer; after the program leaves alt screen the client's normal buffer differs from the host's.
    location: >-
      Packages/TetherHost/Sources/TetherHost/Screen/SwiftTermScreenModel.swift
    severity: low
---

<intent-contract>

## Intent

**Problem:** TetherHost has no sessions yet: nothing spawns a PTY, numbers its output, journals it to disk, or lists sessions after a host restart. This is INV-1 ("sessions never die" without tmux) and story 1.4 (R4).

**Approach:** Add a `PTY/` layer (forkpty→execve, DispatchSourceRead → AsyncStream, process-exit source), a `SessionActor` per session owning the PTY, a TetherCore `OutputRing`, a `JournalWriter` and the `SwiftTermScreenModel`, a `SessionRegistry` actor over a `HostStorage` root, and the `docs/contracts/host-storage.md` contract. Plan checkpoint: pre-approved by the orchestrator (headless, 2026-12-01) for a plan following AD-4/7/13/14, `tsp-v1.md`, the story ACs and story 1.3's reuse notes.

## Boundaries & Constraints

**Always:**
- AD-14 fork path: argv, envp and the cwd C strings are built before `forkpty`; the child runs only async-signal-safe syscalls (signal reset, `sigprocmask`, `chdir`, `execve`, `_exit`) — SwiftTerm `Pty.swift` pattern, copied not imported. Master fd set close-on-exec under a process-wide spawn lock.
- `@unchecked Sendable` / `nonisolated(unsafe)` only under `Sources/TetherHost/PTY/`, each with a reason comment. Swift 6, warnings as errors.
- Only `Screen/SwiftTermScreenModel.swift` imports SwiftTerm — tests included (`check-boundaries.sh` scans tests). It exposes host-owned `Equatable` types only.
- Reuse TetherCore `OutputRing` for the ring. No new package or target dependency (SHA-256 via CryptoKit in tests).
- Child env carries `TETHER_SESSION_ID` (UUIDv7, lowercase) and `TERM=xterm-256color`.
- Files: dirs 0700, files 0600, JSON `snake_case`, ISO 8601 times in files, atomic writes for `meta.json`.

**Never:**
- No socket, TSP server, attach/replay to clients (story 1.5), no daemon boot wiring or writing `host.json` (1.6; this story only reads it with defaults), no soak script (1.10), no PTY survival across restarts (D-1).
- No wire change: `starting` stays host-internal; the wire keeps `running`/`exited`.
- Never log PTY content above `.debug`.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|---|---|---|---|
| Spawn + echo | `/bin/sh -l -c 'echo hello; cat'`, cwd = temp dir | phase starting→running; output has `hello`; written bytes echoed; `TETHER_SESSION_ID` in env | — |
| Bad command | nonexistent executable | create throws (or session exits 127 with reason `process_exited`) | typed error, no leaked fd |
| No reader, 20 MiB | `stty -opost; head -c 20971520 /dev/zero \| tr '\0' a` | head `out_seq` = 20971520, ring holds last 8 MiB (`oldestSeq` = head − 8 MiB), child exits 0 unblocked | — |
| Ring setting | 0, 1, 8, 64, 100 MiB | clamped to 1…64 MiB | — |
| Journal SHA | output gated on `read _` until a tap is attached | SHA-256 of tapped output == SHA of `scrollback.log` after timer flush, session still running | — |
| Journal cap | small cap (test), output > cap | file ≤ cap, `meta.json.journal_start_seq` advanced, file == output[start..<head] | — |
| Exit status | `exit 3` | phase exited, `exit_code` 3, reason `process_exited`, journal readable | signal death → 128+signo |
| Graceful restart | 2 running sessions, `shutdown()`, new registry same root | children reaped (not alive), both `exited(host_restarted)`, journals intact | SIGKILL after 2 s grace |
| Crash restart | meta left `running` + journal, no shutdown | new registry lists it `exited(host_restarted)` | — |
| Screen model | full-screen escape program in a real PTY | repaint at `snap_seq` == head, fed to fresh model → equal screen dump | — |
| Prune | exited older than retention vs younger | old folder removed, young kept, running untouched | — |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherCore/Resume/OutputRing.swift` -- reuse as-is (`append`, `headSeq`, `oldestSeq`, `bytes(from:)`).
- `Packages/TetherCore/Sources/TetherCore/Protocol/{SessionMessages,SessionStateName,ExitReason,WireID}.swift` -- `SessionInfo` is the outward listing shape; `WireID` has no UUIDv7 generator yet.
- `Packages/TetherHost/Sources/TetherHost/Screen/SwiftTermScreenModel.swift` -- extend; keep `defaultColumns/Rows`, `terminalOptions`.
- SwiftTerm 1.99.4 (`.build/checkouts/SwiftTerm`): `Terminal(delegate:options:)`, `feed(byteArray:)`, `resize`, `getCursorLocation`, `contentSnapshot(region: .history(maximumScrollbackRows: -1)).ansiRepresentation()` (contents only: host adds clear, alt-buffer, cursor), `Pty.swift` for the fork pattern.
- `Packages/TetherHost/Package.swift` -- do not change deps (gate expects exactly TetherTransport, SwiftTerm, NIOHTTP1).
- `Scripts/check-boundaries.sh`, `Scripts/tests/run-gate-tests.sh` -- gates.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherCore/Sources/TetherCore/Protocol/WireID.swift` (+ test in TetherCoreTests) -- add `WireID.makeV7(now:)` (RFC 9562 v7: 48-bit ms, version 7, variant 10, random rest) -- session ids; clients reuse it for `request_id`.
- [x] `Packages/TetherHost/Sources/TetherHost/PTY/PTYProcess.swift` -- spawn (argv, env, cwd, cols/rows), nonblocking master, `DispatchSourceRead` on a per-session serial queue → `AsyncStream<Data>` (finish on 0/EIO), process-exit source + `waitpid` → `ExitStatus`, `write`, `resize` (TIOCSWINSZ), `hangUp()` (close master + `kill(-pid, SIGHUP)`), fd closed once in the cancel handler.
- [x] `Packages/TetherHost/Sources/TetherHost/Storage/{HostStorage,HostSettings,SessionMeta,JournalWriter}.swift` -- root layout + 0700/0600, `host.json` read with defaults (`ring_bytes` 8 MiB clamped 1–64 MiB, `journal_cap_bytes` 64 MiB, `retention_days` 7), atomic meta, journal (flush on 64 KiB or interval; cap with head truncation), prune.
- [x] `Packages/TetherHost/Sources/TetherHost/Session/{SessionActor,SessionRegistry,SessionPhase}.swift` -- actors per AD-14; `create`, `list() -> [SessionInfo]`, `session(id)`, `shutdown()`, boot marking `hostRestarted` + prune; actor API: `write`, `resize`, `tap()` (live chunks with seq), `snapshot() -> (snapSeq, Data)`, `info`, `waitForExit()`.
- [x] `Packages/TetherHost/Sources/TetherHost/Screen/SwiftTermScreenModel.swift` -- headless `Terminal` + private delegate (ignore replies), `feed`, `resize`, `repaint()`, `screenDump()` returning a host `ScreenDump: Equatable` (rows of text + SGR per cell, cursor, alt-buffer flag).
- [x] `Packages/TetherHost/Tests/TetherHostTests/*` -- one test per matrix row; `.serialized` suite, `.timeLimit(.minutes(1))`, a `withRegistry {}` helper that always shuts down and deletes the temp root; reap before asserting death. 100 MiB burst behind `TETHER_LONG_TESTS=1`.
- [x] `docs/contracts/host-storage.md` -- layout contract: `host.json`, `devices.json`, `sessions/<id>/meta.json`, `scrollback.log`, `events.jsonl`, `metrics.jsonl`, modes, fields, flush/cap/prune rules; owners of not-yet-written files named (1.6, 1.9, 1.10, E03).
- [x] `ARCHITECTURE_EN.md` + `ARCHITECTURE.md` -- AD-13 row links `docs/contracts/host-storage.md` (EN and FR same change).

**Acceptance Criteria:**
- Given story 1.4 ACs 1–8, when `swift test --package-path Packages/TetherHost` runs, then each AC has a passing test against real PTY children and no child outlives the suite.
- Given `TETHER_LONG_TESTS=1`, when the 100 MiB burst runs once, then the journal tail checksum matches and the timing is recorded in Implementation Notes.

## Implementation Notes

- Implemented by a coding subagent from this plan (no bmad-build); verification below re-run in that session.
- Files: TetherCore `Protocol/WireID.swift` (`makeV7(now:)`, `makeV7(now:using:)`) + `Tests/TetherCoreTests/WireIDV7Tests.swift`; TetherHost `PTY/PTYProcess.swift`, `Storage/{HostStorage,HostSettings,SessionMeta,JournalWriter}.swift`, `Session/{SessionActor,SessionRegistry,SessionPhase,HostSessionError}.swift`, `Screen/SwiftTermScreenModel.swift` (extended: `ScreenDump`, `feed`, `resize`, `repaint`, `screenDump`); tests `TestSupport.swift`, `SessionTests.swift` (one `.serialized` parent suite, `.timeLimit(.minutes(1))`, nested suites per AC), `BurstTests.swift`; `docs/contracts/host-storage.md`; AD-13 row in `ARCHITECTURE_EN.md` + `ARCHITECTURE.md`. `Package.swift` unchanged.
- Decisions beyond the plan:
  - `HostSessionError` (one enum for PTY, storage and registry): `emptyCommand`, `executableNotFound` (checked before `forkpty`: `argv[0]` path or PATH lookup, so nothing is allocated), `invalidWorkingDirectory` (checked before fork; a failing `chdir` in the child is `_exit(126)`), `spawnFailed(errno)`, `sessionExited`, `registryClosed`, `storage(path, errno)`. A file that is executable but not loadable exits 127 with `process_exited`.
  - Child env = host env + `TERM=xterm-256color` + `TETHER_SESSION_ID`; argv runs as given (login-shell wrapping is 1.5's `SessionCreate` concern).
  - Writes to the master are queued on the PTY queue and retried every 5 ms on `EAGAIN`; `resize`/`hangUp`/`signal` run on that queue, signals are skipped once the child is reaped (no pid reuse).
  - `SessionActor.snapshot()` returns `ScreenSnapshot{snapSeq, cols, rows, repaint}`; `replay(from:)` and `ringWindow` expose the ring; `phaseHistory` records `starting`→`running` for the test.
  - Journal timer is one-shot (armed when bytes become pending), so an idle session runs no timer (AD-17 budget).
  - `ScreenDump` normalizes cells nothing shows in (unwritten, default background, no inverse/underline/strike) to `""` and trims trailing blanks.
  - Live sessions stay in the registry after exit (listed as exited); removal and `SessionKill` belong to later stories.
- 100 MiB burst (`TETHER_LONG_TESTS=1 ... --filter Burst`, debug build, 2026-12-01): 104 857 618 bytes (`READY\n`, the echoed gate newline, 100 MiB of base64, `\n`, `BURST-END\n`) produced and tapped in 3.94 s, journal settled 4.03 s after the gate opened; journal 54 488 075 bytes from `out_seq` 50 369 543 (head-truncated past the 64 MiB cap); SHA-256 of the journal equals the SHA-256 of the tapped tail. Test passed in 4.2 s (a first run before the READY gate: 4.23 s / 5.17 s, same result).
- Hardening after self-review: the exit source reaps with a blocking `waitpid` (it fires once, so a `WNOHANG` miss could hang a session); `shutdown()` of a child that already exited only closes the reader, so its real exit status is kept instead of `host_restarted`; `create` re-checks `closed` after its suspension point so a concurrent `shutdown()` cannot miss a session.
- Known limit for 1.5: the PTY output stream and every `tap()` stream buffer `.unbounded`; a stalled tap grows memory until it is dropped. 1.5 must detach slow taps or bound the policy (noted on 1.5).
- Verification: `swift test` TetherHost 23 tests / 11 suites pass in ~7 s (burst skipped without the env var); TetherCore 68 + 2, TetherClient 1, TetherUI 2 pass; `check-boundaries`, `check-licenses`, `check-telemetry` OK; `run-gate-tests.sh` 15 passed, 0 failed. Mutation check: an off-by-one cursor in `repaint()` fails both repaint test cases. After the suite, `ps` shows no leftover test child and no temp root remains.
- `tickets.py note` left on 1.5 with the attach seams (`tap`, `replay`, `snapshot`, `session(id)`; `starting` host-internal).

## Plan Change Log

## Review Triage Log

### 2026-12-01 — Review pass
- verdicts: 9 findings — high 0, medium 4, low 2, false 1, maybe-false 0 (+2 rejected low)
- findings:
  - `[low]` `[patch]` Relative argv[0]/PATH entry checked against host cwd but exec'd after chdir — fixed: `resolveExecutable(_:environment:cwd:)` resolves against the session cwd and execve gets the absolute path; test `relativeCommandResolvesAgainstSessionCwd`.
  - `[medium]` `[defer]` Crash between journal compaction rename and the immediate `writeMeta()` leaves a stale `journal_start_seq` — real but a sub-millisecond window (meta is written right after `truncateHead` in `appendToJournal`); a crash-safe fix needs a recovery design (deferred).
  - `[medium]` `[patch]` Shutdown hung up before flushing the journal (plan order reversed) — fixed: flush + `writeMeta()` before `hangUp()`; host-storage.md §7 aligned.
  - `[medium]` `[patch]` Repaint prefixed OSC 10/11/4 palette sequences overwriting client themes — fixed: snapshot rebuilt without palette/default colours; test asserts no OSC 4/10/11.
  - `[medium]` `[patch]` Repaint did not restore buffer/modes/margins — fixed: `?1049h/l`, scroll-region reset and DECSTBM, DECCKM, keypad, bracketed paste, cursor visibility, CUP; AC7 script sets them and `ScreenDump` compares them. Normal-buffer contents behind an active alt buffer remain unrestored (deferred).
  - `[low]` `[patch]` Live listing after shutdown carried an exit_code that the next boot drops — fixed: shutdown branch records `host_restarted` with no code.
  - `[medium]` `[defer]` Journal compaction (~48 MiB pread/write/fsync) runs inside the actor every 16 MiB at cap — real stall for interactive input once clients attach; move off-actor in 1.5 or a hardening story.
  - `[low]` `[reject]` One-primary-type-per-file and `TetherError` naming — `OutputChunk`/`ScreenSnapshot`/`ScreenDump` are small companions of the primary type; renaming `HostSessionError` would shadow TetherCore's `TetherError`; no named harm.
  - `[false]` `[reject]` Tracking files (CHANGES/TODOS/MEMORY) not updated — the orchestrator explicitly forbade touching them for this run.

## Design Notes

- Phases: `starting` (spawned, first read not yet seen or <1 event) → `running` → `exited`; `SessionInfo.state` maps starting→`running`. Exit is recorded only after process exit **and** reader EOF (1 s grace after exit, then cancel) so the journal holds every byte.
- `exit_code`: `WEXITSTATUS`, or 128+signo when signalled.
- Journal: pending buffer flushed at ≥64 KiB or by an actor timer (interval injectable, default 1 s). Past cap, rewrite keeping the last 3/4 of the cap (hysteresis, so a full journal is not rewritten on every flush), atomic rename, then meta `journal_start_seq` update. Invariant: file == output[journal_start_seq ..< journal_start_seq+size].
- `meta.json`: `session_id, argv, cwd, created_at, ended_at?, state (starting|running|exited), exit_reason?, exit_code?, journal_start_seq, out_seq, cols, rows`. On a crash `out_seq` = start + journal size.
- Shutdown (graceful teardown): flush journal, write meta, hang up, wait ≤2 s then SIGKILL and reap; meta stays `running` so the next boot applies the same rule as a crash.
- Injectable for tests: storage root, settings (ring, cap, retention), flush interval, clock.
- `tickets.py note` for 1.5: `SessionActor.tap()`/`snapshot()`/`OutputRing` are the attach seams; `starting` is host-internal.

## Verification

**Commands:**
- `swift test --package-path Packages/TetherHost` -- all pass, under ~2 min.
- `TETHER_LONG_TESTS=1 swift test --package-path Packages/TetherHost --filter Burst` -- passes once.
- `swift test --package-path Packages/TetherCore`, `.../TetherClient`, `.../TetherUI` -- all pass.
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh && Scripts/tests/run-gate-tests.sh` -- OK, 0 failed.

**Manual checks (if no CLI):**
- After the suite, `ps -axo pid,ppid,command` shows no leftover test child (`cat`, `sleep`, `head -c`) from the run.

## Auto Run Result

Status: built

- Summary: TetherHost now runs any command in a forkpty PTY owned by a `SessionActor` (TetherCore `OutputRing` ring, 1 s/64 KiB journal with 64 MiB head-truncating cap, headless SwiftTerm screen model with VT repaint), a `SessionRegistry` over a 0700 `HostStorage` root that marks leftover sessions `host_restarted` on boot and prunes exited ones past 7 days; `docs/contracts/host-storage.md` documents the layout.
- Files: `PTY/PTYProcess.swift` (spawn/read/exit/hangup), `Session/*` (actor, registry, phase, errors), `Storage/*` (storage, settings, meta, journal), `Screen/SwiftTermScreenModel.swift` (feed/repaint/dump), `TetherCore/Protocol/WireID.swift` (`makeV7`), tests (`SessionTests`, `BurstTests`, `TestSupport`, `WireIDV7Tests`), `docs/contracts/host-storage.md`, AD-13 links in `ARCHITECTURE_EN.md`/`ARCHITECTURE.md`.
- Review: 5 patches applied (2 low, 3 medium), 2 medium deferred + 1 low deferred (alt-buffer background), 2 rejected (naming conventions: no named harm; tracking files: forbidden by orchestrator).
- Follow-up review recommended: true — three medium patches (repaint mode restoration, OSC prefix removal, shutdown order) were verified only by the tests written with them; a second pass should check the repaint against a real `vi` session.
- Verification: `swift test` TetherHost 24 tests/11 suites pass (×2 runs), TetherCore 68+2, TetherClient 1, TetherUI 2; `TETHER_LONG_TESTS=1 --filter Burst` passes (104 857 618 bytes in ~4.9 s, journal tail SHA matches from out_seq 50 407 431); check-boundaries/licenses/telemetry OK; gate self-test 15 passed 0 failed; no leftover test children.
- Main-session fix: the burst test raced `READY` against `tap()` (startSeq 6); it now seeds the bytes before `startSeq` from the ring.
- Residual risks: deferred items above; unbounded tap/AsyncStream buffers (noted for 1.5); child inherits full host environment.
