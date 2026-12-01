---
type: epic
title: "Host session daemon (macOS)"
parent: initiative-tether-v1
covers: [R1]
sources:
  - _bmad-output/initiative-tether-v1/initiative-tether-v1.md
  - _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md
companions:
  - _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md
after: []
refined: true
risk: high
---

# Host session daemon (macOS)

## Description

The Mac side of Tether: a per-user daemon, `tetherd`, owns every session in a native persistent PTY, and every UI (the Mac app first, the iPhone in E02) is a client of it over one protocol, TSP. This epic also stands up the repository, the encrypted remote endpoint and the host side of pairing. It retires the riskiest promise of v1, persistence without tmux (PRD E01, INV-1, OKR-1).

## Outcome

The owner starts an agent on the Mac and it keeps running, with its full scrollback, through client disconnects, sleep/wake and network changes; done when the OKR-1 soak reads at least 95% with no client attached and no tmux installed.

## Requirements

- R1 (parent R1; AD-1, AD-2, AD-15, AD-16, AD-20): A clean checkout generates the project with XcodeGen, builds the Mac and iOS apps with `xcodebuild`, passes `swift test` in every package, and passes a licence gate that rejects GPL dependencies.
- R2 (AD-9, Q-2): How host and device prove their identities over TLS is settled (a generated P-256 key and self-signed certificate loaded as a `SecIdentity` for mutual TLS 1.3) and recorded where the transport and pairing stories read it.
- R3 (AD-6, AD-7, spine D-3): Host and clients encode and decode TSP v1 frames and messages identically, with the byte-offset, ring and input-dedupe math, as written in the canonical spec `docs/protocol/tsp-v1.md`.
- R4 (parent R1; AD-4, AD-13, AD-14, INV-1): A command launched by the host runs in a persistent PTY with an 8 MiB replay ring and an on-disk scrollback journal, outlives every client, and after a daemon restart is listed as `exited(hostRestarted)` with its journal still readable.
- R5 (AD-3, AD-6, AD-7, AD-8 for a single client): A local client of the same Mac user creates, lists, attaches to, types into, resizes and kills sessions over the Unix-socket TSP; reattaching from an offset replays missed output or a snapshot, and no keystroke is applied twice.
- R6 (PRD E01 note D-3; AD-3, AD-4, AD-17; Q-5): The Mac app registers `tetherd` as a LaunchAgent, shows host status and sessions in the menu bar, starts sessions from New Session, defers daemon restarts while sessions run, and holds idle sleep off only while an agent works or waits.
- R7 (PRD E01 note D-3; AD-15; Q-5): The Mac app attaches to its own local sessions in native terminal windows; closing a window never stops a session.
- R8 (parent R1; AD-5, AD-9, INV-3): The host accepts remote devices only over mutually authenticated TLS 1.3 on TCP 7341 with pinned identities and advertises `_tether._tcp` over Bonjour; an unpaired or mismatched identity is dropped before any TSP byte is read.
- R9 (parent R1; AD-9, OQ-8): The host side of Pairing: the Mac shows a single-use QR code valid 5 minutes, verifies the device's proof, stores the device, and revokes it from Settings → Devices, closing its live connections at once.
- R10 (parent R1; OKR-1, OKR-2, OKR-5, AD-19, AD-20, host energy counter-metric): Instrumentation: a soak script runs the amended OKR-1 torture (sleep/wake ×10, network change ×10, client kill ×10) and the clean-exit scrollback check; the host records resume signposts and `metrics.jsonl`; a gate script fails on known telemetry SDKs.

## Constraints

- Parent C1 to C8 (INV-1 to INV-8) bind every story.
- AD-2: Swift 6 language mode, complete concurrency checking, warnings as errors; `@unchecked Sendable` only in `TetherHost/PTY` and `TetherTransport`, with a reason.
- AD-14: one actor per owned resource; no Swift runtime code between `forkpty` and `execve`.
- AD-15: only `TetherUI/Terminal/SwiftTermSurface.swift` and `TetherHost/Screen/SwiftTermScreenModel.swift` import SwiftTerm 1.99.4 (exact pin).
- AD-19: no outbound destination other than peers and APNs.
- Conventions (spine): UUIDv7 ids, Unix-ms wire times, `snake_case` JSON, typed `Error{code, message, fatal}`, `os.Logger` subsystem `fr.lauriat.tether`, never logging keys, OTPs, tokens or PTY content above `.debug`. Bundle prefix `fr.lauriat.tether`, ports 7341 and 7342 (Q-4 resolved).

## Done when

- A session started on the Mac survives the OKR-1 soak at Passable (≥ 95% of sessions alive with output checksum equal to `scrollback.log`) with no client attached and no tmux installed (PRD E01; Q-1 amendment).
- A daemon restart ends sessions cleanly, keeps 100% of the journaled scrollback, and lists them as `exited(hostRestarted)` (Q-1 clean-exit check).
- `xcodegen generate`, the TetherMac build-and-test, the TetheriOS simulator build, `swift test` in all four packages and `Scripts/check-licenses.sh` pass from a clean checkout (AD-20).
- The idle daemon shows no "High" energy impact in Activity Monitor and holds no sleep assertion when no agent works or waits (AD-17).
- A paired test device attaches over mutual TLS on 7341; an unpaired one is refused; revocation cuts its live connection (INV-3).

## Boundaries

- Out: PTY survival across a daemon restart (spine D-1, v1.1).
- Out: the iOS client, client-side pairing and reconnect (epic-ios-live-terminal); hook listener, approvals and APNs (epic-agent-approvals-push); the cockpit window and agent statuses (epic-multi-agent-cockpit).
- Out: PTY size arbitration between several attached clients (initiative Source conflict, AD-8 vs UXQ-4): this epic applies the single attached client's size.
- Out: the 6-digit verification code, the Mac "Allow {device}?" prompt and manual code entry (initiative Source conflict, AD-9 vs EXPERIENCE.md UJ-4).
- Out: sessions created from iOS (spine D-7, UXD-10).

## References

- parent — _bmad-output/initiative-tether-v1/initiative-tether-v1.md, section Requirements (R1)
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md, sections Epic map (E01), OKRs (OKR-1, OKR-2, OKR-5)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md, sections Invariants and decisions (AD-1 to AD-9, AD-13 to AD-17, AD-19, AD-20), Structural seed and operations, Contract index, Owner resolutions
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#mac
- research — _bmad-output/initiative-tether-v1/inputs/tech-research.md, sections 3 and 4

## Notes

- Assumption: TSP field lists and type codes (spine D-3) are written by story 3 into `docs/protocol/tsp-v1.md` and reviewed at its plan checkpoint, rather than in a separate arch-epic run.
- Decision: 2026-12-01 Personal stakes (PRD D-6): no prd-epic, ux-epic or arch-epic before slicing; the spine and the ux-system settle this epic. Winston's arch-epic stays optional for the TSP and host-storage contracts.
- Decision: 2026-12-01 The caller mandated a standalone skeleton story first and an early SecIdentity spike; this overrides the "no standalone setup story" and "1–3 chunky stories" conventions. Each story is sized for one bmad-build run.
- Decision: 2026-12-01 Package layout follows the spine: four packages under `Packages/` (TetherCore with targets TetherCore and TetherTransport, TetherHost, TetherClient, TetherUI), five library targets in all.
- Decision: 2026-12-01 Q-2 resolved by the spike (spikes/mtls/README.md; arch spine Owner resolutions): identity rebuilt in memory with `SecKeyCreateWithData` + `SecCertificateCreateWithData` + `SecIdentityCreate`, no keychain identity item; fallback PKCS#12 with `kSecImportToMemoryOnly`; both sides require peer authentication and pin the SPKI SHA-256; a device counts as authenticated only after `Hello`/`Welcome` (TLS 1.3 client-ready pitfall). Spike story 2 closed as done on that basis.
- Assumption: No Secure Enclave key in v1: the raw P-256 private key is stored only in the Keychain (generic password) and the identity is rebuilt at launch. AD-9 had assumed non-exportable SE keys where possible; the owner confirms or asks for an SE-based path.
- Open question: What counts as "working" for the power assertion before E03 delivers agent states (story 6 criterion 7)? Story 6 uses PTY output within the last 60 s as the stand-in; the owner confirms, or the assertion moves to E03.
- Assumption: "Fails CI" in AD-2, AD-16 and AD-19 means the gate scripts exit non-zero, run locally or in a pre-merge hook; no hosted CI runner is set up in E01.
- Decision: 2026-12-01 Story 10 builds its own scriptable soak client on `HostConnection`; "no client attached" in Done when means sessions need no client to survive, while the client-kill part of the run uses that soak client.
- Decision: 2026-12-01 Order: skeleton, spike (parallel), TSP codec, PTY sessions, local attach, daemon and menu bar, terminal window, remote listener, pairing, soak. Story 8 waits on 6 (both touch tetherd boot and `host.json`) and story 9 on 7 (both edit the TetherMac shell) to avoid parallel edits of the same code. Persistence (stories 4–5) comes before the remote path because it is the riskiest promise.
- Decision: 2026-12-01 Stories approved as refined under the caller's delegated headless authority.
