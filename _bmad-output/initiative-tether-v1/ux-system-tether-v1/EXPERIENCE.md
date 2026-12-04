---
name: Tether
status: draft
updated: 2026-12-01
sources:
  - ../inputs/product-brief.md
  - ../prd-tether-v1/prd-tether-v1.md
  - DESIGN.md
---

# Tether: Experience Spine

System-level UX contract for the v1 slice: E01 (host daemon), E02 (iOS/iPadOS client), E03 (agent hook and approval round-trip) and E04 (multi-agent cockpit). Visual tokens live in [DESIGN.md](DESIGN.md). This file holds behaviour. When a mockup, import or epic spec disagrees with either file, these two files win. Per-epic screens, field-level microcopy and mockups belong to each epic's `ux-epic` run, which cites the anchors below.

## Foundation

- **Form factors:**
  - iPhone, a compact stack.
  - iPad, regular-width split view with hardware keyboard as a first-class input.
  - Mac, two surfaces: a menu bar extra and a cockpit window, plus native terminal windows for local sessions (D-3).
- **UI system:** stock SwiftUI on iOS/iPadOS/macOS 27 with Liquid Glass. AppKit only where SwiftUI lacks a control, such as menu bar extra details. No cross-platform UI kit.
- **Shared code, native shells.** The session list, approval card and terminal view are shared components. Navigation chrome is per platform, so the iPhone feels like an iPhone app and the Mac like a Mac app.
- **The product promise in UX terms.** Silence means fine. Orange means you. Nothing is ever lost quietly.
- **Rules this contract inherits from the [PRD](../prd-tether-v1/prd-tether-v1.md#invariants):**
  - no third-party server (INV-2) shapes the notification design;
  - paired devices only (INV-3) shapes the pairing and revocation states;
  - approval integrity (INV-7) shapes the approval states.

## Information Architecture

### iPhone (compact width)

| Surface | Reached from | Purpose |
|---|---|---|
| Sessions (cockpit) | Tab 1, app open | Every session on every paired host, sorted by attention |
| Terminal | Session row tap | Full-screen live terminal for one session |
| Inbox | Tab 2 (orange count badge) | Pending approvals across hosts, plus a short "answered" history |
| Settings | Tab 3 | Hosts and pairing, terminal (font size, palette, Option-as-Meta), notifications, about |
| Pairing | First launch; Settings → Add Mac | QR scan, verify, notification permission |
| Approval detail | Inbox row, notification tap | One approval card full-screen |

- Navigation is a tab bar (Sessions / Inbox / Settings) using system Liquid Glass tab bar behaviour. The tab bar minimises when you scroll the session list and is hidden inside the terminal.
- The terminal is pushed onto Sessions' navigation stack. The back button and the left-edge swipe return to the cockpit.
- Sheets are at most one level deep. The approval detail is presented as a sheet over the terminal when it is opened from inside a session.

### iPad (regular width)

- `NavigationSplitView`.
  - Sidebar: Inbox (with count), then sessions grouped by host, then Settings.
  - Detail: the terminal of the selected session, or the approval card.
- Pending approvals for the selected session also appear as a banner at the top of its terminal.
- Stage Manager and multiple windows: one session per window is allowed. Each window keeps its own selection.
- Compact width (Slide Over, narrow split) falls back to the iPhone stack.

### iPhone Duo

iPhone Duo folds: a 5.4" outer display and a 7.6" inner folding display, with a hinge the app can read (iOS 27.1).

- **Outer display:** the iPhone layout (tab bar + stack).
- **Inner display:** the iPad split view (sessions sidebar + terminal) whenever its size class is regular width; the iPhone layout otherwise.
- **Fold and unfold keep the session.** The link is not dropped or dialled again, the scrollback position and any queued keys stay, and the terminal sends one resize once the fold settles, not one per animation frame. The size goes to the Mac only if this device already owns it (last active client); otherwise it waits for the next keystroke.
- **Tabletop.** Half open and held laptop-style (fold horizontal): the terminal takes the top half above the hinge, the keyboard and accessory bar the bottom half. Nothing is drawn across the fold. Opening it flat or closing it returns to the normal layout. With Reduce Motion on, the change is immediate, without animation.
- **Tent.** Folded into an A on its edges, the outer display facing the owner in landscape (hinge folded 15° to 120°): the open session's terminal alone, full screen, with no keyboard, no navigation bar and no status bar, to watch an agent work. It applies only once the posture has held for half a second, so an ordinary unfold never flashes it. Lying flat or turning to portrait returns to the normal layout. With no session open, the sessions list stays as it is. (Decided 2026-12-03 with the owner.)
- Every other device, and iOS 27.0 without the hinge API, keeps the normal layout.

### Mac

| Surface | Reached from | Purpose |
|---|---|---|
| Menu bar extra | Always present while the host runs | Host status, sessions with status, pending approvals (answerable inline), New Session, Open Cockpit, Pair Device, Quit Host |
| Cockpit window | Menu bar → Open Cockpit, ⌘0, Dock icon | Split view. Sidebar: Inbox, Sessions (local host), Devices. Detail: session inspector (status, agent, cwd, command, last activity, Open Terminal) or approval card |
| Terminal window | Double-click session, ⌘O, New Session | Native window per local session. System window tabs supported |
| New Session sheet | ⌘N (cockpit or menu bar) | Command preset (Claude Code / Codex / OpenCode / Shell / custom command) + working directory |
| Settings window | ⌘, | General (start host at login), Devices (paired list, revoke, pair new), Notifications, Agents (hook install status per agent), Terminal |

- The host runs without a window. Closing the cockpit or terminal windows never stops sessions.
- Quitting the host is a separate menu command, and it confirms when live sessions exist.
- Starting new sessions is a Mac-only action in v1, following UJ-1. On iOS, sessions are attached, not created. "New session from iPhone" is an extension point.

```mermaid
flowchart LR
  subgraph iPhone
    S[Sessions] --> T[Terminal]
    I[Inbox] --> A[Approval detail]
    N[Notification] --> A
    St[Settings] --> P[Pairing]
  end
  subgraph Mac
    M[Menu bar extra] --> C[Cockpit window]
    M --> NS[New Session]
    C --> TW[Terminal window]
    C --> D[Devices / Pair]
  end
```

## Voice and Tone

UI microcopy is calm, precise and factual, written for a developer who wants the fact, not reassurance. Name the agent, the project and the host. Use plain verbs. No exclamation marks, no "Oops", no blame.

| Do | Don't |
|---|---|
| "Claude Code needs approval" | "Action required!" |
| "Run `npm test` in tether-api?" | "The agent wants to do something" |
| "Reconnecting to MacBook Pro…" | "Connection error" |
| "Your Mac is asleep. Tether reconnects when it wakes." | "Host unreachable (ETIMEDOUT)" |
| "Already approved on Mac at 14:02" | "Request invalid" |
| "Resumed. Nothing was lost." | "Sync complete ✓" |

Interpolation tokens used across epics: `{agent}`, `{project}` (cwd basename), `{host}` (the Mac's user-visible name), `{device}`, `{age}`. Technical details such as error codes go under a disclosure row, never in the headline.

## Component Patterns

Behaviour only. The visual specs live in [DESIGN.md](DESIGN.md#components).

| Component | Where | Behavioural rules |
|---|---|---|
| Status badge | Rows, terminal title, menu bar, approval card | Always symbol + label (label may be hidden in dense Mac sidebar rows, but stays in the accessibility label). State changes animate once, with nothing looping except the Running waveform |
| Session row | Cockpit on all platforms | Tap/click: open the terminal. "Review" button on rows that need you opens the approval directly. Swipe actions (iOS): Detach / Copy last output only. **No approve or deny by swipe.** Context menu: Open in new window (iPad/Mac), Copy cwd, Terminate session (Mac only, confirm) |
| Sort order | Cockpit | Needs approval, then waiting for input, error, running, idle, done/exited. Within a group, most recent activity first. Done sessions collapse into a "Finished" section after 1 h and are kept until dismissed |
| Approval card | Inbox, approval detail, Mac cockpit, menu bar | The full request is always visible before either button is enabled (scrolling a long request does not gate the buttons, but it is never cut off). Decision buttons stay disabled while the card is stale (host not connected) and show "Waiting for {host}…" |
| Decision buttons | Approval card, notification | Single tap or click. iOS: Approve from a notification requires device unlock. Mac: Approve is ⌘⏎ and Deny is ⌘⌫ when the card has focus, and Return alone does nothing. After a tap the card shows an inline result (approved / denied / failed) and does not vanish silently |
| Inbox | Tab / sidebar / menu bar | Pending approvals first, then the last 24 h of answered and expired ones, greyed, with who answered where. Badge = pending count only |
| Terminal view | iOS/iPadOS detail, Mac terminal window | See [Terminal interaction](#terminal-interaction). Attaching shows the current screen at once, before any scrollback replay |
| Accessory bar | iOS terminal, with the software keyboard up | Fixed leading keys: Esc, Ctrl, Tab. Scrolling middle group: ↑ ↓ ← →, Alt, `\|`, `~`, `/`, `-`, Paste. Trailing key: dismiss keyboard. Ctrl and Alt are sticky: tap for one-shot, double-tap to lock, tap again to release. Long-press an arrow to auto-repeat. Hidden when a hardware keyboard is attached |
| Connection capsule | Top of terminal and cockpit | Shown only for non-normal states (see [Connection and resume](#connection-and-resume)). Tap for details and Retry now |
| Gap marker | Inside the terminal grid | Inserted wherever output could not be replayed. The only Tether-authored content inside the terminal |
| Pairing code panel | Mac Settings → Devices → Pair | Shows the QR code with a countdown and Copy Pairing Link. Regenerates on expiry. Esc or Cancel invalidates the code immediately. When a device pairs, shows "Paired with {device}. Not yours? Remove it in Settings → Devices." and Done |
| Empty state | Every list | Symbol, one sentence, one action (see [Empty and error states](#empty-and-error-states)) |
| Menu bar extra | Mac | Click opens a panel: host line (status, paired device count), then sessions with badges (max 8, then "Show all in Cockpit"), then pending approvals with inline Deny / Approve, then actions. Glyph variants come from the status (see DESIGN.md) |

### Terminal interaction

**iPhone and iPad touch gestures**

| Gesture | Effect |
|---|---|
| Tap | Show the keyboard. If the app has mouse reporting on, tap sends a click at that cell |
| One-finger drag | Scroll the scrollback with momentum. In alternate-screen apps with mouse reporting, it sends wheel events |
| Long-press | Start a text selection at the cell, with handles and a loupe, plus an edit menu (Copy, Copy as plain text, Paste, Select line) |
| Two-finger horizontal swipe | ← / → arrow keys, one key per 24 pt of travel |
| Two-finger vertical swipe | ↑ / ↓ (shell history, TUI menus) |
| Pinch | Change the terminal font size, persisted per device. The grid reflows on release, not during the pinch |
| Left-edge swipe | System back to the cockpit (never sent to the terminal) |
| Scrolled away from the bottom while new output arrives | A "↓ New output" glass pill appears. Tap jumps to live |

Three-finger gestures stay with the system (undo/redo/copy).

**Hardware keyboard (iPad, and iPhone with a keyboard).** Every key goes to the terminal except these app shortcuts, which all appear in the ⌘-hold overlay:

| Shortcut | Action |
|---|---|
| ⌘1 to ⌘9 | Switch to session n in sidebar order |
| ⌘[ and ⌘] | Previous / next session |
| ⌘I | Inbox |
| ⌘+, ⌘− and ⌘0 | Font size up, down, reset |
| ⌘C and ⌘V | Copy and paste |
| ⌘K | Clear the local view (does not touch the host) |
| ⌘. | Esc, for keyboards without an Esc key |
| ⌘⇧A | Open the oldest pending approval |

- Option-as-Meta is on by default (Settings → Terminal).
- System modifier remaps (Caps Lock as Esc) are respected.

**Mac terminal windows.** Standard Terminal.app conventions: ⌘C/⌘V, ⌘+/⌘−, ⌘K, and window tabs via ⌘T for a new session tab. Option-as-Meta works per window.

**Clipboard and input.**
- OSC 52 writes from the host land on the device clipboard.
- iOS shows its standard paste-permission behaviour.
- Paste from the accessory bar or ⌘V is wrapped in bracketed paste when the app has asked for it.
- Pasting more than 5 lines asks for confirmation first, with a preview.
- CJK and other IME input uses the system marked-text interface.

## State Patterns

### Agent and session status vocabulary

The cockpit shows one display status per session, mapped from the PRD's **Agent** and **Session** states ([shared nouns](../prd-tether-v1/prd-tether-v1.md#shared-nouns-and-seams)):

| Display status | From (PRD state) | Symbol | Colour | Needs you? | Notifies? |
|---|---|---|---|---|---|
| **Needs approval** | Agent `waiting-for-approval` (an Approval `pending`) | `hand.raised.fill` | approval orange | Yes | Push + inbox |
| **Waiting for input** | Agent `waiting-for-input` (the agent asked a question) | `questionmark.bubble.fill` | approval orange | Yes | Push (no actions; tap opens terminal) |
| **Error** | Session `exited` with non-zero status, or the agent crashed, or hook events stopped while the PTY shows the agent alive for > 60 s | `exclamationmark.triangle.fill` | error red | Yes, but not urgent | Push, no actions |
| **Running** | Agent `working` | `waveform` (animated) | running green | No | No |
| **Idle** | Agent `idle` (turn finished, waiting for the next prompt) | `pause.circle` | idle grey | No | Optional "Turn finished" push, off by default |
| **Done** | Agent `done`, or Session `exited` with status 0 | `checkmark.circle.fill` | done blue | No | Optional, off by default |
| **Shell** | Agent `unknown` / none detected (plain shell or undetected command) | `terminal` | idle grey | No | No |
| **Starting** | Session `starting` | system `ProgressView` (no symbol) | idle grey | No | No |

```mermaid
stateDiagram-v2
  [*] --> Starting
  Starting --> Running: agent detected, working
  Starting --> Shell: no agent detected
  Running --> NeedsApproval: Approval pending
  Running --> WaitingForInput
  Running --> Idle: turn finished
  NeedsApproval --> Running: approved / denied / expired
  WaitingForInput --> Running: user replies
  Idle --> Running: new prompt
  Running --> Done: exit 0 / agent done
  Running --> Error: non-zero exit, crash, hook silent
  Idle --> Done
  Shell --> Done: exit 0
  Shell --> Error: non-zero exit
```

The attach state is separate from the status. A small `person.fill` glyph on the row means "attached on another device". Attaching from a second device is allowed (shared view). The device whose window is smallest sets the PTY size, and the others show the grid letterboxed. Assumption: "smallest wins" is the sizing rule.

### Approval states

| State | Inbox / card | Notification |
|---|---|---|
| Pending | Full card, both buttons enabled | Delivered (see [Approval flow](#approval-flow)) |
| Sending | Tapped button shows a progress spinner, the other button disables | Action in flight |
| Approved / Denied | "Approved on {device} at {time}". The card moves to history | Delivered notification removed, then a quiet confirmation "Approved. Claude Code resumed." |
| Already answered elsewhere | "Already approved on {device} at {time}". No buttons | Removed. If you tap an action anyway, the reply is "Already answered on {device}." |
| Expired | "Expired. {agent} moved on." Greyed, no buttons | Removed when the host reports it |
| Rejected (stale or replayed, INV-7) | "This request is no longer valid." No retry button | Same text as a local notification |
| Couldn't deliver | "Couldn't reach {host}. Your answer wasn't sent." Retry button, still pending | Local notification: "Couldn't reach {host}. Open Tether to answer." |

There is never an optimistic "Approved" before the host confirms. An unanswered approval stays pending and never auto-approves (INV-7).

### Connection and resume

Per host, as seen by a client. Normal means no chrome at all.

| State | Trigger | Terminal | Cockpit | Input |
|---|---|---|---|---|
| Connected | Live encrypted link | Live, no capsule | Live statuses | Live |
| Connecting | First attach, app launch | Last cached screen, dimmed, plus a spinner capsule "Connecting to {host}…" | Cached rows, "Updated {age}" in the header | Held |
| Reconnecting | Link lost (network change, background return) | Screen stays visible. After a 1 s grace, capsule "Reconnecting…" with `arrow.triangle.2.circlepath` | Rows keep their last status, with a timestamp | Keystrokes queued in order (shown "3 keys queued" in the capsule). Queue capped at 256 bytes. Over the cap, input is refused with a haptic. Cancel in the capsule discards the queue |
| Resumed | Link back, scrollback replayed from the host | If replay was non-empty or the gap > 10 s: a capsule "Resumed. Nothing was lost." for 2 s. Otherwise silent | Statuses refresh | Queue flushed, then live |
| Resumed with gap | Host scrollback could not cover the gap | A gap marker in the grid, "── {n} lines not available ──", plus a capsule "Resumed. Some older output was trimmed." | — | Live |
| Host asleep or unreachable | No answer after retries; the last known state was online | Capsule "{host} is asleep or offline. Tether reconnects when it's back." with Retry | Host header shows `moon.zzz` and "Last seen {age}". Rows greyed with last known status | Disabled; the keyboard stays dismissible |
| Device revoked | Host refuses the pairing | Full-screen state: "This {device} was removed from {host}." Action: Pair again | Host removed from the list after you confirm | None |

- Reconnect runs on its own: on foreground, on a network path change, and with backoff while visible. Retry now is always available.
- **No-data-loss rule.** Output is only ever replayed or marked with a gap marker. Tether never drops it silently.

### Permission states

| Permission | When asked | If denied |
|---|---|---|
| Local Network (iOS) | First discovery during pairing, after a pre-prompt explaining "to find your Mac on this Wi-Fi" | Pairing still works over Tailscale addresses carried in the QR code. Settings row explains, with a link to the system settings |
| Camera (iOS) | When you tap "Scan code on your Mac" | Fall back to the pairing link: Copy Pairing Link on the Mac, the system Paste button on the device (see [Key flows](#key-flows), UJ-4 failure path) |
| Notifications (iOS) | After pairing succeeds, with a one-line pre-prompt "Get approval requests even when Tether is closed" | A persistent but dismissible row at the top of the Inbox: "Notifications are off. You'll only see approvals while Tether is open." Link to the system settings |
| Notifications (Mac) | First time an approval arrives while the cockpit is closed | The menu bar glyph's orange dot still works. Settings shows a warning |
| Accessibility / Full Disk (Mac) | Never in v1 | — |

### Empty and error states

| Surface | State | Treatment |
|---|---|---|
| iOS cold launch, no host | Not paired | Pairing welcome: tether glyph, "Pair with your Mac", primary button "Scan code on your Mac", secondary "Enter code instead", footnote "Tether connects directly. No account, no cloud." |
| Sessions | Paired, zero sessions | `ContentUnavailableView`: `terminal` symbol, "No sessions on {host}", "Start one from the Tether menu on your Mac." |
| Sessions | All hosts offline | Cached list greyed, each host header in its offline state. No full-screen error |
| Inbox | Nothing pending | `tray` symbol, "Nothing needs you." History is still shown below if any |
| Mac cockpit | Host daemon not running | Full detail state: "The Tether host isn't running." Button: Start host. Shows the reason if launchd reported one |
| Mac Agents settings | Hook not installed for an agent | Row: "{agent}: approvals off. Install hook." Install shows a diff of the agent's settings file and asks before writing |
| Terminal | Session exited | The grid stays, plus a footer bar "Exited with status {code} at {time}". Actions: Copy output, Close. Mac also offers Restart |
| Any | Unexpected error | Plain sentence plus "Details" disclosure (code, host log id). Never a modal alert for a non-blocking error |

**Loading.**
- Lists show cached content first and never skeletons longer than 300 ms. With no cache there is a spinner capsule.
- The terminal always shows the last known screen before going live.

## Interaction Primitives

- **Glance first, act second.** The cockpit is readable without tapping. Every action that changes the host (approve, deny, terminate, revoke) is explicit, single-purpose and confirmed by the host before the UI reports success.
- **One-tap decisions, no blind decisions.** Approve and Deny are single taps, but only on a surface that shows the exact request, session and host. This keeps the mistaken-approvals counter-metric at 0.
- **Haptics (iOS).** Success haptic when an approval is confirmed, warning haptic when it fails or input is refused, selection haptic when a sticky modifier is armed. Nothing else.
- **Motion.** The system spring for navigation. Status changes animate symbols once. Reduce Motion turns animations into cross-fades and makes the Running waveform static.
- **Banned:**
  - swipe-to-approve or swipe-to-deny;
  - auto-approve or "approve all";
  - notification content that shows agent output in clear text unless it was decrypted on the device;
  - modal alerts for transient network states;
  - badges for anything other than pending approvals;
  - streaks, usage nags, onboarding carousels;
  - hamburger menus;
  - re-implementing system controls.

### Approval flow

1. The host raises an Approval (E03) and sends an APNs push. The payload carries no readable request (INV-2): it is either encrypted for the device or a bare reference. A Notification Service Extension tries to decrypt or fetch the request from the host over the paired link (depends on OQ-2 and OQ-6).
2. **Detailed tier** (decrypted): title "{agent} needs approval", subtitle "{project} on {host}", body: the request (for example "Run: `rm -rf build/`"), truncated by the system. Long-press or expand shows the full request.
3. **Generic tier** (fallback when decryption or fetch fails): title "{agent} needs approval", body "Open to review the request." **No Approve action is offered on the generic tier.** You cannot approve what you cannot see. Deny is still offered.
4. Actions on the detailed tier:
   - **Deny**: runs in the background, no unlock needed.
   - **Approve**: runs in the background, requires device unlock (`authenticationRequired`).
   - Default tap opens the approval detail in the app.
5. The result arrives as a quiet follow-up notification, or the original notification is replaced (see [Approval states](#approval-states)). If an action cannot finish in the background on iOS (OQ-6), the action falls back to opening the app at the approval detail with the answer pre-selected but not sent. You confirm with one tap.
6. In-app and on the Mac, the inbox and cockpit show the same card. Answering anywhere clears the others within the status freshness budget (OKR-7).

## Accessibility Floor

No formal standard was requested. This floor reflects the owner's own use and future App Store review, and stays at a native-quality bar:

- **Dynamic Type.**
  - All chrome uses text styles, up to AX5.
  - At accessibility sizes, session rows switch to a stacked layout (badge above the title), and the approval card stacks its buttons vertically: Deny first, then Approve, both full-width.
  - The terminal grid keeps its own size setting (see [DESIGN.md#typography](DESIGN.md#typography)).
- **VoiceOver, chrome.**
  - Every row is a single element: "{agent}, {project} on {host}, {status}, {elapsed}". Custom actions: Open, Review approval, Copy last output.
  - Approval cards read agent, request (full), project, age, then the buttons.
  - Status changes in the cockpit are announced only for sessions that move into Needs approval, Waiting for input or Error.
- **VoiceOver, terminal summary.** The raw grid is not read cell by cell.
  - The terminal exposes:
    - a summary header: agent, status and the last command;
    - a **Lines** rotor that moves line by line through the screen and scrollback;
    - a **"Read new output"** custom action that reads the output since your last input, capped at the last 40 lines with a count of what was skipped;
    - a **"Read screen"** action.
  - New output is not spoken automatically. A polite announcement fires only when the session's display status changes.
  - Typing echoes through the standard keyboard feedback.
- **Never colour alone.** Every status has a symbol and a label, and every chart-free indicator also has text.
- **Contrast.** All semantic colours ≥ 4.5:1 on their opaque surfaces in both modes, checked from the DESIGN.md tokens. Increased Contrast variants come from the asset catalog. The terminal renders with minimum contrast.
- **Reduce Motion / Reduce Transparency** are honoured (see Interaction Primitives and DESIGN.md Elevation & Depth).
- **Targets.** At least 44 pt on iOS, accessory-bar keys included. Full keyboard access on Mac and iPad: every control is reachable without a pointer, and focus order follows reading order.
- **Voice Control.** Decision buttons have the stable names "Approve" and "Deny".

## Inspiration & Anti-patterns

- **Lifted from Moshi:** the "baby monitor" framing, push with approval actions, terminal gestures, hardware keyboard shortcuts. Tether makes them free and serverless, and adds the cross-session cockpit Moshi lacks.
- **Lifted from Apple Terminal and Blink Shell:** the terminal is the content and the chrome gets out of its way. ⌘. as Esc.
- **Lifted from Mail and Reminders:** inbox semantics (badge = pending only, history greyed) and stock swipe and context menu idioms.
- **Rejected: Moshi Pro's Chat View as default.** Rendering the TUI as chat is the E05 extension. v1 shows the real terminal, so what you see is exactly what the agent sees.
- **Rejected: custom dark "hacker" chrome.** Tether's chrome is native and calm. The terminal palette is the only place for the night look.
- **Rejected: approval via swipe or Watch-style single tap without context.** Mistaken approvals must stay at 0.

## Key Flows

### UJ-1 — Start on the Mac, keep going on the phone (Vincent, desk to sofa)

1. On the Mac, Vincent picks New Session from the menu bar, chooses Claude Code, and picks `~/dev/tether-api` (E01).
2. A native terminal window opens. He gives Claude Code a task, and the cockpit row shows Running.
3. He walks away and opens Tether on the iPhone. Sessions shows "Claude Code, tether-api on MacBook Pro, Running" (E04).
4. He taps the row. The terminal opens on the current screen at once, then goes live (E02).
5. He types a follow-up with the accessory bar (Esc and Ctrl at hand) and sends it.
6. The Mac sleeps on the desk and the phone moves to cellular. Later he reopens Tether: "Reconnecting…", then "Resumed. Nothing was lost."
7. **Climax:** the terminal is exactly where the agent is now, scrollback intact, with no tmux anywhere (INV-1, OKR-1, OKR-2).

Failure path: the Mac stays asleep, so the capsule says "{host} is asleep or offline" with the last-seen time. Cached statuses stay visible, greyed. Tether reconnects without a tap when the host wakes. If the host's scrollback ring was exceeded, a gap marker states it.

### UJ-2 — Approve from the Lock Screen (Vincent, in a queue at the bakery)

1. Claude Code asks to run `npm run migrate`. The hook reports it and the host raises an Approval (E03).
2. The iPhone gets a notification: "Claude Code needs approval · tether-api on MacBook Pro · Run: `npm run migrate`".
3. Vincent long-presses, reads the full request, taps Approve, and unlocks with Face ID.
4. **Climax:** a quiet confirmation, "Approved. Claude Code resumed." The cockpit row goes back to Running. Elapsed hook-to-resume stays within OKR-3.

Failure paths:
- The notification arrives as the generic tier (decrypt failed): only Deny and Open are offered, and he opens the card in-app.
- The host is unreachable from the extension: "Couldn't reach {host}. Open Tether to answer." The approval stays pending and never auto-approves.
- He already answered on the Mac: "Already approved on Mac at 14:02."

### UJ-3 — Which agent needs me? (Vincent, iPad on the sofa, five agents running)

1. He opens Tether on the iPad. The sidebar shows Inbox (1) and sessions grouped by host, sorted by attention.
2. The top row has the orange leading rule: "Codex, billing-svc, Needs approval". The other four show Running or Idle.
3. He presses ⌘⇧A (or taps Review). The approval card opens in the detail pane.
4. He reads the request, taps Deny, then types a correction into that session's terminal; ⌘2 jumps to the next session.
5. **Climax:** he spotted it in under two seconds without opening a single terminal (OKR-6). On the Mac, the same flow runs through the menu bar's orange dot and the cockpit sidebar.

Failure path: a session's hook goes silent while the PTY is alive, and the row shows Error, "No events from {agent} for 60 s", with Open terminal as the action. If the host is offline, the cockpit shows the last known statuses with their age, never as if they were live.

### UJ-4 — First pairing (Vincent, new iPhone, Mac on the desk)

1. On the Mac: Settings → Devices → Pair a Device. The pairing panel shows a QR code (5-minute countdown).
2. On the iPhone, first launch: "Pair with your Mac", then Scan code on your Mac. The camera permission prompt appears now, not earlier.
3. After the scan, both screens show the same 6-digit verification code. The Mac asks "Allow {device} to connect?" and offers Deny / Allow.
4. Vincent clicks Allow. The iPhone shows "Paired with {host}" and asks for notifications with the pre-prompt.
5. **Climax:** the cockpit appears with the Mac's live sessions. No account, no server, no typing of addresses.

Failure paths:
- Camera denied: Open Settings, or paste the pairing link. The Mac's panel has "Copy Pairing Link" under the QR (the same single-use URI, marked concealed and transient on the pasteboard and cleared when the code expires, is re-issued or the panel closes); Universal Clipboard carries it, and the device's system Paste button (no paste prompt) feeds it to the same parser as a scan. A short typed code stays out until UXQ-3's verification-code part is settled.
- The QR code expired: "This code expired. Show a new one on your Mac."
- The verification codes differ: Vincent clicks Deny on the Mac, and the iPhone shows "Pairing was refused on {host}".
- Local Network denied: pairing proceeds using the addresses in the QR code (Tailscale).
- Revocation later: Mac Settings → Devices → Remove. The iPhone shows the device-revoked state.

The cryptographic ceremony and code format are OQ-8 (architect). This flow fixes only the user-visible steps.

## Responsive & Platform

| Behaviour | iPhone | iPad | Mac |
|---|---|---|---|
| Navigation | Tab bar + stack (iPhone Duo inner display: split view; tabletop when half open) | Split view (sidebar + detail); stack in compact width | Menu bar extra + cockpit split view + terminal windows |
| Terminal input | Software keyboard + accessory bar, gestures | Hardware keyboard first; accessory bar only with the software keyboard | Native keyboard |
| Approvals | Notification actions, Inbox tab | Same, plus a banner on the selected session | macOS notification actions, menu bar panel, cockpit Inbox |
| Start a session | — (extension point) | — (extension point) | New Session sheet |
| Pairing role | Scans | Scans | Shows the QR code, approves, revokes |

### Extension points (later epics, not designed here)

- **E05 Chat View:** an alternate render mode on the terminal surface, a per-session toggle in the terminal toolbar.
- **E06 Diff viewer:** a "Changes" section in the session inspector and approval card. Approval cards will gain a diff preview for file-edit requests.
- **E07 Dev-server preview, E08 File browser:** additional session inspector tabs.
- **E09 Dictation:** a mic key in the accessory bar's trailing group.
- **E10 Apple Watch:** the detailed-tier approval notification with the same unlock rule.
- **E11 Live Activities / Dynamic Island:** a status vocabulary subset (Needs approval, Running count).
- **E12 Remote hosts and Mac-to-Mac:** the cockpit is already grouped by host. Mac gains a host picker.
- **E13 Themes and fonts:** extra terminal palettes and bundled monospace fonts, licence-checked against INV-6.
- **E14 Worktree and task board:** a cockpit view mode next to the session list.
