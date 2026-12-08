---
type: epic
title: "Tether Remote: a Mac with nothing local drives remote hosts, cmux-style"
parent: initiative-tether-v1
covers: [R2, R4]
sources:
  - _bmad-output/initiative-tether-v1/initiative-tether-v1.md
  - _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md
companions:
  - _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
  - _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md
  - docs/protocol/tsp-v1.md
  - docs/protocol/pairing-v1.md
after: []
refined: true
risk: medium
---

# Tether Remote: a Mac with nothing local drives remote hosts, cmux-style

## Description

A second Mac app, separate from Tether (the host app and its cockpit, which runs tetherd), for a Mac that runs no host of its own. It pairs with remote hosts (a Linux host such as azuredev, another Mac such as minim6) by the pasted `tether://` link that `tetherd pair` prints, and drives them like the iPhone/iPad app does, in a single window laid out like cmux: a vertical sidebar of hosts and their sessions as tabs, attention marks on the sessions that need the owner, a notification panel, and live terminals in split panes. This is PRD E12's Mac-to-Mac part (the Linux host part already ships), pulled into v1 by the owner.

## Outcome

The owner, at any Mac with only Tether Remote installed, sees every session of every paired host in one window, knows at a glance which agent needs him, and works in their live terminals side by side, without installing a host.

## Requirements

- R1 (parent R2, PRD E12): Tether Remote pairs with a host from a pasted pairing link, stores the host, reconnects to it on launch and after network changes over LAN or Tailscale, and opens a live, resumable terminal on any of its sessions, using the same TetherClient protocol stack as iOS.
- R2 (parent R4, owner 2026-12-08 "interface style cmux"): One window with a vertical sidebar grouping sessions under their host; each session tab shows its name, working folder, agent state, and the latest agent event line; a session that needs the owner (pending approval, agent waiting) gets an attention mark on its tab and a ring on its pane.
- R3 (parent R4): A notification panel lists pending approvals and attention events of all hosts, newest first; one shortcut jumps to the most recent unread; approvals are answered in the app with the shared approval card while it runs.
- R4 (parent R2): New Session (presets and the host folder browser), Restart and Delete work on any host that lists the matching features, with the same failure messages as iOS.
- R5 (owner 2026-12-08, cmux): The terminal area splits into panes (side by side and stacked), each pane showing one session; the window layout, panes and selected sessions are restored at next launch; more than one window is allowed.
- R6 (project convention): Tether Remote ships as a Developer ID signed, notarized DMG in `release/`, built from the same XcodeGen project.

## Constraints

- C2, C3 of the initiative (no third-party server; mutual TLS with pinned SPKI) bind every connection.
- Reuse over copy: shell code that both iOS and Tether Remote need moves into TetherUI (or TetherClient); platform views stay per app.
- No tetherd, no hooks, no LaunchAgent, no host role in Tether Remote.

## Done when

- From a clean Mac with only Tether Remote installed, the owner pairs azuredev and minim6 by pasted links and sees both hosts' sessions in the sidebar.
- A pending approval raised on either host marks its tab and pane, appears in the notification panel, and is answered from Tether Remote; the iPhone's card then reads as already answered.
- Two sessions from two hosts run side by side in split panes, keep working across a Wi-Fi change, and come back in the same layout after quitting and relaunching.
- The notarized DMG installs and runs on a Mac that never had Tether.

## Boundaries

- Must not change: TetherMac (host app and cockpit) behaviour, its paired-device store, or tetherd.
- Not in this epic: APNs push to the Mac client (approvals reach it only while it runs; a macOS local notification is allowed), QR scanning by camera (pasted link only), built-in browser, sidebar git/PR/port metadata from cmux (the host does not send them), Mac-hosted sessions in the same app as the host.
- Touch point: TetherUI and TetherClient (shared with iOS) — owner: epic-ios-live-terminal; any move must keep the iOS app's tests green.
- Touch point: TSP `Welcome.features`, `SessionCreate`, `SessionRemove`, `SessionRestart`, `FolderList` — owner: epic-host-session-daemon (no protocol change expected).

## References

- parent — _bmad-output/initiative-tether-v1/initiative-tether-v1.md, Requirements R2, R4
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md, Epic map E12, D-3
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#agent-and-session-status-vocabulary
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#component-patterns
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md
- design reference — https://github.com/manaflow-ai/cmux (vertical tabs, notification rings, notification panel, split panes)

## Notes

- Decision (2026-12-07, owner): a Mac client separate from the cockpit, for Macs with nothing local. Pulls PRD E12 (Mac-to-Mac part) into v1; the PRD trigger "when a second host exists" is met (azuredev, minim6).
- Decision (2026-12-08, owner): interface in the style of cmux.
- Decision (2026-12-08, Sofia, under the owner's full autonomy): target `TetherRemote`, product name "Tether Remote", bundle id `fr.lauriat.tether.remote`. It says what the app is for (remote hosts only) and keeps "Tether" (the host) distinct.
- Decision (2026-12-08, Sofia): its own device identity and paired-host store in its own Application Support (no App Group shared with TetherMac): a Mac may run both, and revoking one must not cut the other.
- Decision (2026-12-08, Sofia): pairing by pasted link first; camera QR deferred (laptop cameras pointed at another screen are awkward, and `tetherd pair` prints the link).
- Decision (2026-12-08, Sofia): no separate ux-epic run. The cmux model plus the existing ux-system vocabulary (status, approval card, empty and error states) settle the screens; a Sally pass stays available if the first story's window feels wrong.
- Decision (2026-12-08, Sofia): slicing in three stories on one code lane, tracer first. No whole-epic gate on E02/E04 (their open items are owner device trials); stories wait on the shipped stories they reuse instead.
- Source conflict: PRD D-3 keeps Mac-to-Mac driving out of v1 — superseded by the owner's 2026-12-07 request (Decision above).
