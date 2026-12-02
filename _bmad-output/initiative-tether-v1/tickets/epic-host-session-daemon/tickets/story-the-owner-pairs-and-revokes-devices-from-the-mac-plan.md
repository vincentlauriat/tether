---
title: 'The owner pairs and revokes devices from the Mac'
type: feature
ticket: '9'
created: '2026-12-01'
status: done
baseline_revision: '46c28406908189779667631f82b71e9fef18552a'
route: full
route_source: auto
risk: high
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/tickets/story-the-owner-pairs-and-revokes-devices-from-the-mac.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
  - '{project-root}/docs/contracts/host-storage.md'
warnings: [oversized]
deferred:
  - summary: >-
      SwiftUI pairing panel, Settings -> Devices list and the Pair Device menu item are not built.
    evidence: |-
      Resolved 2026-12-02 by story 1.7: PairingPanelView + PairingQRCode (black on white, 4-module quiet zone,
      countdown, Esc/Cancel cancels the code), Settings -> Devices with Remove, Pair Device in the menu bar.
    location: >-
      Apps/TetherMac/{PairingPanelView,SettingsView,MenuBarPanel}.swift
    severity: resolved
  - summary: >-
      AC7 log check is by review only.
    evidence: |-
      No test reads the unified log. Every Logger call in the pairing path was checked: none interpolates the OTP or the URI;
      the storage-root scan test proves the files side.
    location: >-
      Packages/TetherHost/Sources/TetherHost/Pairing/PairingStore.swift
    severity: low
---

<intent-contract>

## Intent

**Problem:** R9: the host can only serve devices whose SPKI is already pinned (1.8). Nothing issues a pairing code, admits an unknown device to prove it holds that code, records it in `devices.json`, or revokes it and cuts its live connections.

**Approach:** Library layer of AD-9. TetherCore: `tether://pair` URI codec and the HMAC proof. TetherTransport: the listener admits an unpinned peer only while a synchronous pairing gate is open and tags it `.pairing`. TetherHost: a `PairingStore` actor (code lifecycle, `devices.json`, the `PinnedPeers` set), a pairing-mode `ConnectionKind` that accepts exactly one `PairComplete`, local `host.pairing_issue|pairing_cancel|device_list|device_revoke` handlers, and revoke closing that device's connections. TetherUI: pairing-panel and devices-list view models behind a small control protocol. Contract `docs/protocol/pairing-v1.md`.

Plan checkpoint: pre-approved by the orchestrator (headless, 2026-12-01) for a plan consistent with AD-9, AD-13, AD-14, the UX docs (UJ-4) and the recorded AD-9 vs UJ-4 conflict note. This plan follows them; approval recorded.

## Boundaries & Constraints

**Always:** the OTP is 16 random bytes, single use, 5 minutes; the proof is `HMAC-SHA256(key: otp, "tether-pair-v1" ‖ host_spki(32) ‖ device_spki(32) ‖ nonce(16))` with `device_spki` taken from the TLS-verified certificate, never the payload; constant-time verify; any `PairComplete` attempt consumes the code (fail closed); a pin is inserted only after `devices.json` was written atomically (0600); a paired pin wins over the gate; the OTP and the URI never reach a log line, an error string or a file; tests use `InMemoryKeyStore`, temporary roots and loopback ephemeral ports; no new `@unchecked Sendable` outside TetherTransport.

**Never:** the 6-digit verification code, the "Allow {device}?" prompt, manual code entry (story Boundaries; AD-9 vs UJ-4 conflict); client-side scanning and host-pin storage (E02); SwiftUI views and the TetherMac wiring (1.6/1.7, Xcode-blocked); `host.settings_*` and `host.key_import` handlers (1.6); push tokens in `devices.json` (E03); TLS-PSK fallback (the spike proved SecIdentity works).

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected | Error Handling |
|---|---|---|---|
| Fresh pairing | live code, correct proof | `PairAccepted`, close; device in `devices.json` and `host.devices`; next connection Hello/Welcome OK | none |
| No live code | unknown cert | dropped in the handshake | handshake refused |
| Expired | code older than 5 min at `PairComplete` | `Error(pair.failed)`, file unchanged | fatal |
| Reused | second device after a success | refused at handshake (window closed); if already connected, `pair.failed` | fatal |
| Wrong / tampered proof, other-host SPKI | | `pair.failed`, file unchanged, code consumed | fatal |
| Cancelled | `host.pairing_cancel` then connect | refused at handshake | |
| Wrong first frame on a pairing connection | e.g. Hello | `Error(auth.unauthorized)` | fatal |
| `PairComplete` on a paired connection | | `Error(auth.unauthorized)` | fatal |
| Revoke | live paired connection | record deleted, connection closed, reconnect refused at handshake | none |
| Malformed URI | wrong `v`, missing field, bad lengths | decode throws typed error | typed |

</intent-contract>

## Code Map

- `Packages/TetherCore/Sources/TetherTransport/TLSTransport.swift` -- `TLSListener.init`/`established`/verify block admit `peers.contains(pin) || pairingGate()`; `TLSConnection` gains `admission` (`.paired`/`.pairing`).
- `Packages/TetherHost/Sources/TetherHost/Server/ConnectionActor.swift` -- `ConnectionKind`, `handle(_:)`, `handleHello`, host.* default branch, `requestID(of:)`.
- `Packages/TetherHost/Sources/TetherHost/Server/TSPServer.swift` -- `RemoteListenerConfiguration`, `startRemote`, `accept`, `stopRemote` filter.
- `Packages/TetherHost/Sources/TetherHost/Storage/HostStorage.swift` -- `devicesURL`, `writeAtomically`, `prepare`.
- `Packages/TetherCore/Sources/TetherCore/Protocol/{MessageType,TSPMessage,HostMessages,AgentMessages,Base64URL}.swift` -- new types `PairAccepted` (0x0072), `host.pairing_cancel` (0x010A).
- `Packages/TetherCore/Tests/TetherCoreTests/{MessageSamples,SpecCoverageTests}.swift` -- sample + required keys for new types.
- `Packages/TetherHost/Tests/TetherHostTests/{RemoteTSPTests,AttachTestSupport}.swift` -- `TLSRawClient`, `withServer`, `withRemoteServer`.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherCore/Sources/TetherCore/Pairing/{PairingURI,PairingProof}.swift` -- URI codec (encode, decode with typed errors, unknown params ignored) and proof compute/verify.
- [x] TetherCore protocol files + `docs/protocol/tsp-v1.md` -- `PairAccepted`, `host.pairing_cancel`, rows and field lists; pairing-mode rule in §1.
- [x] `TLSTransport.swift` -- pairing gate and admission tag.
- [x] `Packages/TetherHost/Sources/TetherHost/Pairing/{PairingStore,HostAddresses}.swift` -- actor: load `devices.json` into `PinnedPeers`, issue/cancel code (Mutex gate, injectable clock), `complete(_:devicePin:)` typed `PairingError`, `devices()`, `revoke(_:)`; LAN + Tailscale IPv4 discovery.
- [x] `ConnectionActor.swift`, `TSPServer.swift` -- `.pairing` kind, local host.* pairing handlers, `revokeDevice` closing live connections, pin re-check in `accept`.
- [x] `Packages/TetherUI/Sources/TetherUI/Pairing/{PairingPanelModel,DevicesListModel}.swift` -- `@MainActor @Observable` state machines over `PairingControl`.
- [x] `docs/protocol/pairing-v1.md`, `docs/contracts/host-storage.md` §4.
- [x] Tests: `TetherCoreTests/PairingTests.swift`, `TetherHostTests/PairingTests.swift` (matrix end to end over real mTLS loopback + Unix socket, OTP absent from the storage root), `TetherUITests/PairingModelTests.swift`.

**Acceptance Criteria:**
- Given `docs/protocol/pairing-v1.md`, when read, then it gives the URI fields (v, host, spki, addrs, port, otp, exp), the pairing-mode connection and the byte-exact proof.
- Given a live code issued over the Unix socket, when a fresh TLS client sends a correct `PairComplete`, then `devices.json` holds its SPKI, name and `paired_at`, `host.device_list` lists it and a new connection completes Hello/Welcome.
- Given a paired device with a live connection, when `host.device_revoke` names it, then the record is gone, the connection closes and the next connection is refused in the handshake.
- Given a full pairing run, when the storage root is searched for the OTP (raw and b64u), then it appears nowhere.
- Given the pairing panel model, when the code expires it re-issues; when cancelled it calls cancel and returns to idle.

## Implementation Notes

- Deviation: the workflow mandates implementer and review subagents; the orchestrator forbids spawning. Implemented and reviewed inline.
- Contract written at `docs/protocol/pairing-v1.md` (story AC1, tsp-v1 and spine contract index), not `docs/contracts/` as the brief said.
- AD-9 vs UJ-4 resolved for E01 as the AD-9 core only (recorded in the contract §1); the UX additions slot in later without changing the URI or the proof.
- New wire types: `PairAccepted` 0x0072 and `host.pairing_cancel` 0x010A (additive, spec rows + samples).
- `HostJSON` extracted from `SessionMeta` so `devices.json` and `meta.json` share one file coding (consolidate, not repeat).
- View models take UI-level types (`PairingCode`, `PairedDeviceRow`) so the TetherUI test target needs no new dependency.
- Mutation checks (each made a test fail, then reverted): proof always valid; revoke does not close connections; code reusable; no expiry; gate always open.
- Notes recorded with `tickets.py note`: story 6 (tetherd wiring of `PairingStore`), story 7 (remaining SwiftUI). A note on story 9 itself is refused once a plan exists.

## Plan Change Log

## Review Triage Log

### 2026-12-01 — Review pass
- Quick lens run inline by the implementer (no subagents allowed), against the full diff since the baseline.
- verdicts: 5 findings — high 1, medium 0, low 2, false 1, out-of-scope 1
- findings:
  - `[high]` `[patch]` A failed `devices.json` write during revoke threw before the connection sweep, leaving the unpinned device's live connections open — `revokeDevice` now sweeps before rethrowing.
  - `[low]` `[defer]` AC7 log side checked by review only (see deferred).
  - `[low]` `[reject]` A wrong proof burns the code, so a LAN peer could block pairing (DoS) — intended fail-closed choice, documented in the contract §5; the owner reissues.
  - `[false]` `[reject]` Race: a pinned connection accepted after a revoke sweep — `acceptRemote` re-checks the pin on the server actor, and the store unpins before the sweep.
  - `[reject]` Unknown keys of `devices.json` are dropped on rewrite — no other writer before E03; documented in host-storage §4.

## Design Notes

- AD-9 vs UJ-4 (initiative Source conflict, UXQ-3): this story builds the AD-9 core only; the verification code, Allow prompt and manual entry stay out, as the story's Boundaries require. The contract leaves room for them (a later additive message), without changing the proof.
- Contract path: the story AC1, `tsp-v1.md` and the spine contract index all say `docs/protocol/pairing-v1.md`; the orchestrator brief said `docs/contracts/`. The three sources win.
- A pairing connection skips Hello: its first and only client frame is `PairComplete`; the host answers `PairAccepted` (new, 0x0072; `host.ok` is local-only and `Welcome` implies an authenticated session) or `Error(pair.failed)`, then closes. Silent pairing connections close at the liveness timeout.
- The gate is a `Mutex`-backed synchronous closure because the TLS verify block cannot await an actor.
- `devices.json`: `{"devices":[{"device_id","spki" (b64u),"name","paired_at" (ISO 8601)}]}`; wire `paired_at` is Unix ms.

## Verification

**Commands:**
- `swift test --package-path Packages/TetherCore`, `Packages/TetherHost` (twice), `Packages/TetherClient`, `Packages/TetherUI` -- all pass
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh && Scripts/tests/run-gate-tests.sh` -- OK
- `pgrep -fl xctest; ls /tmp/tth-*.sock` -- nothing left

## Auto Run Result

Status: done

- 2026-12-02: the Mac UI half was built with story 1.7 (TetherMac Xcode build now works). AC2: the QR panel shows a
  black-on-white `tether://pair` code (LAN + Tailscale addrs from the host) with a 5-minute countdown, re-issues on
  expiry (`PairingPanelModel`), and Esc/Cancel/close sends `host.pairing_cancel`; screenshot
  `docs/screenshots/pairing-panel.png`, captured against a smoke tetherd. AC4 UI half: Settings -> Devices reloads
  `host.device_list` on open and after the panel closes. AC6: Remove calls `host.device_revoke` (connections cut
  host-side, tested in 1.9). AC7 log side stays checked by review (deferred, low).
- Verification: `HostConnectionTests.pairingRequestsWaitForTheirAnswers`, `PairingQRCodeTests`, TetherMac build test
  exit 0, plus the 1.9 library tests (TetherHost 164 green).

Earlier run (2026-12-01): blocked on "UI needs Xcode build (owner plugin trust)"; library layer committed in c760596.

- Summary: library layer of pairing complete and committed (c760596): URI codec + HMAC proof (TetherCore), pairing gate on the TLS listener (TetherTransport), `PairingStore` + `devices.json` + pairing-mode connection + local `host.pairing_*`/`host.device_*` handlers + live-closing revoke (TetherHost), pairing panel and devices list view models (TetherUI), `docs/protocol/pairing-v1.md`.
- Blocked on: AC2 (QR panel), the "appears in Settings → Devices" half of AC4 and the Remove button of AC6 need the TetherMac SwiftUI build.
- Verification: `swift test` TetherCore (75 + 19), TetherHost twice (69, green both runs, again after the review patch), TetherClient (7), TetherUI (6); check-boundaries, check-licenses, check-telemetry OK; gate self-test 16/16; no leftover xctest or sockets.
