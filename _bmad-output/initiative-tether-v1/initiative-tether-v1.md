---
type: initiative
title: "Tether v1: agent sessions that never die, answered from the phone"
parent: none
sources:
  - _bmad-output/initiative-tether-v1/inputs/product-brief.md
  - _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md
companions:
  - _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md
  - _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/ux-system-tether-v1.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md
risk: high
---

# Tether v1: agent sessions that never die, answered from the phone

## Description

A pair of open-source Apple apps: a macOS host (native persistent PTY session layer plus a client of its own sessions) and an iOS/iPadOS client attaching over LAN or Tailscale. Together they keep coding agents running while the owner is away, let him answer approvals from the phone and see at a glance which agent needs him, with no vendor server in any path. The split is the PRD's Epic map, E01 to E04.

## Outcome

The owner keeps several coding agents working away from the desk and answers their approvals from the iPhone within seconds, with Moshi uninstalled (OKR-8 band: 3 of 7 days for 2 weeks at Passable).

## Requirements

- R1 (PRD E01): A host session daemon on the Mac keeps agent and shell sessions alive in native persistent PTYs across client disconnect, Mac sleep/wake and network change, exposes an encrypted endpoint for paired devices and owns the host side of Pairing; shown by the OKR-1 soak at Passable with no client attached and no tmux installed.
- R2 (PRD E02): An iOS/iPadOS client pairs with a Mac host over LAN or Tailscale, renders a live interactive terminal and resumes after background, lock or network change; shown by UJ-1 on iPhone over Tailscale with resume at OKR-2 Passable.
- R3 (PRD E03): Claude Code hook events become normalized Agent events; the host raises Approvals, pushes through APNs with the owner's own key and returns the paired device's decision to the waiting agent; shown by UJ-2 with the iPhone app killed, at OKR-3 and OKR-4 Passable, and a capture with no third-party destination (OKR-5).
- R4 (PRD E04): A multi-agent cockpit on Mac and iOS lists every Session with its Agent state, pending Approvals and a one-tap jump; shown by UJ-3 on Mac and iPad with OKR-6 and OKR-7 at Passable.

## Constraints

- C1 (PRD INV-1): No multiplexer dependency (tmux, Herdr, screen, Mosh, ET).
- C2 (PRD INV-2, D-1): No third-party server in any path; only APNs (content-free payload) and the user's own overlay. Arch AD-19 limits outbound destinations.
- C3 (PRD INV-3): End-to-end encryption between paired devices only; the host can revoke at any time (AD-9).
- C4 (PRD INV-4): MIT open source; a clean checkout builds both apps with `xcodebuild` (AD-1, AD-16).
- C5 (PRD INV-5): No paywall, no caps on hosts or sessions.
- C6 (PRD INV-6): App-Store-compatible dependency licences only, enforced by the licence gate (AD-16).
- C7 (PRD INV-7): An Approval is answered at most once, by a paired device, bound to its session and request; never auto-approved.
- C8 (PRD INV-8): Private keys, the APNs `.p8` key and pairing secrets stay in the owning device's Keychain.

## Done when

- Both targets (macOS, iOS) build with `xcodebuild` from a clean checkout and every package passes `swift test` (PRD exit criteria, AD-20).
- UJ-1 to UJ-3 pass end to end on the owner's Mac, iPhone and iPad.
- Every OKR (OKR-1 to OKR-8) reads at least Passable at its stated reading point, with OKR-1 as amended by Q-1 (daemon restarts replaced by the clean-exit scrollback check).
- A 24 h packet capture on host and client shows zero destinations other than the peer, the tailnet and APNs (OKR-5).
- Counter-metrics hold: no "High" host energy while idle, under 2% iPhone battery per day, zero mistaken approvals.

## Boundaries

- Tracer path: a session started on the Mac (E01) is attached and resumed from the iPhone (E02), raises an approval pushed and answered from the phone (E03), and is spotted among five sessions in the cockpit (E04).
- OKR ownership: OKR-1, OKR-2 → E01 then E02; OKR-3, OKR-4 → E03; OKR-5 → E01, E02, E03 (24 h capture at E03 exit); OKR-6 → E04; OKR-7 → E03 (event latency) and E04 (display); OKR-8 → E04 (local launch count) and the owner's self-report. Host energy counter-metric → E01 (AD-17); iPhone battery → E02; mistaken approvals → E03.
- Touch point: `~/.claude/settings.json` (merge-only hook install, AD-18) — owner: epic-agent-approvals-push.
- Touch point: Apple APNs (HTTP/2, owner `.p8` key) — owner: epic-agent-approvals-push.
- Touch point: launchd / SMAppService LaunchAgent and macOS power management — owner: epic-host-session-daemon.
- Touch point: Tailscale and LAN (Bonjour) — consumed only; owner: epic-host-session-daemon (listener) and epic-ios-live-terminal (client).
- Out (never): a Tether cloud, relay, account or subscription; a general SSH client; an IDE; multi-user sessions.
- Out (later, PRD Epic map): E05 Chat View, E06 Diff viewer, E07 Dev-server preview, E08 File browser, E09 Dictation, E10 Apple Watch, E11 Live Activities, E12 Remote hosts and Mac-to-Mac, E13 Themes and fonts, E14 Worktree and task board.
- Out (v1, arch deferred): PTY survival across a daemon restart (D-1), encrypted push and notification actions (D-2), Codex/OpenCode adapters (D-4), iOS-created sessions (D-7), QUIC (D-8).

## References

- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md, sections OKRs, Scope and non-goals, Invariants, Epic map
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md, sections Invariants and decisions (AD-1..AD-20), Capability map, Owner resolutions
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/ux-system-tether-v1.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md
- research — _bmad-output/initiative-tether-v1/inputs/tech-research.md
- brief — _bmad-output/initiative-tether-v1/inputs/product-brief.md

## Notes

- Assumption: All OKR bands are John's headless proposals, not yet confirmed by the owner (PRD Assumptions).
- Open question: OQ-9 slice tightening (Codex/OpenCode hooks, iPad-specific layout) is the owner's call at the E02 midpoint; Q-5 already keeps the Mac local terminal window.
- Decision: 2026-12-01 Q-2 resolved (arch spine Owner resolutions; spikes/mtls/README.md): keychain-free `SecIdentityCreate` from the raw P-256 key and a swift-certificates certificate, PKCS#12 in-memory fallback; PSK not needed.
- Open question: Q-3 hook empty-2xx and timeout semantics are verified during E03.
- Decision: 2026-12-01 Draft upstream runs (PRD 1.4.0, arch spine 1.0.0, ux-system 1.0.0) adopted at the caller's direction in a headless run; they stay unedited.
- Decision: 2026-12-01 Epic split adopted verbatim from the PRD Epic map (E01 to E04, in that order); E05 to E14 stay in the PRD map as later epics and are not tabled in `tickets.toml`.
- Decision: 2026-12-01 Cross-epic order E01 → E02 → E03 → E04. E04 as an epic gates only on E01, so its Mac cockpit entries (session list, session-state statuses, inspector) can run in parallel with E02; entries needing agent states or approvals carry per-entry `after` on E03, and iOS cockpit entries on E02.
- Decision: 2026-12-01 Stakes read as personal use (PRD D-6): no unprompted prd-epic, ux-epic or arch-epic runs; each epic records its own call.
- Source conflict: PTY size with several attached clients — arch AD-8 (most recently active client owns the size) vs EXPERIENCE.md#agent-and-session-status-vocabulary and UXQ-4 ("smallest attached device wins"). E01 handles a single attached client only; the multi-client rule waits in E02.
- Source conflict: Pairing ceremony — arch AD-9 (QR with OTP and HMAC proof) vs EXPERIENCE.md UJ-4 (6-digit verification code on both screens, Mac "Allow {device}?" prompt, manual code entry). Tied to UXQ-3; E01 builds the AD-9 core and leaves the UX additions out until settled.
- Source conflict: Notification answers — arch AD-11 (v1 alerts carry no actions; tap opens the app) vs EXPERIENCE.md UJ-2 and UXD-7 (Deny/Open on the generic tier, Approve with unlock on the detailed tier). Tied to UXQ-1/UXQ-2 and OQ-6; settled before E03 is refined.
- Decision: 2026-12-01 PTY size with several clients (owner, via the caller): AD-8 wins over UXQ-4; the last active client owns the size. Settles the Source conflict above; built in epic-ios-live-terminal story 5.
- Decision: 2026-12-01 Notification answers (owner, via the caller): AD-11 wins over EXPERIENCE.md UJ-2 / UXD-7 for v1; alerts are content-free with no Approve/Deny actions and the decision happens in-app. Encrypted payload, NSE and actions stay parked (spine D-2) as a later story, flagged in epic-agent-approvals-push. Settles the Source conflict above for v1.
- Decision: 2026-12-01 E03 push and hook (owner, via the caller): `.p8` key in the macOS Keychain; Claude Code `PermissionRequest` http hook on 127.0.0.1:7342 with a `TETHER_SESSION_ID` header; immediate no decision for unknown sessions or no reachable device; merge-only installers. Q-3 is verified against the current Claude Code docs in E03's first story.
- Decision: 2026-12-01 E02, E03 and E04 refined into stories in a headless run (Sofia). Whole-epic gates in the epic files are dropped; each entry pins the exact E01, E02 or E03 story it needs, and E04's `[[epic]]` now names E02 and E03 too. The pairing ceremony conflict (UXQ-3) stays open: stories build the AD-9 core only.
- Decision: 2026-12-03 UXQ-3, fallback part: a device that cannot scan pastes a pairing link, the QR's exact `tether://pair` URI copied from the Mac panel (same 5-minute expiry, single use, 5 attempts; no protocol change). The link is marked concealed/transient on the pasteboard and cleared with its code. Accepted risk: the OTP now reaches whatever reads the pasteboard during those minutes, mitigated 2026-12-03 by the panel showing which device paired (it polls `host.device_list` while open) with the way to remove it. The 6-digit verification code and the "Allow {device}?" prompt stay open.
