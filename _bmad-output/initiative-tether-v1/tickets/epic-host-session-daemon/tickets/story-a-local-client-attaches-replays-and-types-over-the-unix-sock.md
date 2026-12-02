---
id: 5
type: story
title: "A local client attaches, replays and types over the Unix-socket TSP"
parent: epic-host-session-daemon
covers: [R5, R10]
after: [4]
refined: true
hitl: false
risk: high
---

# A local client attaches, replays and types over the Unix-socket TSP

## Description

tetherd serves TSP on its Unix socket to same-uid peers and TetherClient's HostConnection uses it to create, list, attach, replay or snapshot, type into, resize and kill sessions without losing or duplicating a byte.

This makes the Mac UI a TSP client like the iPhone will be (AD-3), and proves resume semantics (AD-7) before the network exists.

## Requirements

1. **Only the same user connects** (R5)
   **Given** tetherd's socket at `~/Library/Application Support/Tether/tetherd.sock` (a temp path in tests)
   **When** a peer connects
   **Then** the socket is mode 0600, a peer whose `getpeereid` uid differs is closed before any frame, and a same-uid peer is treated as the local Device `local`.

2. **Hello and session list** (R5)
   **Given** a host with two sessions
   **When** HostConnection sends `Hello`
   **Then** it receives `Welcome` with both sessions, and later `SessionUpdate` deltas when a session's state or title changes.

3. **Create and kill** (R5)
   **Given** a connected local client
   **When** it sends `SessionCreate` for a shell in a cwd, then `SessionKill`
   **Then** `SessionCreated` returns the new id, and after kill the session receives SIGHUP, then SIGKILL after 5 s if still alive, and becomes `exited`.

4. **Reattach replays exactly what was missed** (R5)
   **Given** a client attached at `out_seq` F that detaches while the session keeps producing output
   **When** it reattaches with `Attach{from_out_seq: F}`
   **Then** it receives `Replay` and then live `Output`, and the bytes it renders from F onward equal the journal's bytes from F.

5. **Reattach past the ring gets a snapshot** (R5)
   **Given** a client whose offset is older than the ring
   **When** it reattaches
   **Then** it receives `SnapshotBegin`/`SnapshotChunk`/`SnapshotEnd` from the headless ScreenModel at `snap_seq`, then `Replay` from `snap_seq`, and its rendered screen equals the host's screen.

6. **No keystroke twice** (R5)
   **Given** a client that resends unacked `Input` after a reconnect
   **When** the host receives chunks it already applied
   **Then** it applies each byte once and answers `InputAck` with the highest applied `in_seq`.

7. **Resize from the attached client** (R5)
   **Given** a single attached client
   **When** it sends `Resize` to 120×40
   **Then** the PTY reports 120×40 (`stty size` in the session prints `40 120`).

8. **Approvals never wait behind bulk** (R5)
   **Given** a client receiving a large Replay
   **When** a control frame is queued mid-replay
   **Then** the client receives it after at most one further 64 KiB bulk chunk.

9. **Resume is measured** (R5, R10)
   **Given** a reattach
   **When** it completes
   **Then** the host records `resume.start` and `first.frame` as `os_signpost` intervals and one line in `metrics.jsonl` (OKR-2 instrumentation, host side).

## Boundaries

- Multi-client size arbitration is out (initiative Source conflict AD-8 vs UXQ-4).
- No TCP or TLS here (story 8); `host.*` control messages are accepted on this socket only.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, section Requirements (R5)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-3, AD-6, AD-7, AD-8, AD-14, Design paradigm telemetry hooks)
- contract — docs/protocol/tsp-v1.md (written by story 3)

## Notes

- Verify commands: `swift test --package-path Packages/TetherHost` and `swift test --package-path Packages/TetherClient` (in-process server and client).
- Risk high: resume correctness is OKR-1/OKR-2. Extra check: run criterion 4 in a loop of 100 random detach points with no mismatch.
- Story 1.3 built TetherCore FrameDecoder (every error terminal: close the connection), LaneQueue, InputCursor and VersionNegotiation; seed InputCursor from Attach/Hello in_next per docs/protocol/tsp-v1.md section 8.
- Story 1.4 attach seams: SessionRegistry.session(id) -> SessionActor; SessionActor.tap() returns (startSeq, AsyncStream<OutputChunk>) of live output with out_seq, replay(from:) reads the OutputRing (nil = fell out, snapshot), snapshot() returns ScreenSnapshot{snapSeq = ring head, cols, rows, repaint}, write/resize, info -> SessionInfo; 'starting' is host-internal and maps to 'running' on the wire. Layout: docs/contracts/host-storage.md (tetherd.sock listed there for 1.5).
- Story 1.4 limit: the PTY output AsyncStream and every SessionActor.tap() stream use .unbounded buffering, so a stalled client holding a tap grows host memory without limit; 1.5 must detach or drop slow taps (or bound the policy) and re-attach them via replay/snapshot.
