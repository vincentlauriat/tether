---
id: 4
type: story
title: "Sessions live in persistent PTYs with journaled scrollback"
parent: epic-host-session-daemon
covers: [R4]
after: [3]
refined: true
hitl: false
risk: high
plan_checkpoint: true
---

# Sessions live in persistent PTYs with journaled scrollback

## Description

TetherHost launches any command in a native PTY owned by a SessionActor with an 8 MiB ring and an on-disk scrollback journal; the session outlives readers, and after a host restart it is listed as exited(hostRestarted) with its journal intact.

This is the core of "sessions never die" without tmux (INV-1). It also writes the host on-disk layout contract the spine assigns to E01.

## Requirements

1. **Any command runs in a PTY** (R4)
   **Given** a host with no tmux, screen or mosh installed
   **When** TetherHost creates a session for `/bin/sh -l -c 'echo hello; cat'` in a given cwd
   **Then** the session moves from `starting` to `running`, its output contains `hello`, and bytes written to it are echoed back by `cat`
   **And** the child's environment carries `TETHER_SESSION_ID` (the session's UUIDv7).

2. **Output is numbered and kept** (R4)
   **Given** a running session producing output with no reader attached
   **When** 20 MiB of output is produced
   **Then** every byte has a monotonic `out_seq` from 0, the ring keeps the last 8 MiB (setting range 1–64 MiB), and nothing blocks the child.

3. **Journal matches output** (R4)
   **Given** the same session
   **When** the SHA-256 of all PTY output is compared with `sessions/<id>/scrollback.log` after the 1 s flush
   **Then** they match, and `meta.json` records the journal's starting `out_seq`
   **And** past the 64 MiB cap the journal truncates from the head and updates that starting offset.

4. **Exit is recorded** (R4)
   **Given** a session whose command exits with status 3
   **When** the host observes the exit
   **Then** the session is `exited` with status 3 and its journal stays readable.

5. **Host restart ends sessions cleanly** (R4)
   **Given** two running sessions
   **When** the TetherHost instance is torn down and a new one starts on the same storage root
   **Then** both children have ended (SIGHUP), both are listed as `exited(reason: hostRestarted)`, and 100% of their journaled scrollback is readable.

6. **Storage is private and documented** (R4)
   **Given** the host root `~/Library/Application Support/Tether/` (a temp root in tests)
   **When** sessions are created
   **Then** directories are mode 0700, the layout matches `docs/contracts/host-storage.md`, and that file documents `host.json`, `devices.json`, `sessions/<id>/meta.json`, `scrollback.log`, `events.jsonl` and `metrics.jsonl`.

7. **Host keeps a screen model** (R4)
   **Given** a session running a full-screen program (for example `top -l 0` or `vi`)
   **When** its output is fed to the headless `SwiftTermScreenModel` inside the SessionActor
   **Then** the model can produce a VT repaint at a known `snap_seq` that, fed to a fresh terminal, reproduces the host's current screen (used by story 5's snapshot).

8. **Old exited sessions are pruned** (R4)
   **Given** an exited session older than the retention setting (default 7 days)
   **When** the host starts
   **Then** its folder is removed and younger ones are kept.

## Boundaries

- No socket, protocol server or UI here (story 5 and later).
- Fork/exec follows AD-14: argv and envp prepared before `forkpty`, only `execve` in the child.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, section Requirements (R4)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-4, AD-7, AD-13, AD-14, Contract index host-storage)

## Notes

- Verify commands: `swift test --package-path Packages/TetherHost`.
- Risk high: data loss here breaks OKR-1. Extra check beyond the criteria: run criterion 3 with a 100 MiB burst and confirm the checksum still matches.
- Story 1.3 built TetherCore OutputRing (out_seq ring, ReplayDecision) and DataChunker: reuse them for the 8 MiB session ring instead of a new ring; spec docs/protocol/tsp-v1.md.
