---
id: 5
type: story
title: "The two-week run reads the approval OKRs at Passable with a clean capture"
parent: epic-agent-approvals-push
covers: [R5]
after: [4]
refined: true
hitl: true
risk: medium
---

# The two-week run reads the approval OKRs at Passable with a clean capture

## Description

A metrics report reads host and client approval timings and receipts into OKR-3 and OKR-4, and the owner runs two weeks of real use plus a 24 h packet capture on Mac and iPhone; a person runs the capture and reports any mistaken approval.

The E03 exit measurement: the client's receipt and tap log, the reports that read OKR-3 and OKR-4, and the 24 h capture of OKR-5. A person runs two weeks of real use and the capture.

## Requirements

1. **The client logs receipts and taps** (R5)
   **Given** approval alerts reaching the iPhone
   **When** the app next runs
   **Then** it appends to its local `metrics.jsonl` each alert's `request_id`, its delivery time from the notification and, when tapped, the tap time, the card-shown time and the answer time; nothing is uploaded.

2. **Round-trip report** (R5)
   **Given** host and client `metrics.jsonl` from the run
   **When** `Scripts/approval-report.sh` reads them
   **Then** it prints the OKR-3 round-trip p90 over at least 30 approvals with the think-time between alert delivery and tap removed, and fails below Passable (p90 ≤ 10 s).

3. **Notification reliability report** (R5)
   **Given** the host's pushed approvals and the client's receipts over two weeks
   **When** the report reconciles them by `request_id`
   **Then** it prints the share received (OKR-4) and lists each missed one, and fails below 95%.

4. **Clean 24 h capture** (R5)
   **Given** a 24 h capture on the Mac and on the iPhone (remote virtual interface) during real use
   **When** `Scripts/capture-destinations.sh` summarises it
   **Then** it lists every destination and fails on any outside the paired peers, the tailnet and Apple's push service (OKR-5).

5. **No mistaken approvals** (R5)
   **Given** the two-week run
   **When** the owner reviews his answered approvals
   **Then** the report states the count of approvals he did not mean to grant, and it is 0.

## Boundaries

- Out: OKR-7 display freshness and OKR-6 timing (epic-multi-agent-cockpit story 4).

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-agent-approvals-push/epic-agent-approvals-push.md, section Requirements (R5)
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md (OKRs: OKR-3, OKR-4, OKR-5, OKR-7, counter-metrics)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-19, AD-20, Design paradigm telemetry hooks)

## Notes

- Verify: `bash Scripts/approval-report.sh <host metrics> <client metrics>` and `bash Scripts/capture-destinations.sh <pcap>` on fixture files first (a passing set and a failing set each), then on the real run; `swift test --package-path Packages/TetherClient` for the receipt log.
- hitl: the owner runs two weeks of real use, the 24 h capture on Mac and iPhone, and reports any mistaken approval.
- Handoff: extends the client `metrics.jsonl` writer from epic-ios-live-terminal story 3; epic-multi-agent-cockpit story 4 extends it too.
- Risk medium: it measures; a wrong report misleads the E03 exit but changes no behaviour.
