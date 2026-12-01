---
id: 9
type: story
title: "The owner pairs and revokes devices from the Mac"
parent: epic-host-session-daemon
covers: [R9]
after: [7, 8]
refined: true
hitl: false
risk: high
plan_checkpoint: true
---

# The owner pairs and revokes devices from the Mac

## Description

Mac Settings → Devices shows a single-use QR valid 5 minutes, the host verifies the device's pairing proof and stores it, and Remove revokes it and cuts its live connections.

The host half of UJ-4, adding the pairing-mode exception to story 8's listener and Pair Device to story 6's menu bar; E02 builds the phone half against the contract this story writes (`docs/protocol/pairing-v1.md`).

## Requirements

1. **Pairing contract written** (R9)
   **Given** AD-9
   **When** `docs/protocol/pairing-v1.md` is read
   **Then** it specifies the `tether://pair` URI fields (v, host, spki, addrs, port, otp, exp), the pairing-mode connection and the `PairComplete` proof `HMAC-SHA256(otp, "tether-pair-v1" ‖ host_spki ‖ device_spki ‖ nonce)`.

2. **QR panel** (R9)
   **Given** Settings → Devices → Pair a Device (or Pair Device in the menu bar)
   **When** the panel opens
   **Then** it shows a black-on-white QR with a 5-minute countdown carrying the host's LAN and Tailscale addresses, regenerates on expiry, and Esc or Cancel invalidates the code at once.

3. **Pairing-mode connection is narrow** (R9)
   **Given** an unknown device certificate
   **When** it connects to 7341
   **Then** the host accepts the handshake only while a live, unused code exists, allows only `PairComplete` on that connection, and closes it after the answer; with no live code it is dropped during the handshake as in story 8.

4. **Valid proof pairs the device** (R9)
   **Given** a fresh code
   **When** a test device sends a correct `PairComplete`
   **Then** the host records its SPKI, name and `paired_at` in `devices.json` (atomic write) and the device appears in Settings → Devices.

5. **Bad, expired or reused codes are refused** (R9)
   **Given** a wrong proof, a code older than 5 minutes, or a code already used once
   **When** a device tries to pair
   **Then** pairing fails with a typed error and `devices.json` is unchanged.

6. **Revocation is immediate** (R9)
   **Given** a paired device with a live connection
   **When** the owner clicks Remove for it
   **Then** its record is deleted, its live connections close at once, and its next connection is refused during the handshake.

7. **Secrets stay out of logs and files** (R9)
   **Given** a pairing run
   **When** logs and the storage root are searched for the OTP
   **Then** it appears nowhere.

## Boundaries

- Out until the initiative Source conflict (AD-9 vs EXPERIENCE.md UJ-4, UXQ-3) is settled: the 6-digit verification code, the "Allow {device}?" prompt and manual code entry.
- Client-side scanning and storage of host pins are E02.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-host-session-daemon/epic-host-session-daemon.md, section Requirements (R9)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md, section Components (pairing code panel)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#key-flows (UJ-4)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#mac
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-9, AD-13, Contract index pairing-v1)

## Notes

- Verify commands: `swift test --package-path Packages/TetherHost` (pairing with a test identity), `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test`, then the QR panel by hand.
- Risk high: pairing is the trust root (INV-3, INV-7). Extra check: confirm a proof bound to another host's SPKI is refused.
