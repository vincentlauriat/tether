---
title: 'The last active client owns the terminal size'
type: feature
ticket: '5'
created: '2026-12-02'
status: built
baseline_revision: '6b58083e1c50806d9340677266cec2223474c52a'
route: full
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: true
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/tickets/story-the-last-active-client-owns-the-terminal-size.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md'
  - '{project-root}/docs/protocol/tsp-v1.md'
warnings: [oversized]
deferred:
  - summary: >-
      The Mac non-owner (letter-boxed, or scaled through the container's bounds) is checked by unit tests only, not
      by a screenshot or by hand next to a real iPhone.
    evidence: |-
      The e2e drives the Mac side with the TetherClient helper, not Tether.app; `TetherMacTests` checks the pinned
      grid and the focus claim through `windowDidBecomeKey`. The bounds-zoom path (Mac window smaller than the
      owner's grid) and legacy scrollers (cell width estimate) were not seen on screen.
    location: >-
      Packages/TetherUI/Sources/TetherUI/Terminal/SwiftTermSurface.swift (GridContainer, macOS)
    severity: low
---

<intent-contract>

## Intent

**Problem:** With the Mac and an iPhone attached to one session, every `Resize` is applied, so the two clients fight
over `TIOCSWINSZ`; nobody announces who owns the size and a non-owner reflows its grid to a size it does not have.

**Approach:** AD-8 read literally: the host records the last `Input`/`Resize` sender per session as the size owner,
applies that device's size, and announces `size_owner` in `SessionUpdate`/`SessionInfo`. Clients compare it with their
own device id; a non-owner pins its grid to the owner's cols×rows, letter-boxed (scaled down when it does not fit),
does not answer terminal queries, and claims ownership (Resize, then Input) when the user types, resizes or focuses.

## Boundaries & Constraints

**Always:** TSP v1 catalogue unchanged (`size_owner` is the existing optional field); single-client behaviour and the
story 1.5 tests unchanged; the owner leaving keeps the size and the owner id until another client acts; the e2e uses
the smoke tetherd (temp dir, memory keystore, loopback only), never the Mac's clipboard or real data.

**Never:** a new message type; "smallest device wins"; resizing the PTY on detach; the cockpit "attached on another
device" glyph (epic-multi-agent-cockpit 4.1); iPad split view (2.6).

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----------|--------------|---------------------------|----------------|
| First resize | one client, no owner | PTY resized, `SessionUpdate{cols,rows}` then `SessionUpdate{size_owner}` | — |
| Input transfers | Mac owns 100×30, phone (last asked 45×25) types | owner = phone, PTY 45×25, both updates broadcast | phone never sent a size: owner changes, size kept |
| Resize transfers | phone owns, Mac sends Resize 120×40 | owner = local, PTY 120×40 | zero cols/rows ignored |
| Owner detaches | Mac owner disconnects | size and owner unchanged | — |
| Same owner repeats | owner resends same size | nothing broadcast | — |
| Non-owner query answer | DA1 in live output on a pinned surface | not answered (owner answers) | — |

</intent-contract>

## Code Map

- `Packages/TetherHost/Sources/TetherHost/Session/SessionActor.swift` -- `resize(cols:rows:)` (L168), `acceptInput` (L241), `info` (L105): add `sizeOwner`, per-device last requested size, `resize(cols:rows:device:)`, ownership claim on input.
- `Packages/TetherHost/Sources/TetherHost/Server/ConnectionActor.swift` -- `.resize` (L301) and `.input` (L292): pass `deviceID`.
- `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalSurface.swift` -- protocol: add `fittingSize`, `pinnedGrid`, `hostView`.
- `Packages/TetherUI/Sources/TetherUI/Terminal/SwiftTermSurface.swift` -- container view that letter-boxes/scales a pinned grid; suppress engine answers and grid-driven `onResize` while pinned; cell size from `getOptimalFrameSize()`/`terminalDimensions`.
- `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalSessionModel.swift` -- `deviceID` from control, `isSizeOwner`, `syncGrid()` on every session change, claim on typed/focused/becameLive with `fittingSize`.
- `Packages/TetherUI/Sources/TetherUI/Host/HostLink.swift`, `RemoteHostLink.swift` -- `TerminalSessionControl.deviceID` (default `nil` in an extension, so mocks stay valid).
- `Apps/TetherMac/TerminalWindowController.swift` -- embed `surface.hostView`; first responder stays `surface.view`.
- `Apps/TetheriOS/TerminalScreen.swift`, `RootView.swift` -- embed `hostView`; DEBUG: a `tmp/tether-debug-type` trigger file typed through the surface, and `tmp/tether-size.json` (owner flag, pinned grid, fitting size).
- `Packages/TetherClient/Tests/TetherClientTests/PairingE2EHelperTests.swift` -- actions `drive` (attach, optional resize, optional input, hold, disconnect) and `info`.
- Tests to mirror: `LocalAttachTests.resizeReachesThePTY` (L331), `RemoteTerminalTests` (two devices over TLS), `TerminalSessionModelTests` fakes.

## Tasks & Acceptance

**Execution:**
- [x] `SessionActor.swift`, `ConnectionActor.swift` -- ownership rules -- AD-8 on the host.
- [x] `Packages/TetherHost/Tests/TetherHostTests/SizeOwnershipTests.swift` -- actor-level matrix + Mac (local) and phone (TLS) on one session: updates reach both, `stty size` follows the last active, detach keeps the size -- AC1, 2, 5, 6.
- [x] `TerminalSurface.swift`, `SwiftTermSurface.swift` -- pinned grid, letter-box/scale, `fittingSize`, `hostView`, no query answers while pinned -- AC4.
- [x] `TerminalSessionModel.swift`, `HostLink.swift`, `RemoteHostLink.swift` -- owner tracking and claims -- AC1–4.
- [x] `TerminalSessionModelTests.swift`, `SwiftTermSurfaceTests.swift` -- pinned when another device owns, Resize-before-Input claim, focus claim, a pinned grid keeps cols×rows when the view resizes.
- [x] `Apps/TetherMac/TerminalWindowController.swift`, `Apps/TetheriOS/TerminalScreen.swift`, `RootView.swift` -- embed `hostView`; DEBUG hooks -- AC3, 4.
- [x] `PairingE2EHelperTests.swift`, `Scripts/e2e-ios-size.sh` -- simulator + Mac-side helper on one session; screenshots `docs/screenshots/ios-size-*.png`.

**Acceptance Criteria:**
- Given the Mac and the iPhone on one session, when either sends Input or Resize, then `stty size` on the host shows that client's grid and both receive `size_owner` naming it.
- Given the Mac owns the size, when it disconnects, then the PTY size and `size_owner` stay until the iPhone acts.
- Given the iPhone does not own the size, when it renders, then its grid is the owner's cols×rows, scaled to fit, framed, not reflowed (screenshot).
- Given the iPhone types while not the owner, then it becomes owner and the PTY takes its grid.
- Given a Mac terminal window becomes key, then it sends its size and becomes owner (`focused()` test).

## Implementation Notes

- Host: `SessionActor.resize(cols:rows:device:)` and a claim in `acceptInput` (owner + per-device requested size); a transfer emits the size update, then `SessionUpdate{size_owner}`. `resizeReachesThePTY` unchanged and green.
- Client: `TerminalSurface` gains `fittingSize`, `pinnedGrid`, `hostView`; `SwiftTermSurface` wraps the terminal in `GridContainer` (centred, hairline frame, iOS scale on an inner view, Mac bounds zoom) and drops engine answers while pinned. `TerminalSessionModel` pins from `session.sizeOwner` vs `control.deviceID`, claims (Resize then Input) on typing or Mac focus, and skips the forced size on resume while another device owns it.
- e2e: `Scripts/e2e-ios-size.sh` (helper actions `info`, `drive`; app DEBUG `tether-size.on`/`tether-debug-type`). A test probe that prints `stty size` on SIGWINCH observes the PTY without claiming.

- Plan checkpoint: pre-approved by the caller when consistent with AD-8, TSP v1 and EXPERIENCE.md (letter-boxed non-owner). Checked: AD-8 rule bullets 1–4 map to host claim, pinned grid, `SessionUpdate{size_owner}`, `focused()`; TSP §4/§5 already carry `size_owner`, no new type; EXPERIENCE.md#agent-and-session-status-vocabulary "the others show the grid letterboxed" (its "smallest wins" assumption is superseded by the 2026-12-01 Decision). Approved 2026-12-02.
- Workflow deviation: the caller forbids sub-agents, so this run implements and reviews inline (review: quick).

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- verdicts: 4 findings — high 0, medium 1, low 2, false 1, maybe-false 0 (quick review done inline: the caller forbids sub-agents)
- findings:
  - `[medium]` `[patch]` e2e helper typed before the attach's `InputAck`, so a second Mac run's input was numbered from 0 and dropped as a resend (the claim still happened) — helper now waits for the `InputAck` before typing; e2e step 4 green.
  - `[low]` `[patch]` e2e read the PTY size while the iPhone keyboard was still sliding in (54x30 then 54x27) — `settle_phone` waits for grid, last SIGWINCH and host record to agree for 2 s.
  - `[low]` `[defer]` Mac letter-box/scale not seen on screen — see `deferred`.
  - `[false]` "a Resize from a non-owner applies twice (resize then claim)" — the second call finds `meta` unchanged and emits nothing; `TIOCSWINSZ` with the same size sends no SIGWINCH (`onlyChangesAreAnnounced`).

## Design Notes

- Two `SessionUpdate`s on a transfer (size first, then `size_owner`) keep `resizeReachesThePTY`'s exact-match unchanged and let the new owner see its size before it unpins; the old owner pins to the already-received size.
- Input claims and applies that device's last requested size (the host remembers it per device); the client also sends `Resize(fittingSize)` before the first input as a non-owner, so a container changed while pinned is not stale.
- `onResize` keeps one meaning for the model: "the size this view would take". Unpinned it is SwiftTerm's `sizeChanged`; pinned it comes from the container's fit, and SwiftTerm's own size changes (to the pinned grid) are not reported.
- When to send (client): with `size_owner` nil or this device, as today. With another owner, the fitting size is only stored; it is sent as part of a claim: `Resize` then `Input` on a keystroke, or Mac `focused()` (windowDidBecomeKey). `becameLive` skips its forced send then, so an idle phone that resumes never steals the size, and a pin's own relayout never bounces ownership.
- `TerminalSessionControl.deviceID` is a protocol requirement with a `nil` default (dynamic dispatch through `any`); `RemoteHostLink` reports the TLS identity id that went into `Hello`, the Mac link `local`. Host tests compare `size_owner` with `device.identity.id`.
- AC5 is observed with a non-claiming probe (`SessionList` through the helper's `info`, and a session that prints its size on SIGWINCH), never by typing.
- Pinned frame: cols×cell + half a cell (SwiftTerm floors); iOS scales a wrapper view, not the terminal view (pinch preview owns its transform); the pinned flag is an `Atomic` read in `send(source:data:)`.
- A pinned surface drops engine answers like a replay: two clients answering a CPR would flap ownership.

## Verification

**Commands:**
- `swift test --package-path Packages/{TetherCore,TetherClient,TetherHost,TetherUI}` -- all pass.
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh` and `Scripts/tests/run-gate-tests.sh` -- pass.
- `xcodegen generate`; `xcodebuild -scheme TetheriOS -destination 'generic/platform=iOS Simulator' build`; `Scripts/test-ios.sh`; `xcodebuild -scheme TetherMac -destination 'platform=macOS' build test` -- exit 0.
- `Scripts/e2e-ios-{pairing,terminal,resume,clipboard}.sh` and `Scripts/e2e-ios-size.sh --shots docs/screenshots` -- `e2e: OK`.

**Manual checks (if no CLI):**
- Look at `docs/screenshots/ios-size-*.png`: the non-owner grid is the Mac's, framed and scaled, not reflowed.

## Auto Run Result

Status: built

- Summary: AD-8 size ownership: the last `Input`/`Resize` sender owns the PTY size, `size_owner` reaches every client, non-owners letter-box (scale down) the owner's grid, the size stays when the owner leaves.
- Files: `SessionActor.swift`, `ConnectionActor.swift` (host rule); `TerminalSurface.swift`, `SwiftTermSurface.swift` (pinned grid, `hostView`); `TerminalSessionModel.swift`, `HostLink.swift`, `RemoteHostLink.swift` (owner tracking, claims); `TerminalWindowController.swift`, `TerminalScreen.swift`, `RootView.swift` (embed `hostView`, DEBUG hooks); tests `SizeOwnershipTests`, `SizeOwnershipModelTests`, `SwiftTermSurfaceTests`, `TetherMacTests`; `PairingE2EHelperTests` (`info`, `drive`); `Scripts/e2e-ios-size.sh`; `docs/screenshots/ios-size-{1-owner,2-not-owner,3-owner-again}.png`.
- Verification: `swift test` TetherCore/Client/Host/UI green; gates + gate self-test green; `xcodegen generate`; TetheriOS sim build and `Scripts/test-ios.sh` green; TetherMac `build test` exit 0; e2e pairing, terminal, resume, clipboard and size `e2e: OK`.
- Review: 2 patches (e2e harness), 1 deferred (Mac letter-box not seen on screen), 1 rejected as false.
