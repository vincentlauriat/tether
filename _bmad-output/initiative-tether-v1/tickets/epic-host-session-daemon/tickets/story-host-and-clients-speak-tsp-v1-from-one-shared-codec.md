---
id: 3
type: story
title: "Host and clients speak TSP v1 from one shared codec"
parent: epic-host-session-daemon
covers: [R3]
after: [1]
refined: false
hitl: false
risk: medium
---

# Host and clients speak TSP v1 from one shared codec

## Description

The TSP v1 wire spec is written and TetherCore encodes and decodes every v1 frame, with the out_seq ring, replay-window and input-dedupe math, proven by round-trip and fuzz tests.

## Requirements

Verify: swift test --package-path Packages/TetherCore passes the codec round-trip, fuzzed-frame, oversize-frame and seq/ring/dedupe suites; docs/protocol/tsp-v1.md lists every v1 message with its type code and fields.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-6, AD-7, Consistency conventions, Contract index)
