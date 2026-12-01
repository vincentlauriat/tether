---
id: 1
type: story
title: "A clean checkout builds both apps and passes every gate"
parent: epic-host-session-daemon
covers: [R1, R10]
after: []
refined: false
hitl: false
risk: medium
---

# A clean checkout builds both apps and passes every gate

## Description

The repository skeleton exists: XcodeGen project, four local SwiftPM packages with five library targets, Mac and iOS app shells and tetherd, MIT licence and licence and telemetry gates, all green from a clean checkout.

## Requirements

Verify: From a fresh clone: xcodegen generate, the TetherMac build-and-test, the TetheriOS simulator build, swift test in each package and Scripts/check-licenses.sh all exit 0; the licence gate fails on a GPL fixture.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-1, AD-2, AD-15, AD-16, AD-19, AD-20, Structural seed and operations, Stack)
