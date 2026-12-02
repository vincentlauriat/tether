---
id: 3
type: story
title: "Sessions resume on the iPhone after background, lock or network change with nothing lost"
parent: epic-ios-live-terminal
covers: [R3, R7]
after: [2]
refined: true
hitl: true
risk: high
---

# Sessions resume on the iPhone after background, lock or network change with nothing lost

## Description

The client reconnects on foreground and on network change, replays what it missed, shows abnormal link states in a capsule, queues and caps input, marks gaps, and logs resume timings; a person runs the OKR-2 and network-change trials on a real iPhone over Tailscale.

Step 6 and the climax of UJ-1: this story carries OKR-2 and the client part of OKR-1, so it comes right after the first attach. A person runs the timed trials on a real iPhone over Tailscale and LAN.

## Requirements

1. **Reconnect triggers** (R3)
   **Given** an attached session
   **When** the app returns to the foreground, or the network path changes while it is visible
   **Then** it reconnects at once and then with backoff from 0.1 s doubling to 5 s with ±20% jitter
   **And** a backgrounded app makes no connection attempt and runs no timer (battery counter-metric).

2. **Resume loses and repeats nothing** (R3)
   **Given** a session that produced output and received typed input while the link was down
   **When** the link comes back
   **Then** `Hello.resume` carries each attached session's cursors, missed output is replayed, and the rendered transcript equals the host's output with no byte missing or repeated
   **And** no keystroke is applied twice.

3. **Capsules for abnormal states only** (R3)
   **Given** a link lost and regained
   **When** the states pass
   **Then** "Reconnecting…" appears only after a 1 s grace, "Resumed. Nothing was lost." shows for 2 s when the replay was non-empty or the gap exceeded 10 s, and a connected link shows no chrome.

4. **Input queue is capped and visible** (R3)
   **Given** the link reconnecting
   **When** the owner types
   **Then** keystrokes queue in order and the capsule shows "{n} keys queued"; beyond 256 bytes input is refused with a warning haptic; Cancel in the capsule discards the queue; on resume the queue is sent once, then input is live.

5. **Lost output is marked, never hidden** (R3)
   **Given** a gap larger than the host's ring
   **When** the client resumes
   **Then** it renders the host snapshot, inserts the gap marker "── {n} lines not available ──" and shows "Resumed. Some older output was trimmed."

6. **Asleep or unreachable host** (R3)
   **Given** a host that does not answer after retries
   **When** the owner looks at the terminal
   **Then** the last screen stays visible with the capsule "{host} is asleep or offline. Tether reconnects when it's back." and Retry; input is disabled; the app reconnects without a tap when the host answers again.

7. **Relaunch shows the last screen** (R3)
   **Given** the app killed while attached
   **When** the owner reopens it
   **Then** the terminal shows its last cached screen dimmed under "Connecting to {host}…", then goes live from its stored cursor.

8. **Resume timings are recorded** (R7)
   **Given** any resume
   **When** it completes
   **Then** the client emits `resume.start` and `first.frame` signposts and appends one line to its local `metrics.jsonl` (time, address kind LAN or Tailscale, duration)
   **And** `Scripts/resume-report.sh` reads an exported `metrics.jsonl` and prints p90 per address kind; nothing is uploaded.

9. **OKR-2 and network-change trials on a real iPhone** (R3, R7)
   **Given** a real iPhone attached to a busy session
   **When** a person runs 50 resumes over Tailscale and 50 on LAN, then Wi-Fi↔cellular ×10 and app kill ×10
   **Then** the report reads p90 ≤ 5 s over Tailscale and ≤ 3 s on LAN, and every run ends with the rendered output matching the session's `scrollback.log` checksum
   **And** during the trials the iPhone contacts only the host's addresses, and Settings → Battery shows Tether under 2% for a day of normal use.

## Boundaries

- Out: the Mac sleeping for good (no server can wake it, INV-2); the app only reconnects once the host answers.
- Must not change: host resume semantics in `docs/protocol/tsp-v1.md` section 8; a mismatch found here is a host bug for E01.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/epic-ios-live-terminal.md, section Requirements (R3, R7)
- contract — docs/protocol/tsp-v1.md, section 8 (Resume semantics)
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md (OKRs: OKR-1, OKR-2, OKR-5, counter-metrics)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-5, AD-7, AD-19, Design paradigm telemetry hooks)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#connection-and-resume
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#voice-and-tone

## Notes

- Verify: `swift test --package-path Packages/TetherClient` (reconnect, replay, snapshot-gap and input-queue tests against a fake host); `xcodegen generate`, then `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`, then the iOS tests on a concrete iOS 27.2 simulator picked from `xcrun simctl list devices available`.
- hitl: a person runs the OKR-2 and network-change trials on a real iPhone over Tailscale and LAN, exports `metrics.jsonl` (share sheet or Xcode container download) and reads the battery figure.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Handoff: the client `metrics.jsonl` writer and report built here are reused by epic-agent-approvals-push story 5 and epic-multi-agent-cockpit story 4.
- Risk high: OKR-2 is the product promise. Extra check: run the Wi-Fi↔cellular part with a session printing a counter every 10 ms and confirm the counter has no gap or repeat.
