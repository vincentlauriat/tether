---
id: 2
type: spike
title: "Can a generated key and certificate serve as a mutual-TLS identity on iOS 27 and macOS 27?"
parent: epic-host-session-daemon
covers: [R2]
after: []
refined: false
hitl: true
risk: high
---

# Can a generated key and certificate serve as a mutual-TLS identity on iOS 27 and macOS 27?

## Description

Settles Q-2: whether a P-256 key (Secure Enclave or not) plus a swift-certificates certificate loads as a SecIdentity for Network.framework mutual TLS, or whether the PSK fallback of AD-9 applies. A person reviews the result; it runs in parallel with the skeleton.

## Requirements

Verify: The spike note records the outcome per platform with the prototype's test log, and AD-9's Q-2 has a dated Decision line in this epic's Notes.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-9, Open questions Q-2)
- research — _bmad-output/initiative-tether-v1/inputs/tech-research.md, section 4 Pairing and auth
