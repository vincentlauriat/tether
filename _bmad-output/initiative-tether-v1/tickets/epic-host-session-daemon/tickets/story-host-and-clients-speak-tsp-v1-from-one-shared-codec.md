---
id: 3
type: story
title: "Host and clients speak TSP v1 from one shared codec"
parent: epic-host-session-daemon
covers: [R3]
after: [1]
refined: true
hitl: false
risk: medium
plan_checkpoint: true
---

# Host and clients speak TSP v1 from one shared codec

## Description

The TSP v1 wire spec is written and TetherCore encodes and decodes every v1 frame, with the out_seq ring, replay-window and input-dedupe math, proven by round-trip and fuzz tests.

This is the one contract both the host (stories 4, 5, 8) and every client (story 7, E02) build on. The spec writes down the field lists and type codes the spine deferred (D-3); a person reviews it at the plan checkpoint before code lands.

## Requirements

1. **Canonical spec exists** (R3)
   **Given** the spine's AD-6 catalogue
   **When** `docs/protocol/tsp-v1.md` is read
   **Then** it gives every v1 message (Hello, Welcome, Error, Ping, Pong, SessionList, SessionUpdate, SessionCreate, SessionCreated, SessionKill, Attach, Detach, Replay, SnapshotBegin, SnapshotChunk, SnapshotEnd, Output, Ack, Input, InputAck, Resize, Event, ApprovalRequest, ApprovalAnswer, ApprovalResolved, PushRegister, PairComplete, `host.*`) with a numeric type code, direction, lane and field list
   **And** it states the error codes, the must-ignore rule and the N / N−1 major-version rule.

2. **Frames round-trip** (R3)
   **Given** any v1 message value
   **When** it is encoded and decoded by TetherCore
   **Then** the decoded value equals the original, with control frames as `snake_case` JSON and data frames (Output, Input, Replay, SnapshotChunk) as the binary header `sessionID(16) | seq(u64 BE)` plus raw bytes.

3. **Malformed and oversized input fails safely** (R3)
   **Given** fuzzed byte streams and a frame whose length exceeds 1 MiB
   **When** the decoder reads them
   **Then** it never crashes, returns a typed error, and reports `frameTooLarge` for the oversized frame; data payloads above 64 KiB are refused by the encoder.

4. **Unknown things are ignored** (R3)
   **Given** a frame with an unknown type code or unknown JSON keys
   **When** it is decoded
   **Then** the unknown type is skipped and unknown keys are ignored without error.

5. **Version negotiation** (R3)
   **Given** client `proto_min`/`proto_max` and host-supported majors
   **When** TetherCore's negotiation runs
   **Then** it picks the highest common major, or returns `incompatible` when there is none.

6. **Replay window math** (R3)
   **Given** a ring of capacity N holding bytes up to `out_seq` H
   **When** a client asks to attach from offset F
   **Then** the math answers "replay from F" when `H − N ≤ F ≤ H`, and "snapshot needed" when F is older than the ring.

7. **Input dedupe math** (R3)
   **Given** a per (device, session) `last_applied` cursor
   **When** input chunks arrive with `in_seq` values including repeats and overlaps
   **Then** only bytes after `last_applied` are applied, each exactly once.

8. **Lane priority** (R3)
   **Given** a send queue holding bulk Output chunks and then an ApprovalRequest
   **When** it is drained
   **Then** the ApprovalRequest leaves before any further bulk chunk, so at most one 64 KiB chunk precedes it.

## Boundaries

- No sockets or I/O in TetherCore (spine module table).
- Spine wire conventions stay as written: UUIDv7 ids, Unix-ms times, omitted optionals.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, section Requirements (R3)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-6, AD-7, AD-14, Consistency conventions, Contract index)

## Notes

- Verify commands: `swift test --package-path Packages/TetherCore`.
- Risk medium: every later story depends on the spec; the plan checkpoint is the extra check.
