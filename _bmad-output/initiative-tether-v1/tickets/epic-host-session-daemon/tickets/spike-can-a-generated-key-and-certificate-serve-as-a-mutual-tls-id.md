---
id: 2
type: spike
title: "Can a generated key and certificate serve as a mutual-TLS identity on iOS 27 and macOS 27?"
parent: epic-host-session-daemon
covers: [R2]
after: []
refined: true
hitl: true
risk: high
---

# Can a generated key and certificate serve as a mutual-TLS identity on iOS 27 and macOS 27?

## Description

AD-9 assumes each Host and Device can mint a P-256 key in the Keychain, wrap it in a self-signed certificate made with swift-certificates, and load the pair as a `SecIdentity` into `sec_protocol_options_set_local_identity` for mutual TLS 1.3 in Network.framework. It also assumes, unverified, that Secure Enclave keys work for TLS client auth. If neither holds, AD-9's fallback applies: TLS 1.3 PSK derived by HKDF from the pairing secret, with the QR shape unchanged (spine Q-2).

Stories 8 (remote listener) and 9 (pairing) wait on this answer. A spike is already running in parallel with this tree; this ticket is its record.

## Approach

1. Build a throwaway prototype (outside `Packages/`, or in a scratch target) that mints a P-256 key, makes a self-signed certificate, builds a `SecIdentity`, and completes a loopback mutual-TLS 1.3 handshake with SPKI pinning in both verify blocks, on macOS 27 and on an iOS 27.2 simulator (and a device if the simulator diverges).
2. Repeat with a Secure Enclave key on a device that has one.
3. If both fail, prototype the PSK fallback handshake.
4. Time box: 2 working days. Good enough: one path works on both platforms with a passing handshake and a rejected wrong pin.
5. The owner signs off on the chosen path.

## Acceptance Criteria

1. **Candidates compared on what decides:** non-SE key, SE key and PSK, each marked works / fails per platform with the error seen.
   Verify: the result table in this ticket's Notes.
2. **The chosen path works for the cases that matter:** handshake succeeds with both pins, and fails when either SPKI differs.
   Verify: the prototype's test log, path recorded in Notes.
3. **The answer is recorded where stories 8 and 9 read it:** a dated `Decision:` on Q-2 in the epic's Notes, naming the identity path and whether Secure Enclave keys are used.
   Verify: _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, section Notes.
4. **The owner has accepted it.**
   Verify: the Decision line names the owner's acceptance and date.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, section Requirements (R2)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-9, Open questions Q-2, Owner resolutions)
- research — _bmad-output/initiative-tether-v1/inputs/tech-research.md, section 4 Pairing and auth
- spike — spikes/mtls/README.md

## Notes

- Decision: 2026-12-01 The spike ran in parallel, outside this tree. Result: the generated-key `SecIdentity` path works (6/6 scenarios, TLS 1.3, wrong pins rejected) on macOS 27.3 and the iOS 27.1 simulator; the PKCS#12 in-memory fallback also works; PSK not needed; Secure Enclave keys were not tested; not yet run on a physical device. Result table and logs: spikes/mtls/README.md, spikes/mtls/run-output.txt, spikes/mtls/run-output-ios-sim.txt. Owner acceptance: arch spine Owner resolutions (Q-2).
