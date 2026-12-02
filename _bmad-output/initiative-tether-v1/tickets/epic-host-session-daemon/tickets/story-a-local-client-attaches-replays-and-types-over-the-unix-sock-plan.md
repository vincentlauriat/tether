---
title: 'A local client attaches, replays and types over the Unix-socket TSP'
type: feature
ticket: '5'
created: '2026-12-01'
status: done
baseline_revision: '1fcf3f970d3ceb91420632ae6041349409579012'
route: full
route_source: auto
risk: high
review: 'self-review (resumed run)'
review_source: ''
lenses_ran: []
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/tickets/story-a-local-client-attaches-replays-and-types-over-the-unix-sock.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
  - '{project-root}/docs/contracts/host-storage.md'
warnings: [oversized]
deferred: []
---

<intent-contract>

## Intent

**Problem:** tetherd has sessions (1.4) and a codec (1.3) but no server: nothing listens on `tetherd.sock`, and `HostConnection` is a placeholder. R5 needs a same-uid local client to create, list, attach, replay/snapshot, type, resize and kill sessions with no lost or doubled byte (AD-3, AD-7), and R10 needs host-side resume metrics.

**Approach:** A Unix-socket transport in TetherTransport (listener with `getpeereid` + client dial), a host `TSPServer` with one `ConnectionActor` per peer (LaneQueue writer, decoder reader, pull-based attachments over the session ring), session-side input cursors per device, kill, title/state deltas, resume signposts + `metrics.jsonl`; a real `HostConnection` actor in TetherClient. Plan checkpoint pre-approved by the orchestrator (headless, 2026-12-01) for a plan consistent with AD-3/6/7/14, `tsp-v1.md` and `host-storage.md`.

## Boundaries & Constraints

**Always:**
- Swift 6, warnings as errors. `@unchecked Sendable` only under `TetherHost/PTY` or `TetherTransport`, each with a reason.
- Every `FrameDecoder` error is terminal: send `Error{code, fatal: true}` when sendable, then close. Same on the client (close, no Error needed).
- Writer writes exactly one dequeued frame at a time (never batches frames into one write); bulk enters the queue already chunked to 64 KiB.
- Socket: path ≤ 104 bytes (`sun_path`); unlink an existing path only if `S_ISSOCK`; bind → `chmod 0600` → listen; `SO_NOSIGPIPE` on accepted and client fds; non-blocking fds with EAGAIN handling; unlink on stop. Uid mismatch → close before reading or writing any byte.
- Input cursor lives on the session keyed by device id (`local`), so it survives reconnects; seeding per tsp-v1 §8.
- Attach decision and live start offset computed in one SessionActor turn.
- Tests: real Unix socket, real PTY, `TetherClient.HostConnection`, short socket path under `/tmp`, deterministic (seeded RNG), every process reaped and socket file removed.

**Never:**
- No TCP/TLS, Bonjour or pairing (story 1.8/1.9). No `host.*` handlers (1.6): host.* frames are accepted on this socket and ignored with a debug log, no invented error code.
- No tetherd executable, LaunchAgent or menu bar (1.6). No multi-client size arbitration / `size_owner` (AD-8 vs UXQ-4). No event ring (E03): `Welcome.ev_seq` = 0.
- No attach to sessions of a previous host instance (journal-only): `session.not_found`.
- Never import TetherClient from TetherHost *Sources*; no xcodebuild; never touch Xcode settings.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected | Error handling |
|---|---|---|---|
| Foreign uid | listener `allowedUID` ≠ peer uid | peer closed, 0 bytes sent | log `.notice`, no frame |
| Hello first | any other first frame | — | `Error(auth.unauthorized, fatal)` + close |
| Bad version | `proto_min`>1 | — | `Error(proto.incompatible, fatal)` + close |
| Oversized / malformed frame | length > 1 MiB, bad JSON | — | `Error(frame.too_large / payload.malformed, fatal)` + close |
| Unknown session | Attach/Input/Resize/Kill/Detach | — | `Error(session.not_found, ref: id)`, non-fatal |
| Attach F in ring | oldest ≤ F ≤ H | `InputAck`, Replay F..<H (≥ 1 frame, empty if F = H), live Output from H | — |
| Attach F outside | F < oldest or F > H | `InputAck`, SnapshotBegin/Chunks/End at snap_seq, Replay (empty) from snap_seq, live Output | — |
| Slow client | bulk backlog > window | attachment pauses; resumes from its next seq via ring (or snapshot if it fell out) | no unbounded growth |
| Input resend | chunks below host cursor | applied once; `InputAck{in_next}` after every Input | gap → `InputAck` re-announce |
| Kill | `SessionKill` | SIGHUP to group; SIGKILL after grace (5 s default) if alive; `exited`, `exit_reason killed` (wire + meta.json) | — |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherTransport/` -- add `UnixSocket.swift` (`UnixSocketConnection`: fd, async `read() -> Data?` (nil = EOF), async `write(Data)` all-or-throw, `close()`, `peerUID`; `UnixSocketListener(path:allowedUID:)` → `AsyncStream<UnixSocketConnection>` of accepted, uid-checked peers; `UnixSocketConnection.connect(path:)`). Darwin + DispatchSource; `@unchecked Sendable` with a lock. Keep `TransportIdentity`.
- `Packages/TetherCore/Sources/TetherCore/` -- reuse as is: `FrameDecoder`, `LaneQueue`, `DataChunker`, `InputCursor`, `VersionNegotiation`, `OutputRing`/`ReplayDecision`, all messages, `TetherError.wireCode/isFatal`. Do not change wire types.
- `Packages/TetherHost/Sources/TetherHost/Session/SessionActor.swift` -- add: `attachStart(from:) -> AttachStart` (enum replay(bytes, from) / snapshot(ScreenSnapshot), plus `liveFrom` = head, one turn); `waitForOutput(beyond:) async -> Bool` (false once finalized); `acceptInput(device:seq:bytes:) -> (InputDecision, inNext)` writing applied bytes; `inputCursor(device:seed:) -> UInt64` (seed only if absent); `kill(grace:)` (SIGHUP group, keep reading, SIGKILL after grace, reason `.killed`); title from screen; change callback → registry. Bound `tap()` (`.bufferingOldest`, finish+remove a tap whose yield is `.dropped`); BurstTests must still pass.
- `Packages/TetherHost/Sources/TetherHost/PTY/PTYProcess.swift` -- `signal(_:)` already exists; add nothing unless kill needs a non-closing hang-up.
- `Packages/TetherHost/Sources/TetherHost/Screen/SwiftTermScreenModel.swift` -- `ReplySink.setTerminalTitle` → `title: String?` exposed.
- `Packages/TetherHost/Sources/TetherHost/Session/SessionRegistry.swift` -- `updates: AsyncStream<SessionUpdate>` (state/title/size deltas), `killGrace` init param (default 5 s), `info(id)`.
- `Packages/TetherHost/Sources/TetherHost/Server/` (new) -- `TSPServer` (actor: listener, connections, broadcast of updates and new-session `SessionList`; config: socketPath default `storage.root/tetherd.sock`, hostID, hostVersion, `allowedUID` default `getuid()`, `launch: ([String]) -> [String]` default login-shell wrapper `[$SHELL, "-l", "-c", "exec \"$@\"", "tether"] + argv`, `[$SHELL, "-l"]` when empty), `ConnectionActor` (reader, writer, attachments, resume tracking, test counters), `ResumeMetrics` (OSSignposter `resume` interval begun at `resume.start` = Attach/Hello.resume handled, ended at `first.frame` = first Replay/SnapshotBegin of that resume written; appends one JSON line to `<root>/metrics.jsonl`, file 0600 O_APPEND).
- `Packages/TetherHost/Package.swift` -- `.package(path: "../TetherClient")`, test target only depends on `TetherClient` product.
- `Packages/TetherClient/Sources/TetherClient/HostConnection.swift` -- real actor: `connect(socketPath:resume)` (Hello→Welcome), `events: AsyncStream<ClientEvent>`, `createSession`, `kill`, `attach(from:)`, `detach`, `send(input:)` (in_seq, unacked buffer, drop on InputAck), `resize`, `disconnect()`, `reconnect()` (Hello.resume with out_ack/in_next per attached session, resend unacked after InputAck), Ack every 250 ms or 256 KiB, `renderedOffset(session)`. Keep `port` / `transportIdentity`.
- `Scripts/check-boundaries.sh` -- import rule: allow `TetherClient` under `Packages/TetherHost/Tests/` only. Manifest: fileSystem deps already `continue`; `EXPECTED_TARGET_DEPS` (unchanged): TetherHost→{TetherCore:TetherTransport, SwiftTerm:SwiftTerm, swift-nio:NIOHTTP1}, TetherClient→{TetherCore:TetherTransport}; test targets are skipped (`kind != regular`).
- `Scripts/tests/run-gate-tests.sh` -- fixture: a TetherHost *Sources* file importing TetherClient must still fail.
- `docs/contracts/host-storage.md` -- §2 socket details (1.5), §4 the `resume` metrics line fields.
- `docs/protocol/tsp-v1.md` -- §8/§9: Replay always ≥ 1 frame (empty marker), host.* ignored until 1.6, kill grace — only if behaviour is not already stated.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherCore/Sources/TetherTransport/UnixSocket.swift` + `Tests/TetherTransportTests/UnixSocketTests.swift` -- listener/connection; tests: 0600 mode, uid mismatch closes with 0 bytes, stale socket replaced, regular file at path refused, path > 104 refused, round trip of 4 MiB.
- [x] `TetherHost` Session/Screen changes above + SessionTests additions (kill + trap HUP with short grace, default grace = 5 s, title update, tap overflow drops the tap).
- [x] `TetherHost/Server/*` -- server, connection, metrics.
- [x] `TetherClient/HostConnection.swift` + `HostConnectionTests` (fake host on a Unix socket using TetherTransport + TetherCore: Hello fields, reconnect resume cursors, resend of unacked input, close on malformed frame).
- [x] `TetherHost/Tests/TetherHostTests/LocalAttachTests.swift` -- end-to-end, one test per story criterion 1–9 plus the 100-iteration seeded random detach loop (mix of Detach/Attach and disconnect/Hello.resume), comparing client bytes from F with `scrollback.log` bytes from F after flush; snapshot test renders client repaint+replay in a `SwiftTermScreenModel` and compares `screenDump()` with the host's `screenState()`; criterion 8 asserts the host counter (bulk frames started between enqueue and write of a control frame) ≤ 1 during a ≥ 4 MiB replay, and that the control frame reaches the client before the replay ends.
- [x] Gate script + fixture, docs.

**Acceptance Criteria:**
- Given the nine story requirements, when `swift test --package-path Packages/TetherHost` runs, then each has a passing test over a real socket, PTY and `HostConnection`, and the 100-point detach loop finds no mismatch.
- Given the change, when the four `swift test` runs, `Scripts/check-*.sh` and `Scripts/tests/run-gate-tests.sh` run, then all pass with no warnings, and no test leaves a child process or socket file behind.

## Implementation Notes

## Plan Change Log

## Review Triage Log

Resumed run (the first implementer's session ended before verification). Review of the full diff since 1fcf3f9:

- FIXED (build) — the test target did not compile: `withServer` result unused in `createFailureIsAFatalInternalError` (added `@discardableResult` to both `withServer` helpers) and `Zip2Sequence.firstIndex` in the 100-point loop (now `enumerated().first`).
- FIXED (real defect) — descriptor inheritance race: Darwin has no `accept4`/`SOCK_CLOEXEC`, so a socket from `socket()`/`accept()` was briefly open without `FD_CLOEXEC` while another thread could `forkpty` a session child, which would then hold the client socket (no EOF on host close) or the listener. Added `TetherTransport.DescriptorCreationLock.shared`; socket creation, `accept` + `FD_CLOEXEC`, and `PTYProcess.spawn`'s `forkpty` + master `FD_CLOEXEC` all run under it (replaces PTYProcess's private `spawnLock`).
- CHECKED OK — uid mismatch closes before any byte (accept path, `getpeereid` before configure/yield); every `FrameDecoder` error is terminal on host (`Error{fatal}` then close, 2 s grace) and client (close); writer writes one frame per write; attachment pull loop bounded by the 256 KiB window, taps bounded (`.bufferingOldest`, dropped tap finished); attach decision + live offset in one SessionActor turn; generation check stops stale attachments; output waiters resume on cancel and finalize.
- DEFERRED — control lane is unbounded: a peer that floods `Input` without reading grows the `InputAck` queue (same-uid only; revisit with TCP in 1.8). `TSPServer.start()` after `stop()` gets no `SessionUpdate`s (the registry's single-consumer stream ended with the first consumer); tetherd (1.6) starts once. `HostConnection.attach(from:)` with an explicit `from` below frames still in flight from the previous attachment would count a gap; the default (rendered offset) path is safe.

## Design Notes

- Attachment = pull loop: `next = liveFrom`; `while await session.waitForOutput(beyond: next)` → `session.replay(from: next)` (nil → snapshot path again) → enqueue ≤ 256 KiB as `Output` frames → await bulk backlog of this connection < 256 KiB. The ring is the buffer, so a stalled client costs no host memory beyond the ring and one window. Initial replay bytes (≤ ring) are enqueued window by window too.
- Replay always emits at least one frame (an empty one when nothing is missed): it tells the client resume is done and marks `first.frame`.
- Process rules for this run: do not commit or push; do not edit COMMANDS.md, CHANGES.md, TODOS.md, MEMORY.md or PLAN.md; never run xcodebuild or touch Xcode settings (an app build is pending an owner plugin-trust action); no Co-Authored-By trailers anywhere.
- `starting` maps to `running`; SessionUpdate deltas on running→exited (with exit_reason/code), title, resize.

## Verification

**Commands:**
- `swift test --package-path Packages/TetherCore` -- pass
- `swift test --package-path Packages/TetherHost` -- pass (includes LocalAttachTests, 100-loop)
- `swift test --package-path Packages/TetherClient` -- pass
- `swift test --package-path Packages/TetherUI` -- pass
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh && Scripts/tests/run-gate-tests.sh` -- all pass
- `pgrep -f tether-` and `ls /tmp/tth-*` after tests -- nothing left

## Auto Run Result

- Status: done (2026-12-01, resumed headless run).
- `swift test --package-path Packages/TetherHost` — 48 tests in 13 suites passed (run twice: 20.9 s, 45.6 s), incl. one test per criterion 1–9 and the 100-point seeded detach loop.
- `swift test` TetherCore 68 passed, TetherClient 7 passed, TetherUI 2 passed; no warnings (warnings as errors).
- `Scripts/check-boundaries.sh`, `check-licenses.sh`, `check-telemetry.sh` OK; `Scripts/tests/run-gate-tests.sh` 16 passed, 0 failed (incl. "TetherHost sources import TetherClient" must fail).
- After tests: no `/tmp/tth-*` socket left, no test child process left.
- Deviation (approved): TetherClient is a test-only dependency of TetherHostTests.
