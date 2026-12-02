---
title: 'The iPhone terminal takes gestures, clipboard and paste like a native terminal'
type: feature
ticket: '4'
created: '2026-12-02'
status: built
baseline_revision: '9d51e4a58e2db8001d0b94d816c478ab8c29d013'
route: full
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick-inline]
review_loop_iteration: 0
followup_review_recommended: true
context:
  - '{project-root}/_bmad-output/initiative-tether-v1/tickets/epic-ios-live-terminal/tickets/story-the-iphone-terminal-takes-gestures-clipboard-and-paste-like.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/EXPERIENCE.md'
  - '{project-root}/_bmad-output/initiative-tether-v1/ux-system-tether-v1/DESIGN.md'
warnings: [oversized]
deferred:
  - summary: >-
      Gestures, loupe/handles, the edit menu, pinch, IME composition with a real CJK keyboard and the VoiceOver rotor
      and actions are checked by unit tests and builds, not by hand on a device.
    evidence: |-
      The e2e drives OSC 52 and paste only; touch gestures and VoiceOver cannot be scripted with simctl. SwiftTerm posts
      `layoutChanged` after output frames (vendored, not overridable); whether VoiceOver speaks anything on it needs a
      device check.
    location: >-
      Packages/TetherUI/Sources/TetherUI/Terminal/SwiftTermSurface.swift (TetherTerminalView, iOS)
    severity: low
  - summary: >-
      In a mouse-tracking program, two fingers send arrows instead of scrolling the local scrollback (the scroll view's
      pan is capped to one finger, which SwiftTerm hands to the wheel in that mode).
    evidence: |-
      EXPERIENCE.md gives two fingers to arrows; full-screen mouse apps use the alternate screen, which has no local
      scrollback anyway.
    location: >-
      Packages/TetherUI/Sources/TetherUI/Terminal/SwiftTermSurface.swift (installGestures)
    severity: low
---

<intent-contract>

## Intent

**Problem:** The iOS terminal (2.2/2.3) only has SwiftTerm's stock touch handling: OSC 52 writes go nowhere on iOS, paste is unguarded (no confirmation, accessory Paste bypasses Tether), there is no pinch font size, no two-finger arrows, no "↓ New output" pill, SwiftTerm's long-press shows a bare menu, and VoiceOver gets the raw grid.

**Approach:** Keep SwiftTerm behind `TerminalSurface` (AD-15): the adapter adds the UIKit gestures, selection/loupe/edit menu, clipboard and accessibility plumbing; engine-neutral logic (paste encoding and policy, swipe-to-keys, pinch-to-size, font preference, plain-text reader, new-output state) lives in testable TetherUI types and `TerminalSessionModel`; the iOS app wires pasteboard, confirmation sheet, pill and persistence.

## Boundaries & Constraints

**Always:** AD-15 (SwiftTerm imported only by `SwiftTermSurface.swift`; vendored SwiftTerm unchanged). EXPERIENCE.md#terminal-interaction gesture table and clipboard rules; DESIGN.md terminal size 9–28 pt independent of Dynamic Type. Every paste (accessory Paste, edit-menu Paste, ⌘V) goes through Tether's policy: > 5 lines → confirmation with preview; bracketed (`ESC[200~ … ESC[201~`) only when the program enabled mode 2004; embedded bracket markers stripped; LF/CRLF → CR. Paste and gestures go through the model's input path, so the 2.3 queue cap (256 B) and offline refusal hold. INV privacy: clipboard and pasted text, typed lines and read-out output are never logged or persisted. OSC 52 reads (`?`) are never answered; OSC 52 writes in replayed history are ignored (no stale clipboard on reopen).

**Never:** hardware-keyboard shortcuts, ⌘± font keys, iPad layout (2.6); size ownership (2.5); Mac behaviour changes beyond protocol conformance; editing vendored SwiftTerm.

## I/O & Edge-Case Matrix

| Scenario | Input / State | Expected | Error handling |
|---|---|---|---|
| OSC 52 write | live `ESC]52;c;<b64>BEL` | text on `UIPasteboard.general` | invalid base64 / empty → ignored |
| OSC 52 in replay | same bytes inside Replay/snapshot | clipboard untouched | — |
| OSC 52 read | `ESC]52;c;?BEL` | nothing sent back | — |
| Paste ≤ 5 lines | clipboard text | sent at once, bracketed iff mode 2004 | empty clipboard → nothing |
| Paste > 5 lines | 6+ lines | sheet: "Paste {n} lines?", preview (first 8 lines + "…{k} more"), Paste / Cancel | Cancel sends nothing |
| Paste while down | link reconnecting | through the 256 B queue | over cap → refused + warning haptic |
| Two-finger swipe | 60 pt right | 2 × → (one per 24 pt, axis locked) | — |
| Pinch | ends at scale 1.5 from 12 pt | 18 pt, saved for the device, one Resize after release | clamped 9–28 |
| Scrolled away + output | not at bottom | "↓ New output" pill; tap → bottom, pill gone | back at bottom by hand → pill gone |
| Read new output | 55 lines since last input | last 40 read, "15 earlier lines skipped." | none → "No new output." |

</intent-contract>

## Code Map

- `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalSurface.swift` -- protocol; add bracketed-paste mode, paste request hook, scrolled-away state + scroll to live, font-commit hook, iOS accessibility provider.
- `Packages/TetherUI/Sources/TetherUI/Terminal/SwiftTermSurface.swift` -- only SwiftTerm importer; `TetherTerminalView` subclass already filters engine answers during `feedReplaying`; extend it (clipboard writes dropped while replaying; `paste(_:)` override routes to the hook; gestures). Vendored SwiftTerm public API used: `setSelectionRange`, `getSelection`, `hasActiveSelection`, `clearSelection`, `scroll(toPosition:)`, `scrollPosition`, `getTerminal().bracketedPasteMode`, `getTerminal().getLine`, `font`; its long-press recogniser (0.7 s) is replaced; `panGestureRecognizer` capped to 1 touch (two fingers = arrows). Cell size = SwiftTerm's formula (`"W"` width, ascent+descent+leading, pixel-snapped).
- `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalSessionModel.swift` -- `typed(_:)` is the single input path (queue/offline rules); add paste flow, pill, reader feed, last command.
- `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalKeyboard.swift` -- accessory `.paste` calls `surface.paste()`; unchanged.
- `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalTheme.swift` -- `TerminalFontSize` (9–28, phone default 12).
- `Apps/TetheriOS/TerminalScreen.swift` -- `TerminalScreenState` builds surface/model; add clipboard, sheet, pill, font persistence, accessibility; `Apps/TetheriOS/RootView.swift` `DebugTerminal` script (extend with paste/confirm).
- `Apps/TetherMac/TerminalWindowController.swift` -- already writes OSC 52 to `NSPasteboard`; Mac keeps SwiftTerm's own paste.
- Tests: `Packages/TetherUI/Tests/TetherUITests/{SwiftTermSurfaceTests,TerminalSessionModelTests}.swift` (fake surface in the latter), `Apps/TetheriOSTests/TetheriOSTests.swift`; e2e pattern `Scripts/e2e-ios-terminal.sh`.

## Tasks & Acceptance

**Execution:**
- [x] `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalInput.swift` (new) -- `PasteText` (lines, needsConfirmation > 5, preview), `PasteEncoder.bytes(_:bracketed:)`, `TwoFingerSwipe` (24 pt/key, axis lock), `TerminalFontSize.pinched`, `TerminalFontPreference` (UserDefaults, per device) -- engine-neutral, unit-tested.
- [x] `Packages/TetherUI/Sources/TetherUI/Terminal/TerminalReader.swift` (new) -- plain lines from output bytes (CSI/OSC/ESC stripped, CR/BS handled), new-output buffer since last input (capped), "Read new output" text (≤ 40 lines + skipped count), summary header, last submitted line (only when echoed on screen).
- [x] `TerminalSurface.swift` + `SwiftTermSurface.swift` -- protocol additions; macOS conformance; iOS: OSC 52 replay filter, paste routing, long-press selection with loupe and handle drag, `UIEditMenuInteraction` (Copy, Copy as plain text, Paste, Select line), two-finger arrows, pinch with live scale preview and font commit on release, scrolled-away tracking, accessibility label/rotor/actions.
- [x] `TerminalSessionModel.swift` -- `requestPaste`, `pendingPaste`, `confirmPaste`, `cancelPaste`; `newOutputBelow` + `jumpToLive`; reader + last command; tests for each.
- [x] `Apps/TetheriOS/TerminalScreen.swift` (+ `RootView.swift` DEBUG) -- OSC 52 → `UIPasteboard`, paste sheet, pill, font load/save, VoiceOver provider; DEBUG script `paste` / `confirm_after_ms`.
- [x] `Apps/TetheriOSTests/TetheriOSTests.swift` -- IME: marked text sends nothing, committed text is sent once.
- [x] `Scripts/e2e-ios-clipboard.sh` (new) -- OSC 52 → `simctl pbpaste`; 6-line `simctl pbcopy` → paste → confirmation screenshot `docs/screenshots/ios-paste-confirm.png` → confirmed bytes at the PTY wrapped in bracketed paste.

**Acceptance Criteria:**
- Given a host program writing OSC 52, when the bytes arrive live, then `xcrun simctl pbpaste` returns the text (e2e).
- Given 6 lines on the simulator pasteboard and a program that enabled mode 2004, when the owner pastes, then the confirmation with a preview shows and, once confirmed, the PTY reads `ESC[200~l1\rl2…l6ESC[201~` exactly once (e2e + screenshot looked at).
- Given the unit suites, then paste wrapping, swipe-to-keys, pinch clamping, OSC 52 write/replay/read handling, the pill, the reader and the paste/queue rules pass in `swift test --package-path Packages/TetherUI`.
- Given the iOS test action, then marked text is not sent and only committed text is (`Scripts/test-ios.sh`).
- Given the previous e2e scripts, then pairing, terminal and resume still pass.

## Implementation Notes

Plan checkpoint: pre-approved by the orchestrator (headless, 2026-12-02) for a plan consistent with the arch spine (AD-1/AD-15: SwiftTerm only in the adapter files behind `TerminalSurface`), DESIGN.md/EXPERIENCE.md (gesture table, pinch font size independent of Dynamic Type, OSC 52 landing on the phone, paste > 5 lines confirmed, bracketed paste, accessibility floor) and the INV privacy rules (clipboard contents never logged). This plan follows them; approval recorded.
Run mode: the caller asked for no sub-agents; implementation and the quick review are inline.

Implementation:
- Bracketing: SwiftTerm exposes no public `Terminal`, so mode 2004 is not read by Tether; `paste(text:)` normalizes line breaks to CR (`PasteText.normalized`) then calls SwiftTerm's public `pasteText`, which brackets when the program enabled 2004 and blanks control bytes (ESC, so an embedded `ESC[201~` becomes ` [201~`). The bytes return through `onInput` → `typed`, so the 2.3 queue cap and offline refusal apply. The planned `PasteEncoder` was dropped for this (same contract, engine-authoritative mode). The host snapshot re-emits DECSET 2004 (`SwiftTermScreenModel`), so a terminal resumed through a snapshot keeps bracketing.
- OSC 52: `TerminalView.clipboardCopy(source: Terminal…)` is `public` (not overridable) and reaches the delegate through `DispatchQueue.main.async`, so the replay filter is a counter bumped before `feedReplaying` and dropped by a main-queue block queued after it: replay writes are dropped, live writes right after a replay land (test fails with the fence disabled). OSC 52 reads get nothing (no delegate answer). iOS writes `UIPasteboard.general.string`; the Mac already wrote `NSPasteboard`.
- iOS touch layer in `TetherTerminalView`: SwiftTerm's long-press (0.7 s, bare menu) replaced by a 0.45 s one that selects from the cell with a `UITextLoupeSession`, a 1-finger handle drag (begins only within 2 cells of an end), and a `UIEditMenuInteraction` with Copy (plain + RTF in SF Mono), Copy as plain text (trailing blanks trimmed), Paste (policy) and Select line. Two-finger pan → `TwoFingerSwipe` (24 pt/key, axis lock, pinch arbitration at ±8 % scale); scroll view pan capped to 1 finger. Pinch: layer-scaled preview, one font change on release → one Resize; size saved in `TerminalFontPreference` (UserDefaults, per device); VoiceOver announces the new size.
- Pill: `isScrolledAway` from the scroll geometry (iOS `contentOffset`/`layoutSubviews`), `newOutputBelow` set when output is drawn while away, cleared on return or `jumpToLive`.
- VoiceOver: the view's label is the model's summary ("{session}, {status}, last command {cmd}"), a Lines rotor over screen + scrollback, actions "Read new output" (since last input, ≤ 40 lines + skipped count) and "Read screen". The last command is the typed line before Return, kept only if the screen shows it (no echo → never read).
- Accessory Paste, edit-menu Paste and ⌘V on iOS → `onPasteRequest` → `requestPaste`; > 5 lines → sheet "Paste {n} lines?" with an SF Mono preview (8 lines + "…and k more").
- e2e (`Scripts/e2e-ios-clipboard.sh`): `simctl pbcopy`/`pbpaste` proved unreliable on a fresh simulator (empty or stale values in some runs; the app sometimes read an older pasteboard), and text from another app brings iOS's "Allow Paste" alert, which a script cannot answer (`simctl privacy` has no pasteboard service). A probe showed no simulator ↔ Mac pasteboard sync without Simulator.app, so the earlier sync explanation was wrong and the script no longer touches the Mac pasteboard. The proof therefore goes through DEBUG hooks: OSC 52 → the app records the sha256 of each write it applies and whether `UIPasteboard` reads it back (never the text), exactly one write, none more after reopening the session (replay); paste → the DEBUG script's `paste_text` is put on `UIPasteboard` by the app itself, then the accessory Paste key path runs (pasteboard read → policy → sheet → confirm → bracketed bytes at the PTY). `simctl pbpaste` is printed for information only.
- hitl: a real cross-app paste (and its iOS permission prompt) and an OSC 52 write checked in another app on a device; gesture table, loupe/handles, IME with a Japanese keyboard, VoiceOver rotor/actions by hand.

## Plan Change Log

## Review Triage Log

### 2026-12-02 — Review pass
- verdicts: 4 findings — high 0, medium 2, low 1, false 1, maybe-false 0
- findings:
  - `[medium]` `patch` The shared model set `onPasteRequest` on the Mac surface too, and the Mac paste override routed ⌘V there: a Mac paste of more than 5 lines waited for a sheet the Mac does not have and was silently dropped — the Mac surface no longer routes pastes (SwiftTerm's own ⌘V, unchanged behaviour); `onPasteRequest` documented as iOS-only.
  - `[low]` `patch` A pure pinch may never start the two-finger pan, so the swipe state of the previous gesture (keys sent) suppressed the pinch — the pinch resets it on `.began` unless the pan is active.
  - `[medium]` `patch` `e2e-ios-clipboard.sh` flaky in 4 of 8 runs (stale/empty `simctl pbpaste`, the app reading an older pasteboard, so a one-line paste went straight to the PTY): `simctl` pasteboard access is not a reliable proof on a fresh simulator. A probe ruled out Mac sync. The checks now go through DEBUG hooks (OSC 52 digest + `UIPasteboard` read-back, `paste_text` written by the app); two consecutive runs and the final run pass; the cross-app path is hitl.
  - `[false]` `reject` A snapshot resume would lose bracketed paste — `SwiftTermScreenModel` re-emits DECSET 2004 in the repaint (line 103).

## Design Notes

- One paste path: SwiftTerm's `paste(_:)` (edit menu, ⌘V) and the accessory key both end in `onPasteRequest(text)` → model policy → `PasteEncoder` → `typed(bytes)`. SwiftTerm's own `pasteText` is not used on iOS, so confirmation cannot be bypassed.
- Pinch: `.changed` scales the view's layer (preview, no reflow); `.ended` resets the transform and sets `fontSize` once → SwiftTerm resizes → one `onResize` → one Resize.
- Two fingers: the scroll view's pan is capped to one touch, a separate 2-touch pan feeds `TwoFingerSwipe`; in mouse-tracking apps the one-finger wheel stays SwiftTerm's. Three-finger and edge gestures are not claimed.
- Selection: long-press 0.5 s selects the word under the finger (`setSelectionRange`), dragging extends with a `UITextLoupeSession`; after release a 1-touch pan that starts within 2 cells of a handle moves that end. "Copy" writes plain text plus an RTF flavour in SF Mono; "Copy as plain text" writes the string only, trailing blanks trimmed.
- Last command for the summary: the line typed before Return, kept only if it appears on screen (not echoed = password prompt, skipped).

## Verification

**Commands:**
- `swift test --package-path Packages/{TetherCore,TetherHost,TetherClient,TetherUI}` -- all pass.
- `Scripts/check-boundaries.sh && Scripts/check-licenses.sh && Scripts/check-telemetry.sh` (+ self-tests) -- pass.
- `xcodegen generate`; TetheriOS `generic/platform=iOS Simulator` build; `Scripts/test-ios.sh`; TetherMac build + test -- exit 0.
- `Scripts/e2e-ios-clipboard.sh --shots DIR` -- OK; `docs/screenshots/ios-paste-confirm.png` looked at.
- `Scripts/e2e-ios-pairing.sh`, `Scripts/e2e-ios-terminal.sh`, `Scripts/e2e-ios-resume.sh` -- OK.

**Manual checks (hitl):**
- Gesture table, loupe/handles, IME composition with a Japanese keyboard and VoiceOver rotor/actions on a simulator or device by hand.

## Auto Run Result

Status: built

- Summary: the iOS terminal gets the touch layer of EXPERIENCE.md#terminal-interaction behind `TerminalSurface` (AD-15: SwiftTerm still only in `SwiftTermSurface.swift`, vendored copy unchanged). Long-press selection with a loupe and handle drag, an edit menu (Copy, Copy as plain text, Paste, Select line), two-finger arrows (one per 24 pt, pinch-aware), pinch font size (preview, one Resize on release, kept per device), a "↓ New output" pill, OSC 52 → `UIPasteboard` (live only, never on replay, reads never answered), every paste through the policy (> 5 lines → sheet with preview; bracketed when mode 2004 is on; through the 2.3 queue), the VoiceOver summary, Lines rotor and "Read new output" / "Read screen". IME composes through SwiftTerm's marked text (only committed text is sent, tested).
- Files: TetherUI `Terminal/{TerminalSurface,SwiftTermSurface,TerminalSessionModel}.swift`, new `Terminal/{TerminalInput,TerminalReader}.swift`; tests `TerminalInputTests`, `TerminalPasteModelTests` (new), `SwiftTermSurfaceTests`, `TerminalSessionModelTests` (fake surface); `Apps/TetheriOS/{TerminalScreen,RootView}.swift`; `Apps/TetheriOSTests/TetheriOSTests.swift` (IME); `Scripts/e2e-ios-clipboard.sh`; `docs/screenshots/ios-paste-confirm.png`.
- Review: quick, inline (caller asked for no sub-agents). Patches 3 (Mac ⌘V swallowed by the shared paste policy, stale swipe state blocking a pinch, flaky simctl-pasteboard e2e), rejected 1 (snapshot keeps mode 2004), deferred 2 (low).
- Verification: `swift test` TetherCore 20+97 (a Bonjour test flaked once while simulators ran; passes alone and on rerun), TetherHost 175, TetherClient 33, TetherUI 93; OSC 52 replay test fails with the fence disabled; gates OK + self-test 25/25; `xcodegen generate`; TetheriOS simulator build; `Scripts/test-ios.sh` TEST SUCCEEDED (4 tests, IME included); TetherMac build + test TEST SUCCEEDED; e2e pairing, terminal, resume and clipboard OK (clipboard: OSC 52 digest read back from `UIPasteboard`, not reapplied on replay; 6-line paste held by the sheet with nothing at the PTY, then `ESC[200~echo one\r…echo six ESC[201~` exactly once; dedicated simulators deleted, tetherd stopped).
- Follow-up review recommended: true — the touch gestures, loupe, edit menu, pinch, VoiceOver and the cross-app paste prompt are unit-tested and built but only checkable by hand on a device (hitl).
