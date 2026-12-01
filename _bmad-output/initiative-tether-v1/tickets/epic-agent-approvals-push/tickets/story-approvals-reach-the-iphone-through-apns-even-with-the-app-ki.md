---
id: 4
type: story
title: "Approvals reach the iPhone through APNs even with the app killed"
parent: epic-agent-approvals-push
covers: [R4]
after: [3]
refined: true
hitl: true
risk: high
---

# Approvals reach the iPhone through APNs even with the app killed

## Description

The owner imports his .p8 key on the Mac, the iPhone registers its push token, and the host sends content-free alerts for approvals and needs-input moments; tapping one opens the app at the real request. A person imports the key and checks real delivery on a real iPhone.

The serverless push leg of UJ-2 (AD-11): content-free alerts sent straight from the Mac, and a tap that lands on the real request in the app. A person imports the `.p8` key and checks real delivery on a real iPhone with the app killed.

## Requirements

1. **The owner's key stays in the Mac Keychain** (R4)
   **Given** Mac Settings → Notifications
   **When** the owner imports his `.p8` file with its key id and team id
   **Then** the app sends `host.key_import` over the Unix socket, the host stores the key only in the login Keychain and the row shows "Push ready"
   **And** the key is never copied into the storage root, logs or the repository.

2. **The iPhone registers its token** (R4)
   **Given** a just-paired iPhone
   **When** pairing succeeds
   **Then** the app shows the pre-prompt "Get approval requests even when Tether is closed", then asks for notification permission, registers with APNs and sends `PushRegister` with token, environment (sandbox for debug builds, production for TestFlight) and bundle id, which the host keeps per device in `devices.json`.

3. **Alerts carry no content** (R4)
   **Given** an Approval raised, or a session moving to `waiting_for_input` or to the hook-silent or non-zero-exit Error case, for a device with a valid token and no foreground connection
   **When** the host pushes
   **Then** the payload holds only fixed strings, `thread-id` set to the opaque host id, `interruption-level` `time-sensitive` for approvals, and the opaque `request_id` or session reference, as `docs/contracts/push-payload.md` writes down
   **And** it contains no tool, command, path, project or session name.

4. **Signed and sent straight from the Mac** (R4)
   **Given** a push to send
   **When** `PushService` sends it
   **Then** it signs an ES256 JWT with the key and reuses it for 40 minutes, sends HTTP/2 over one reused `URLSession` to `api.sandbox.push.apple.com` or `api.push.apple.com` by the token's environment, and contacts no other destination (AD-19).

5. **Dead tokens are dropped** (R4)
   **Given** APNs answers `BadDeviceToken` or `Unregistered`
   **When** the host reads the answer
   **Then** the token is marked invalid and no longer counts as a way to reach the device for the no-decision rule.

6. **A tap opens the real request** (R4)
   **Given** an approval alert on an iPhone whose app was killed
   **When** the owner taps it
   **Then** the app opens, resumes TSP, receives that pending `ApprovalRequest` (story 3 criterion 6) and shows its approval card; if it was answered meanwhile the card shows that result instead
   **And** delivered alerts for resolved requests are removed the next time the app runs.

7. **Notification settings and denial** (R4)
   **Given** the iPhone's Settings → Notifications
   **When** the owner looks at it
   **Then** approvals, waiting-for-input and errors are on, and turn finished and done are off by default; with notifications denied, the Inbox shows "Notifications are off. You'll only see approvals while Tether is open." with a link to the system settings.

8. **Real delivery with the app killed** (R4)
   **Given** a real iPhone with the app killed and the Mac awake
   **When** a Claude Code session asks for approval
   **Then** the alert arrives, its tap opens that approval, and answering it resumes the agent.

## Boundaries

- Out (v1, parked D-2): encrypted payloads, the Notification Service Extension and Approve/Deny notification actions.
- Out: a self-hosted relay; `PushTransport` keeps the seam (AD-11).
- Must not change: the in-app answer path of story 3.

## References

- parent — _bmad-output/initiative-tether-v1/tickets/epic-agent-approvals-push/epic-agent-approvals-push.md, section Requirements (R4)
- architecture — _bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md (AD-11, AD-13, AD-19, Structural seed and operations iOS entitlements)
- contract — docs/protocol/tsp-v1.md, section 6 (PushRegister, host.key_import)
- research — _bmad-output/initiative-tether-v1/inputs/tech-research.md, section 5
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#permission-states
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#approval-flow
- design — _bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md#mac

## Notes

- Verify: `swift test --package-path Packages/TetherHost` (PushService against a stub transport: JWT shape and 40-minute reuse, payload contents, token invalidation, sandbox vs production host); `xcodegen generate`, then `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` and `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`, then the iOS tests on a concrete iOS 27.2 simulator picked from `xcrun simctl list devices available`.
- hitl: the owner imports his `.p8` key on the Mac, enables the push and time-sensitive entitlements with his team in `project.yml`, and checks real delivery on his iPhone with the app killed.
- Every `xcodebuild` check waits on SwiftTerm's build-tool plugin being trusted once in Xcode (story 1.1 is blocked on it).
- Decision: 2026-12-01 AD-11 wins over UJ-2 / UXD-7 for v1 (owner): no notification actions; the decision happens in-app.
- Assumption: the waiting-for-input and error alerts use fixed strings chosen in `push-payload.md` (for example "A session is waiting for your input"), following AD-11's pattern.
- Assumption: the "Push ready" row text is not in EXPERIENCE.md; the builder may adjust it to the Voice and Tone rules.
- Handoff: uses story 1's hook-silent mark for the error alert.
- Risk high: a wrong payload leaks content through Apple (INV-2). Extra check: dump every payload sent during the real-device test and confirm none contains the session's cwd or command.
