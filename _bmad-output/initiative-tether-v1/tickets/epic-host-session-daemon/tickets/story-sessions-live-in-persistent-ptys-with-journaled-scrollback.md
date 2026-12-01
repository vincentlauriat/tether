---
id: 4
type: story
title: "Sessions live in persistent PTYs with journaled scrollback"
parent: epic-host-session-daemon
covers: [R4]
after: [3]
refined: false
hitl: false
risk: high
---

# Sessions live in persistent PTYs with journaled scrollback

## Description

TetherHost launches any command in a native PTY owned by a SessionActor with an 8 MiB ring and an on-disk scrollback journal; the session outlives readers, and after a host restart it is listed as exited(hostRestarted) with its journal intact.

## Requirements

Verify: swift test --package-path Packages/TetherHost passes the PTY spawn/echo, ring/journal checksum and restart-listing integration tests.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-4, AD-13, AD-14, Contract index host-storage)
