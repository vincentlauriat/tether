---
id: 10
type: story
title: "The soak proves sessions survive the OKR-1 torture run"
parent: epic-host-session-daemon
covers: [R10]
after: [6]
refined: true
hitl: true
risk: medium
---

# The soak proves sessions survive the OKR-1 torture run

## Description

Scripts/soak.sh drives sleep/wake, network change and client kill against live host sessions and compares their output with scrollback.log, plus the clean-exit check, and reads back the resume metrics story 5 records. A person runs it on the real Mac.

This is the epic's exit gate (E01 Done when, Q-1 amendment). It delivers the soak, the clean-exit check and the readout part of R10, plus a small scriptable soak client on `HostConnection` that attaches, checksums what it renders, and can be killed. Person's step: the owner runs the soak on his Mac, which sleeps and wakes it.

## Requirements

1. **Torture run** (R10)
   **Given** at least 10 host sessions producing known, checksummed output and no tmux installed
   **When** `Scripts/soak.sh` runs sleep/wake ×10 (via `pmset`), Wi-Fi off/on ×10 and local client kill ×10
   **Then** it reports per session whether it is still alive and whether the client-rendered checksum equals the `scrollback.log` checksum, and a summary percentage
   **And** the run reads ≥ 95% (OKR-1 Passable).

2. **Clean-exit check** (R10)
   **Given** running sessions
   **When** the soak restarts tetherd
   **Then** it confirms every session is listed as `exited(hostRestarted)` with 100% of its journaled scrollback readable.

3. **Local metrics only** (R10)
   **Given** a soak run
   **When** it finishes
   **Then** `metrics.jsonl` holds the resume timings (`resume.start` → `first.frame`) and the script prints the p90 resume time for the soak client.

4. **Energy counter-metric** (R10)
   **Given** the host idle with no client for 10 minutes after the run
   **When** the owner checks Activity Monitor and `pmset -g assertions`
   **Then** tetherd shows no "High" energy impact and holds no sleep assertion.

5. **Result recorded** (R10)
   **Given** a finished run
   **When** the owner reads the epic's Notes
   **Then** a dated line records the survival percentage, the clean-exit result and the p90 resume time.

## Boundaries

- Network-change survival with a remote iPhone client attached is measured in E02.
- Nothing is uploaded (INV-2).

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, sections Requirements (R10), Done when
- prd — _bmad-output/initiative-tether-v1/prd-tether-v1/prd-tether-v1.md, section OKRs (OKR-1, OKR-2, counter-metrics)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-17, AD-20, Design paradigm telemetry hooks, Owner resolutions Q-1)

## Notes

- Verify commands: `Scripts/soak.sh` on the owner's Mac; `pmset -g assertions`; Activity Monitor Energy tab.
- Assumption: `pmset sleepnow` with a scheduled wake (`pmset schedule wake`) needs admin rights; the owner runs the script with them.
