---
id: 1
type: story
title: "The iPhone pairs with a Mac by scanning its QR code"
parent: epic-ios-live-terminal
covers: [R1]
after: ['1.8', '1.9']
refined: true
hitl: true
risk: high
---

# The iPhone pairs with a Mac by scanning its QR code

## Description

On first launch the iPhone creates its own identity, scans the Mac's pairing QR, pins the host and proves the code over TLS, and keeps identity and host pins in its Keychain. A person scans a real QR on a real iPhone.

The phone half of UJ-4 against the host half built in story 1.9 and its contract `docs/protocol/pairing-v1.md`. It also gives TetherClient its device identity and host-pin store, which every later story uses to connect.

## Requirements

1. **Device identity is created once** (R1)
   **Given** a fresh install
   **When** the app starts for the first time
   **Then** it generates one P-256 identity and keeps the raw private key only in the iPhone Keychain (this device only, no identity item, per the E01 Q-2 decision)
   **And** after a relaunch the app reports the same `device_id`.

2. **Pairing welcome** (R1)
   **Given** no paired host
   **When** the app opens
   **Then** it shows the pairing welcome: "Pair with your Mac", the primary button "Scan code on your Mac" and the footnote "Tether connects directly. No account, no cloud."
   **And** the camera permission is asked only when the owner taps Scan, not earlier.

3. **A scan pairs the device** (R1)
   **Given** a live pairing QR on the Mac's Devices panel
   **When** the owner scans it
   **Then** the app parses the URI as `pairing-v1.md` specifies, connects to one of its addresses over TLS pinning the host SPKI from the QR, presents its own certificate and sends `PairComplete` with the proof
   **And** on success it shows "Paired with {host}" and stores the host id and SPKI pin in the Keychain and the addresses and port in its non-secret App Group cache
   **And** the device then appears in the Mac's Settings → Devices.

4. **Pairing failures change nothing** (R1)
   **Given** an expired or already-used code, a wrong proof refused by the host, or a QR that is not a `tether://pair` URI
   **When** the owner scans it
   **Then** the app shows one plain sentence (for an expired code: "This code expired. Show a new one on your Mac.") and stores nothing
   **And** a host whose certificate SPKI differs from the QR's pin is dropped before `PairComplete` is sent.

5. **A paired device reconnects without scanning** (R1)
   **Given** a paired device
   **When** the app is relaunched
   **Then** it connects over mutual TLS with its stored identity, sends `Hello` with its own `device_id`, and accepts the `Welcome` only from the pinned `host_id`.

6. **More than one host** (R1)
   **Given** one paired host
   **When** the owner uses Settings → Add Mac and scans another host's QR
   **Then** both hosts are kept with their own pins and addresses, and removing one in Settings deletes only its pins and cache.

7. **Permission denials keep pairing possible where they can** (R1)
   **Given** the camera or Local Network permission denied
   **When** the owner tries to pair
   **Then** with the camera denied the app explains why scanning is needed and links to the system settings; with Local Network denied, pairing goes ahead over the QR's Tailscale addresses.

8. **A revoked device says so** (R1)
   **Given** a device removed on the Mac (story 1.9)
   **When** the app tries to connect
   **Then** it shows the full-screen state "This {device} was removed from {host}." with the action Pair again, and stops retrying that host.

9. **Face ID gate setting** (R1)
   **Given** Settings → Security → "Require Face ID to open Tether" turned on (off by default)
   **When** the app returns to the foreground
   **Then** no session content shows until Face ID succeeds, while the connection itself resumes in the background of that prompt.

10. **Secrets stay on the device** (R1)
   **Given** a pairing run in a debug build
   **When** the app's logs, App Group container and caches are searched for the OTP and the private key
   **Then** neither appears anywhere.

## Boundaries

- Out until UXQ-3 is settled (initiative Source conflict): the 6-digit verification code, the Mac "Allow {device}?" prompt and manual code entry.
- Out: notification permission and push-token registration after pairing (epic-agent-approvals-push story 4).
- Must not change: the host side of pairing and its contract from story 1.9; a gap found there goes back to E01 as a bug.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/epic-ios-live-terminal.md, section Requirements (R1)
- contract — docs/protocol/pairing-v1.md (written by story 1.9)
- contract — docs/protocol/tsp-v1.md, section 6 (PairComplete)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-9, AD-13, Owner resolutions Q-2)
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#key-flows
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#permission-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#empty-and-error-states

## Notes

- Verify: `swift test --package-path Packages/TetherClient` (pairing against an in-process host with a test identity: good, expired, reused and wrong-host codes); `xcodegen generate`, then `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`, then the iOS tests on a concrete iOS 27.2 simulator picked from `xcrun simctl list devices available`.
- hitl: a person scans the Mac's QR with a real iPhone (the simulator has no camera), which needs a signed device build: the owner sets `DEVELOPMENT_TEAM` and enables the build.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Risk high: pairing is the trust root (INV-3). Extra check: a QR pointing at a second host whose certificate does not match the QR's SPKI never receives a proof.
- Assumption: the Face ID gate follows the epic's Assumption line (app setting, off by default); the owner confirms.
