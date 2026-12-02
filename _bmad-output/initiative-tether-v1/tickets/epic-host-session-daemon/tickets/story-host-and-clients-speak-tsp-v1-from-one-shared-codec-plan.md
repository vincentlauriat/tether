---
title: 'Host and clients speak TSP v1 from one shared codec'
type: feature
ticket: '3'
created: '2026-12-01'
status: done
baseline_revision: 'b013dde797309f66e5ec1aee5941e02097c9077f'
route: full
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/tickets/story-host-and-clients-speak-tsp-v1-from-one-shared-codec.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md'
warnings: [oversized]
deferred: []
---

<intent-contract>

## Intent

**Problem:** Host (stories 1.4, 1.5, 1.8) and clients (1.7, E02) have no shared wire contract: the spine (AD-6, AD-7) fixes framing, lanes and resume semantics but defers field lists and type codes (D-3), and TetherCore has no codec.

**Approach:** Write the canonical spec `docs/protocol/tsp-v1.md` and implement, in pure TetherCore (no I/O), the frame codec for every v1 message, version negotiation, the `OutputRing` (out_seq ring) with replay-window math, the input-dedupe cursor and the three-lane send queue, proven by round-trip, must-ignore, boundary and seeded fuzz tests.

**Plan checkpoint approval:** 2026-12-01, approved by the orchestrator acting as the reviewing person under the owner's delegated headless authority, on the basis that the plan follows arch spine AD-6/AD-7/AD-8 and the story's eight requirements. Recorded here; no further human halt.

## Boundaries & Constraints

**Always:**
- TetherCore imports only Foundation (and CryptoKit if ever needed). No sockets, files, actors or `@unchecked Sendable`. All public types `Sendable` and `Equatable`.
- Wire conventions: control frames are UTF-8 JSON with explicit `CodingKeys` in `snake_case`; optionals omitted (`encodeIfPresent`); unknown keys ignored; ids are lowercase canonical UUID strings in JSON and 16 raw bytes in binary headers (no UUID-version validation on decode); times are `Int64` Unix ms; binary blobs in JSON (nonce, proof) are base64url without padding, hand-coded, never `Data`'s default base64.
- Framing: `length u32 BE | type u16 BE | payload`; `length` counts type+payload, `2 ≤ length ≤ 1_048_576`. Data frames (`Output`, `Replay`, `SnapshotChunk`, `Input`): `session_id 16 | seq u64 BE | bytes`, bytes ≤ 65_536; the encoder refuses more (`payloadTooLarge`), the decoder treats more as malformed.
- Errors: one `TetherError` enum in TetherCore (`frameTooLarge`, `malformedFrame`, `malformedPayload`, `payloadTooLarge`, `incompatible`, …) with a `wireCode` mapping to dotted codes; codec APIs use typed throws and map every `DecodingError` inside the codec.
- Arithmetic on wire-supplied `u64` values is overflow-safe (saturating / `addingReportingOverflow`): fuzz input must never trap.
- `JSONEncoder`/`JSONDecoder` built per call, never stored in a global or static.
- Swift 6 language mode, warnings as errors (already set in `Package.swift`).

**Never:**
- `xcodebuild`, `Scripts/test-ios.sh`, Xcode defaults or plugin-trust changes.
- Sockets, connection actors, PTYs or the TetherHost ring/journal wiring — 1.4 (PTY sessions, consumes `OutputRing`), 1.5 (Unix socket, consumes `InputCursor` and `LaneQueue`), 1.8 (mTLS listener), 1.9 (pairing flow and `docs/protocol/pairing-v1.md`), 1.6 (host.* handlers).
- A UUIDv7 generator, the approval state machine, AgentState folding (E03).
- Editing story/epic/ticket files by hand; editing `COMMANDS.md`, `CHANGES.md`, `TODOS.md`, `MEMORY.md`, `PLAN.md`; pushing; a Co-Authored-By trailer.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----------|--------------|---------------------------|----------------|
| Round-trip | every `MessageType` sample | decode(encode(m)) == m; split byte-by-byte through `FrameDecoder` also equal | — |
| Oversized header | header `length = 1 MiB + 1`, no payload yet | throws at once | `frameTooLarge` |
| Too short | `length < 2`, data frame < 24 bytes, bad JSON | typed error | `malformedFrame` / `malformedPayload` |
| Unknown type | unknown code, then a known frame | unknown skipped (exactly `length` bytes consumed), known decoded | no error |
| Unknown keys | known JSON + extra keys | decodes equal to value without them | no error |
| Negotiation | client [1,1] host [1]; [2,3] host [1]; min>max | 1; incompatible; incompatible | `incompatible` |
| Replay window | N, H, F = H−N, H−N−1, H, H>F≥0 with H<N, F>H | replay, snapshot, replay(empty), replay, snapshot | — |
| Input dedupe | next=5; chunks at 0..4 dup, 3..7 overlap, 5.., gap at 9, seq near UInt64.max | apply only new bytes once; gap leaves cursor | `.gap` result, no trap |
| Lanes | 10 bulk queued, 1 dequeued, then ApprovalRequest | next dequeue is ApprovalRequest | — |

</intent-contract>

## Code Map

- `Packages/TetherCore/Package.swift` -- targets already strict; no change expected (Foundation only).
- `Packages/TetherCore/Sources/TetherCore/TetherConstants.swift` -- existing; keep. Reuse its naming/doc style.
- `Packages/TetherCore/Tests/TetherCoreTests/` -- Swift Testing (`import Testing`, `@Suite`, `@Test`, `#expect`), `@testable import TetherCore`.
- `Scripts/check-boundaries.sh` -- fails if TetherCore imports anything but Foundation/CryptoKit.
- `ARCHITECTURE_EN.md` line ~55 (AD-6 row) and its FR mirror `ARCHITECTURE.md` -- add a pointer to `docs/protocol/tsp-v1.md`.

## Tasks & Acceptance

**Execution:**
- [x] `docs/protocol/tsp-v1.md` -- canonical spec: framing, data header, every message (table: name, code, direction, lane, encoding, fields with type/required), error codes, must-ignore, N/N−1, resume semantics (out_ack exclusive offset, in_next), lane decisions -- AC1.
- [x] `Sources/TetherCore/Protocol/` -- `MessageType.swift` (u16 codes, `CaseIterable`, direction, lane, isData), `TetherError.swift`, `WireID.swift` (UUID wrapper, lowercase JSON), `JSONValue.swift`, `Base64URL.swift`, payload structs grouped by area (`ConnectionMessages`, `SessionMessages`, `StreamMessages`, `AgentMessages`, `HostMessages`), `TSPMessage.swift` (enum + encode/decode), `FrameDecoder.swift` (streaming), `VersionNegotiation.swift`, `LaneQueue.swift`, `DataChunker` (split bytes into ≤64 KiB frames) -- AC2–5, AC8.
- [x] `Sources/TetherCore/Resume/` -- `OutputRing.swift` (capacity, append, `headSeq`, `oldestSeq`, `bytes(from:)`, `ReplayDecision`), `InputCursor.swift` (`nextInSeq`, `accept(seq:bytes:) -> .apply(Data) | .duplicate | .gap(expected:)`) -- AC6, AC7.
- [x] `Tests/TetherCoreTests/` -- `MessageSamples.swift` (one sample per `MessageType`, coverage enforced over `allCases`), round-trip, snake_case key check, required-keys-only decode per control message, must-ignore, seeded fuzz (SplitMix64; random streams, mutated/truncated valid frames, random split points; ≥ 2000 iterations), negotiation, ring/window, dedupe, lane queue tests.
- [x] `ARCHITECTURE_EN.md`, `ARCHITECTURE.md` -- one-line pointer to the spec in the AD-6 row/section.

**Acceptance Criteria:**
- Given the spec, when read, then every message named in story requirement 1 plus `host.*` has a code, direction, lane and field list, and it states error codes, must-ignore and N/N−1.
- Given TetherCore, when `swift test` runs, then tests prove requirements 2–8 and all pass, and every gate script still passes.

## Implementation Notes

- Notes left via `tickets.py note` for 1.4 (reuse `OutputRing`/`DataChunker`) and 1.5 (`FrameDecoder` errors terminal, `LaneQueue`, `InputCursor` seeding per spec §8).

- Implemented by a coding subagent from this plan; verified in the main session against the diff since the baseline.
- Files: `docs/protocol/tsp-v1.md`; `Packages/TetherCore/Sources/TetherCore/Protocol/` (MessageType, TetherError, WireID, JSONValue, Base64URL, WireTokens, Connection/Session/Stream/Agent/HostMessages, TSPMessage, FrameDecoder, VersionNegotiation, LaneQueue, DataChunker); `Resume/` (OutputRing + ReplayDecision, InputCursor + InputDecision); 8 test files (65 tests, 13 suites); AD-6 pointer in `ARCHITECTURE_EN.md` and `ARCHITECTURE.md`.
- Spec decisions beyond the plan: `host.*` codes 0x0100–0x0109, each request carries `request_id`; `device_id` is `local` on the Unix socket; every `FrameDecoder` error is terminal (1.5 and 1.8 must close the connection on any decoder error); added error codes `seq.overflow`, `auth.unauthorized`, `pair.failed`, `internal` (fatal) and `session.not_found`, `approval.not_pending`, `host.local_only`; `ApprovalOutcome.cancelled`, with "answered elsewhere" carried by `resolved_by`; `SnapshotChunk.seq` restarts at 0 after each `SnapshotBegin`; open wire enums are string-backed so unknown values decode; `Attach`/`Hello.resume.in_next` = client's lowest unacked in_seq.
- `SpecCoverageTests` reads `docs/protocol/tsp-v1.md` from the checkout to keep spec tables and code in sync.
- Verification (main session): `swift test` in all four packages passes (TetherCore 65 tests / 13 suites; Host 2, Client 1, UI 2); `check-licenses`, `check-telemetry`, `check-boundaries` OK and `run-gate-tests.sh` 15 passed, 0 failed. Matrix audit: every row has a passing test (FuzzTests, MalformedInputTests, MustIgnoreTests, ResumeMathTests windowMath/dedupeMatrix/nearUInt64MaxNeverTraps/approvalOvertakesQueuedBulk, CodecRoundTripTests).

## Plan Change Log

## Review Triage Log

### 2026-12-01 — Review pass
- verdicts: 5 findings — high 0, medium 1, low 4, false 0, maybe-false 0
- findings:
  - `[low]` `[reject]` `InputCursor.accept` returns `.gap` for a chunk whose end overflows `UInt64`, so a resend would loop — real in principle but unreachable in use: the chunk must start at or before `nextInSeq`, which only grows by applied bytes, so it needs ~2^64 bytes of typed input; the fix adds a public enum case.
  - `[medium]` `[patch]` Spec left the host's use of client `in_next` (Attach, Hello.resume) undefined — fixed: spec §8 now says the host seeds `InputCursor(nextInSeq: in_next)` only when it holds no cursor, otherwise its cursor wins, and always answers `InputAck{in_next}`; §6 and ResumeCursor rows point to §8.
  - `[low]` `[reject]` `SpecCoverageTests.everyRequiredKeyIsDocumented` uses whole-document `contains`, too weak to catch a removed field row — true, but a test-strength issue only; type-code and error-code rows are checked exactly, and tightening needs per-section table parsing (added complexity).
  - `[low]` `[patch]` Empty `Input` chunk with `seq > nextInSeq` returned `.gap`, contradicting the `.duplicate` doc — fixed: `bytes.isEmpty` checked first; test asserts `accept(seq: 50, bytes: Data()) == .duplicate` with cursor unchanged.
  - `[low]` `[patch]` Several files held extra public types, against the spine's one-type-per-file convention — fixed by pure moves: the 8 wire-token types, `TSPLimits`, `JSONCoding`, `Lane`, `MessageDirection`, `RawFrame`, `InputDecision`, `DataFrame` each in their own file; `WireTokens.swift` removed.

## Design Notes

- **Type codes** grouped by area, never reused: `0x0001–0x0005` connection (Hello, Welcome, Error, Ping, Pong); `0x0010–0x0014` sessions; `0x0020–0x0022` Attach, Detach, Ack; `0x0030–0x0034` Output, Replay, SnapshotBegin, SnapshotChunk, SnapshotEnd; `0x0040–0x0042` Input, InputAck, Resize; `0x0050` Event; `0x0060–0x0062` Approval*; `0x0070` PushRegister, `0x0071` PairComplete; `0x0100–0x01FF` `host.*` (Unix socket only).
- **Lane decisions beyond the spine's list:** SnapshotBegin/End ride the bulk lane so they stay ordered with their chunks; Resize rides the input lane with Input; Hello, Session*, Attach/Detach/Ack, Ping, PushRegister, PairComplete and `host.*` ride control.
- **Offsets:** `out_ack` / `from_out_seq` are exclusive (first byte not yet rendered). `InputAck.in_next` = host's next expected in_seq (= last_applied + 1). Data frame `seq` = offset of the first byte (SnapshotChunk: offset within the snapshot stream).
- **Replay window:** oldest = max(0, H − N) (saturating); `oldest ≤ F ≤ H` → replay from F; F < oldest or F > H → snapshot (a client ahead of the host is recovered by repaint).
- **`host.*` and PairComplete:** minimal fields, each `host.*` request carries `request_id`; extensible within v1; flows owned by 1.6 / 1.9 and `pairing-v1.md`.
- Payload structs are grouped several per file by area (exception to one-type-per-file) because each is a few lines of fields.

## Verification

**Commands:**
- `for p in TetherCore TetherHost TetherClient TetherUI; do swift test --package-path Packages/$p || exit 1; done` -- expected: exit 0, new TetherCore suites passing.
- `Scripts/check-licenses.sh && Scripts/check-telemetry.sh && Scripts/check-boundaries.sh && Scripts/tests/run-gate-tests.sh` -- expected: exit 0.

## Auto Run Result

Status: done

- **Summary:** Canonical TSP v1 spec `docs/protocol/tsp-v1.md` (every message with u16 code, direction, lane, fields; error codes; must-ignore; N/N−1; resume and lane rules) and a pure-Foundation TetherCore codec: frame encode and streaming `FrameDecoder`, all v1 messages incl. `host.*`, version negotiation, `OutputRing` with replay-window math, `InputCursor` dedupe, three-lane `LaneQueue`, `DataChunker`.
- **Files:** `docs/protocol/tsp-v1.md` (spec); `Packages/TetherCore/Sources/TetherCore/Protocol/*` (codec, messages, errors, ids, JSON values, lanes, negotiation); `Packages/TetherCore/Sources/TetherCore/Resume/*` (ring, replay decision, input cursor); `Packages/TetherCore/Tests/TetherCoreTests/*` (round-trip, malformed, must-ignore, fuzz, resume math, spec coverage); `ARCHITECTURE_EN.md` + `ARCHITECTURE.md` (AD-6 pointer to the spec).
- **Review (quick):** 3 patches applied (1 medium, 2 low), 0 deferred, 2 rejected (overflow-gap loop unreachable in practice; weak required-key spec check, test-strength only, complexity to tighten).
- **Follow-up review recommended:** false (first pass patched 0 high and 1 medium).
- **Verification:** `swift test` in TetherCore (65 tests / 13 suites), TetherHost (2), TetherClient (1), TetherUI (2): all exit 0. `Scripts/check-licenses.sh`, `check-telemetry.sh`, `check-boundaries.sh` OK; `Scripts/tests/run-gate-tests.sh` 15 passed, 0 failed. xcodebuild not run (out of scope; plugin trust pending on story 1.1).
- **Residual risks:** spec field tables are checked against code only for type and error codes; `SpecCoverageTests` reads the spec from the checkout.

