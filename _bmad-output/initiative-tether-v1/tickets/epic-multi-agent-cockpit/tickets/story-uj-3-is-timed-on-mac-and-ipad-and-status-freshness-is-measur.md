---
id: 4
type: story
title: "UJ-3 is timed on Mac and iPad and status freshness is measured"
parent: epic-multi-agent-cockpit
covers: [R4]
after: [3]
refined: true
hitl: true
risk: low
---

# UJ-3 is timed on Mac and iPad and status freshness is measured

## Description

Host and clients record state-change and state-shown timestamps, a report reads the display lag over 100 changes, a fixture of five sessions supports the timed time-to-spot trial, and each device keeps a local launch count; a person runs the timed trials.

The E04 exit measurement for OKR-6 and OKR-7, plus the local launch count that OKR-8 reads 4 weeks after v1. A person runs the timed trials.

## Requirements

1. **State-shown timestamps** (R4)
   **Given** a status change shown on a client
   **When** the row renders it
   **Then** the host has emitted a `state.change` signpost and a `metrics.jsonl` line for that agent_state change, the client emits a `state.shown` signpost and a `metrics.jsonl` line matching the host's `state.change` line for that session and change; nothing is uploaded.

2. **Freshness report** (R4)
   **Given** host and client `metrics.jsonl` from at least 100 state changes
   **When** `Scripts/cockpit-report.sh` reads them
   **Then** it prints the OKR-7 lag p90 per client, corrected for the clock offset estimated from `Ping`/`Pong` (this story adds an optional `received_at` to `Pong`, documented in `tsp-v1.md`), and fails above 3 s.

3. **Time-to-spot fixture** (R4)
   **Given** the owner ready to run the trial
   **When** he starts `Scripts/cockpit-fixture.sh`
   **Then** five sessions run on the host and one of them raises an approval at a random moment, so the trial can be repeated.

4. **Timed trials** (R4)
   **Given** the fixture running
   **When** the owner runs 10 trials on the Mac and 10 on the iPad, each from opening the cockpit to selecting the waiting session
   **Then** the apps log each trial's time and the report prints them, each at most 5 s (OKR-6 Passable).

5. **Local launch count** (R4)
   **Given** each app
   **When** it is launched
   **Then** it counts launches per day on the device and shows the count in Settings → About; the count is never sent anywhere.

## Boundaries

- Out: the owner's OKR-8 self-report, read 4 weeks after v1.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-multi-agent-cockpit/epic-multi-agent-cockpit.md, section Requirements (R4)
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md (OKRs: OKR-6, OKR-7, OKR-8)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-12, AD-19, Design paradigm telemetry hooks)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#key-flows

## Notes

- Verify: `bash Scripts/cockpit-report.sh` on fixture metrics (a passing and a failing set) then on real runs; `swift test --package-path Packages/TetherHost` (state.change lines, Pong received_at); `swift test --package-path Packages/TetherClient` and `swift test --package-path Packages/TetherUI`; `xcodegen generate`, then `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` and `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`.
- hitl: the owner runs the 10 + 10 timed trials on the Mac and a real iPad.
- Handoff: reuses the client `metrics.jsonl` writer from epic-ios-live-terminal story 3 (also extended by epic-agent-approvals-push story 5).
- Risk low: it measures; it changes no behaviour.
