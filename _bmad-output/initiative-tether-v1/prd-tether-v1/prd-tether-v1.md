---
title: "Tether v1 — Initiative PRD"
template: prd
version: 1.4.0
status: draft
created: 2026-12-01
updated: 2026-12-01
sources:
  - ../inputs/product-brief.md
---

# Tether v1 — Initiative PRD

## Table of Contents

- [Problem and users](#problem-and-users): who it is for, why, the competitor
- [OKRs](#okrs): what v1 must prove, the measurable "better than Moshi" claims, counter-metrics
- [Scope and non-goals](#scope-and-non-goals): in now, later, never, v1 exit criteria
- [Invariants](#invariants): rules every epic inherits (INV-1 to INV-8)
- [Shared nouns and seams](#shared-nouns-and-seams): Host, Session, Agent event, Approval, Device, Pairing
- [Journeys](#journeys): UJ-1 to UJ-4
- [Epic map](#epic-map): E01 to E04 for v1, E05 to E14 later, first epic
- [Deferred decisions and risks](#deferred-decisions-and-risks): open technical questions OQ-1 to OQ-9, risks
- [Decisions recorded](#decisions-recorded): calls made headless, with rationale
- [Assumptions](#assumptions)

## Problem and users

**Reader and inputs.** This document is for the owner, the architect (architecture spine) and the coding agents that will slice it into epics. It builds on the [product brief](../inputs/product-brief.md), which holds the owner's settled decisions and an analysis of Moshi (getmoshi.app).

**Problem.** Developers who run coding agents (Claude Code, Codex, OpenCode) on a Mac lose track of them as soon as they step away. The agent blocks on a permission prompt and nobody sees it. A phone terminal drops the session when the Mac sleeps or the network changes. Today's best answer, Moshi, is closed source, puts session persistence behind a paywall ($14.99/month), depends on tmux or Herdr on the host, sends push, inbox and usage data through its own servers, and offers no view across several agents, worktrees or tasks. Its desktop app is still early.

**What Tether is.** A pair of open-source Apple apps:
- **macOS app (host + client).** It runs a native session layer that hosts agent sessions in persistent PTYs, and it is also a full client of its own sessions.
- **iOS/iPadOS app (client).** It attaches to Mac hosts over LAN or Tailscale.

Together they form a "baby monitor and cockpit" for coding agents, with no vendor server anywhere in the path.

**Who it serves.**
- **Primary: the owner.** A solo developer, personal use first, running several agents at once on an Apple Silicon Mac and moving between desk, sofa and travel. His jobs:
  - keep an agent working while away from the desk;
  - answer its approval request within seconds from the phone;
  - see at a glance which of several agents needs him;
  - pick a session back up exactly where it was.
- **Secondary, later: other developers** who build the open-source project themselves or install a future App Store build.
- **Non-users:** teams wanting shared or multi-user sessions; Android or Windows users; people who want a general-purpose SSH client to arbitrary servers. Remote Linux hosts come later (E12).

**Why now.** Agentic coding has made "agent waiting on a human" the bottleneck. The owner already has the Developer ID, his own APNs capability and a Tailscale setup, so a serverless design is practical for him today.

## OKRs

All bands below are John's proposal, made headless, and are tagged until the owner reacts to them. They are measured on the owner's own setup: one Apple Silicon Mac host, one iPhone, and iPad where noted.

**Objective 1 — Sessions never die.** An agent session started on the Mac survives anything short of a Mac reboot, and any client resumes it exactly where it was.

| Id | Measure | Today | Passable | Good | Excellent | How measured, when read | Epics |
|---|---|---|---|---|---|---|---|
| **OKR-1 — Session survival** | Share of sessions still alive with no lost output after a scripted torture run: Mac sleep/wake ×10, Wi-Fi↔cellular ×10, client app killed ×10 (host daemon restarts excluded in v1 per arch AD-4; separate clean-exit check: scrollback preserved on disk) | Moshi needs Mosh/ET (paid) plus tmux | 95% | 100% | 100%, plus survival across a host app update | Scripted soak test on host and client; output checksum compared with the host-side scrollback log. Read at each v1 milestone build. | E01, E02 |
| **OKR-2 — Resume time** | Time from the iOS app returning to foreground (or the network coming back) to a live, interactive terminal showing the current screen | — | ≤ 3 s on LAN, ≤ 5 s over Tailscale | ≤ 1 s LAN, ≤ 2 s Tailscale | ≤ 300 ms LAN | Client-side timestamps logged locally, p90 over 50 resumes. Read weekly during E02. | E01, E02 |

**Objective 2 — No agent waits on a human for long.** When an agent needs a decision, the owner knows and answers from the phone, with nothing leaving his devices except Apple's push channel.

| Id | Measure | Today | Passable | Good | Excellent | How measured, when read | Epics |
|---|---|---|---|---|---|---|---|
| **OKR-3 — Approval round-trip** | Time from the agent's hook firing to the agent resuming with the owner's decision. The human think-time between notification shown and tap is excluded. | Moshi routes this through its servers | p90 ≤ 10 s | p90 ≤ 4 s | p90 ≤ 2 s, with the answer taken straight from the notification | Host logs the hook-in and decision-out timestamps; client logs notification-shown and tap. p90 over 30 approvals. Read at E03 exit. | E03 |
| **OKR-4 — Notification reliability** | Share of approval-needed events that reach the iPhone as a notification while the app is backgrounded or killed | — | 95% | 99% | 99.9% | Host-side event log reconciled with client receipt log, over two weeks of real use. Read at E03 exit and monthly after. | E03 |
| **OKR-5 — Zero third-party traffic** | Network destinations contacted by host and client other than the peer device, the user's Tailscale tailnet and Apple's APNs | Moshi: vendor servers for push, inbox and usage | 0 | 0 | 0, verified by an automated check in CI | Packet capture or Little Snitch log over a 24 h session. Read at v1 exit. This floor is binary and is also stated as INV-2. | E01, E02, E03 |

**Objective 3 — One glance tells which agent needs me.** Several concurrent agent sessions are legible on both apps without opening each terminal.

| Id | Measure | Today | Passable | Good | Excellent | How measured, when read | Epics |
|---|---|---|---|---|---|---|---|
| **OKR-6 — Time to spot** | Time for the owner, with 5 sessions running and one of them awaiting approval, to identify that session from the moment the cockpit opens | Moshi: no multi-agent overview | ≤ 5 s | ≤ 2 s | ≤ 2 s, plus status readable from the notification or Lock Screen alone | Timed self-test, 10 trials per app. Read at E04 exit. | E04 |
| **OKR-7 — Status freshness** | Lag between an agent's state change on the host (running, waiting for approval, idle, exited) and the cockpit showing it on a connected client | — | ≤ 3 s | ≤ 1 s | ≤ 250 ms | Host and client timestamps over 100 state changes. Read at E04 exit. | E03, E04 |
| **OKR-8 — Daily use** | Days per week the owner reaches for Tether, not another tool, to check an agent away from the desk | 0 (new product) | 3 of 7 for 2 weeks | 5 of 7 | 7 of 7, and Moshi uninstalled | Owner's self-report plus local launch count, read 4 weeks after v1. | all |

**Counter-metrics.**
- **Host energy impact** keeps OKR-1 and OKR-7 honest. The daemon must not keep the Mac awake or show "High" energy impact in Activity Monitor while idle. Read with OKR-1.
- **iPhone battery drain** keeps OKR-2 and OKR-7 honest. A backgrounded client must not poll. The target is under 2% per day attributable to Tether. Read with OKR-4.
- **Mistaken approvals** keeps OKR-3 honest. The count of approvals the owner later says he did not mean to grant must stay at 0. Speed must not come from one-tap blindness.

### Better than Moshi: the measurable claims

| Moshi weakness (from the brief) | Tether claim | Graded by |
|---|---|---|
| Closed source | Fully open source | INV-4 |
| Persistence paywalled (Pro) | Persistence built in and free | INV-5, OKR-1 |
| Depends on tmux/Herdr on the host | Native session layer, no multiplexer | INV-1, OKR-1, OKR-2 |
| Push, inbox and usage via vendor servers | No vendor or Tether server in any path | INV-2, OKR-5, OKR-3, OKR-4 |
| No multi-agent, worktree or task orchestration | Multi-agent cockpit on both apps; worktrees and tasks later (E14) | OKR-6, OKR-7 |
| Desktop app immature | macOS app is the host and a first-class client from v1 | E01, E04 |
| Tight free caps (2 saved hosts) | No caps, no paywall | INV-5 |

## Scope and non-goals

**In v1 (hard-capped vertical slice).**
- E01: a macOS host daemon with native persistent PTY sessions for Claude Code, Codex, OpenCode or any shell command. No tmux.
- E02: an iOS/iPadOS client that pairs with a Mac host over LAN or Tailscale, renders a live terminal and resumes after sleep, background or network change.
- E03: Claude Code hooks (and other agents' equivalents where they exist) feed agent events and approval requests to the host. The host pushes to iOS through APNs with its own key. The decision travels back to the agent.
- E04: a multi-agent cockpit on both apps: the sessions list with per-session agent status and pending approvals.
- The macOS app as client in v1: the cockpit plus attaching to its own local sessions in a native terminal window. Driving other Mac hosts from a Mac comes later (E12). See D-3.
- Exit criteria:
  - both targets (macOS, iOS) build with `xcodebuild` from a clean checkout;
  - UJ-1 to UJ-3 pass end to end on the owner's devices;
  - every OKR is at least Passable.

**Later** (each with what would bring it in; ids in the [Epic map](#epic-map)):
- Chat View (E05): when the raw TUI on a phone proves the main friction, judged at the OKR-8 review.
- Diff viewer (E06): when the owner approves edits he cannot see.
- Dev-server preview (E07): when he tests web work from the phone.
- File browser (E08): pulled in after E06.
- Dictation (E09): when typing prompts on the phone is the bottleneck.
- Apple Watch (E10): after E03 reaches OKR-4 Good.
- Live Activities and Dynamic Island (E11): after E04 is stable.
- Remote Linux hosts and Mac-to-Mac client (E12): when a second host exists.
- Themes and fonts (E13): any time after v1.
- Worktree and task board (E14): the rest of differentiator 3, once the cockpit status model holds.
- Android, public App Store release: not planned. App Store stays possible, which is why INV-6 exists.

**Never.**
- A Tether cloud, relay, account system or subscription.
- A general-purpose SSH client competing with Termius.
- An IDE or code editor.
- Multi-user or team session sharing.

**Ambition check (headless: nothing cut, listed for the owner).** E03 carries the most unknowns: the push key, background approval and hook coverage. E04 on two platforms doubles UI work. OQ-9 records candidates that could slip without breaking the slice. The owner decides.

## Invariants

- **INV-1 — No multiplexer dependency:** session persistence is provided by Tether's own host layer. No shipped feature requires tmux, Herdr, screen, Mosh or ET on the host.
- **INV-2 — No third-party server in any path:** no Tether-operated, vendor or third-party relay or server sits in the session, push or approval path. The only intermediaries allowed are Apple's APNs and the user's own network overlay (e.g. Tailscale, including its DERP relays). APNs must carry a payload that is content-free or end-to-end encrypted. The overlay sees only ciphertext. See D-1.
- **INV-3 — End-to-end encryption and paired devices only:** all host↔client traffic is encrypted end to end between paired devices. A device that has not completed Pairing can neither attach to a Session nor answer an Approval. Pairing can be revoked from the host at any time.
- **INV-4 — Open source:** all source is public under an OSI-approved licence, and a clean checkout builds both apps with `xcodebuild`.
- **INV-5 — No paywall, no caps:** persistence, push, approvals and the cockpit are free, with no limit on hosts or sessions.
- **INV-6 — App-Store-compatible dependencies:** no GPL/AGPL (or other licence incompatible with App Store distribution) code is linked into shipped binaries. This excludes mosh's GPL code, for example.
- **INV-7 — Approval integrity:** an Approval is answered at most once, by an authenticated paired device. It is bound to the exact Session and request it was raised for. A stale or replayed answer is rejected. An unanswered Approval never auto-approves.
- **INV-8 — Local secrets stay local:** private keys, the APNs signing key and pairing secrets live in the Keychain of the device that owns them and are never committed to the repository or sent off-device.

## Shared nouns and seams

| Noun | What it is | Major states | Record held by |
|---|---|---|---|
| **Host** | A Mac running Tether's session layer | online, sleeping, unreachable | Host itself; clients cache it |
| **Device** | A Tether client install (iPhone, iPad, or the Mac's own client) | unpaired, paired, revoked | Host (paired-device list); Device (its own keys) |
| **Pairing** | The trust bond between a Device and a Host that makes INV-3 possible | pending, active, revoked | Host and Device (both sides) |
| **Session** | A persistent PTY on the Host running one command (agent or shell), with its scrollback | starting, running, exited; plus attached/detached per client | Host |
| **Agent** | The coding agent running inside a Session (Claude Code, Codex, OpenCode…), when one is detected or declared | unknown, working, waiting-for-input, waiting-for-approval, idle, done | Host (derived from hooks and PTY) |
| **Agent event** | A normalized fact emitted by an agent hook (tool use, notification, stop…) | — (immutable) | Host event log |
| **Approval** | A decision an Agent requests from the user, raised from an Agent event | pending, approved, denied, expired | Host |
| **Push token** | The APNs device token a Device registers with its Host | valid, invalidated | Host |

```mermaid
erDiagram
    HOST ||--o{ SESSION : runs
    HOST ||--o{ PAIRING : trusts
    DEVICE ||--o{ PAIRING : holds
    DEVICE ||--o| PUSH_TOKEN : registers
    SESSION ||--o| AGENT : hosts
    AGENT ||--o{ AGENT_EVENT : emits
    AGENT_EVENT ||--o| APPROVAL : raises
    DEVICE ||--o{ APPROVAL : answers
```

```mermaid
stateDiagram-v2
    [*] --> pending: hook raises (E03)
    pending --> approved: paired device answers (E02/E04)
    pending --> denied: paired device answers
    pending --> expired: agent moves on or timeout
    approved --> [*]
    denied --> [*]
    expired --> [*]
```

*Approval lifecycle: E03 raises and resolves it, E04 and the clients display it and answer it.*

**Seams** (systems outside this work):

| System | What crosses | Owner of the other side |
|---|---|---|
| Claude Code hooks (and other agents' hook/plugin APIs) | Agent events in; approval decisions out | Anthropic and the other agent vendors |
| Apple Push Notification service | Content-free or encrypted push from Host to Device | Apple |
| Tailscale (or LAN) | Encrypted host↔client traffic | User / Tailscale |
| macOS (launchd, PTY, sleep/wake, Keychain) | Daemon lifecycle, PTYs, secrets | Apple |
| iOS (background execution, notification actions, Keychain) | Resume, notification-action approvals | Apple |

```mermaid
flowchart LR
    Agent["Claude Code / Codex / OpenCode"] -- "hook events" --> Host["Tether host (Mac)"]
    Host -- "decision" --> Agent
    Host -- "E2E session + cockpit stream\n(LAN / Tailscale)" --> iOS["Tether iOS / iPadOS"]
    iOS -- "input, approval answer" --> Host
    Host -- "push (content-free or E2E)" --> APNs["Apple APNs"]
    APNs --> iOS
    Host --> MacClient["Tether macOS client (local)"]
```

## Journeys

**UJ-1 — Start on the Mac, keep going on the phone.** Vincent starts Claude Code in a Tether session from the Mac app (E01). He walks away and opens the iPhone app, which finds the paired host over LAN or Tailscale (E02). He sees the session in the cockpit (E04), attaches and watches live output (E02), then types a follow-up prompt (E02). The Mac sleeps and the phone switches to cellular; on next open the terminal is exactly where it was (E01, E02). *Gets:* an agent session that outlives his presence.

**UJ-2 — Approve from the Lock Screen.** Claude Code needs permission for a tool call. Its hook reports it to the host (E03). The host raises an Approval and pushes to the iPhone through APNs, with no other server (E03). Vincent sees which session and what is asked, approves or denies (E03, E04), and the agent continues (E03). *Gets:* no agent left waiting.

```mermaid
flowchart LR
    A["Agent hook fires"] --> B["Host raises Approval (E03)"]
    B --> C["APNs push to paired iPhone (E03)"]
    C --> D{"Vincent decides"}
    D -- "approve / deny" --> E["Answer to host, E2E (E03)"]
    E --> F["Agent resumes (E03)"]
    B --> G["Cockpit shows pending (E04)"]
    D -- "ignores" --> H["Stays pending, never auto-approves (INV-7)"]
```

**UJ-3 — Which agent needs me?** With five agents running across projects, Vincent opens the cockpit on iPad or Mac (E04). Each session shows its agent status and any pending approval. He jumps straight into the one waiting (E02, or the Mac local terminal) and leaves the rest alone. *Gets:* orchestration without opening every terminal.

**UJ-4 — First pairing.** Vincent installs the Mac app, which starts the host (E01). On the iPhone he pairs with the host, for example by scanning a code shown on the Mac (E02 with E01). The host stores the Device as paired and registers its push token (E01, E03). He can revoke it later from the Mac. *Gets:* a trusted, serverless link set up once.

## Epic map

### E01 — Host session daemon (macOS)
Delivers a native, always-on session layer on the Mac: launch any agent or shell into a persistent PTY, keep it and its scrollback alive across client disconnects, Mac sleep/wake and network changes, and expose an encrypted endpoint for paired devices. It also owns the host side of Pairing. *Done when:* a session started on the Mac survives the OKR-1 torture script at Passable with no client attached and no tmux installed. *Moves:* OKR-1, OKR-2, OKR-5. *Needs:* nothing; every other epic depends on it.

Saved for this epic:
- "survives sleep and network change" (owner brief)
- The macOS app also attaches to its own local sessions in a native terminal window in v1 (D-3).

### E02 — iOS/iPadOS client: live terminal and resume
Delivers the iPhone/iPad app that discovers and pairs with a Mac host over LAN or Tailscale, renders a live interactive terminal for a Session and resumes it instantly after background, lock or network change. It owns the client side of Pairing. *Done when:* UJ-1 passes on iPhone over Tailscale with resume at OKR-2 Passable. *Moves:* OKR-1, OKR-2, OKR-5. *Needs:* E01's session endpoint and pairing.

Saved for this epic:
- Hardware keyboard shortcuts, terminal gestures, OSC 52 clipboard and CJK input are table stakes from Moshi's free tier.
- Face ID gating for keys (from the Moshi feature list).

### E03 — Agent hook, events and approval round-trip with serverless push
Delivers the hook bridge (Claude Code first, then Codex/OpenCode where they expose hooks) that turns agent activity into normalized Agent events on the host. The host raises Approvals, sends APNs pushes signed with the owner's own key from the Mac, and returns the paired device's decision to the waiting agent. *Done when:* UJ-2 passes with the app killed on the iPhone, at OKR-3 and OKR-4 Passable, and a packet capture shows no third-party destination (OKR-5). *Moves:* OKR-3, OKR-4, OKR-5, OKR-7. *Needs:* E01 (host, sessions, pairing), E02 (device, push token, answer UI).

Saved for this epic:
- Moshi's moshi-hook covers 20+ agents. Tether starts with Claude Code and adds others by demand.

### E04 — Multi-agent cockpit (macOS and iOS)
Delivers the overview on both apps: every Session on a host with its Agent state, pending Approvals and a one-tap jump into the session. *Done when:* UJ-3 passes on Mac and iPad with OKR-6 and OKR-7 at Passable. *Moves:* OKR-6, OKR-7, OKR-8. *Needs:* E01 (session list), E03 (agent states and approvals), E02 (iOS shell).

Saved for this epic:
- Worktrees, tasks and diffs from differentiator 3 are not in v1; they are E14 and E06.

### Later epics
- **E05 — Chat View:** agent TUI rendered as a native chat, per agent.
- **E06 — Diff viewer:** review an agent's changes, line annotations sent back to the agent.
- **E07 — Dev-server preview:** browse a host dev server through the encrypted link.
- **E08 — File browser:** browse and preview host files.
- **E09 — Dictation:** on-device speech-to-text for prompts.
- **E10 — Apple Watch:** approvals and status on the wrist.
- **E11 — Live Activities and Dynamic Island:** running-agent status on the Lock Screen.
- **E12 — Remote hosts:** Linux hosts and Mac-to-Mac client.
- **E13 — Themes and fonts.**
- **E14 — Worktree and task board:** the orchestration half of the cockpit.

**First epic: E01.** Every journey starts on the host, and E01 retires the riskiest promise, persistence without tmux (INV-1, OKR-1). **Least certain: E03**, because of the push key, background approval and hook coverage.

## Deferred decisions and risks

| Id | Decision or question | Owner | Needed by |
|---|---|---|---|
| **OQ-1 — Session protocol and transport** | SSH (with a native PTY server on the host) vs a custom protocol over QUIC/TLS/Noise. How resume and scrollback replay work. How LAN discovery (Bonjour) and Tailscale addressing combine. | Architect (architecture spine) | Before E01 starts |
| **OQ-2 — Push path** | Owner's own APNs auth key (`.p8`) used from the Mac host: where it is stored (INV-8), token vs certificate auth, payload design so APNs sees no content (INV-2), and the fallback when the Mac is asleep. | Architect, then E03 | Before E03 |
| **OQ-3 — Push in the open-source build** | An APNs key only works for apps signed by its team, and must never ship in the repository. Decide how self-builders get push: bring their own key, or local-only notifications. Not blocking for personal v1. | Architect / owner | Before any public build |
| **OQ-4 — SSH and terminal libraries, licences** | Candidates for the terminal emulator view and, if SSH is chosen, the SSH stack. Each must meet INV-6: MIT/BSD/Apache-class, no GPL in shipped binaries. | Architect | Before E01/E02 |
| **OQ-5 — Claude Code hook events** | Which hook events map to Agent states and Approvals, and how a hook blocks while waiting for a decision. Candidate events include PreToolUse, PermissionRequest/Notification, Stop and SessionStart (unverified). Same question for Codex and OpenCode. | Architect, then E03 | Before E03 |
| **OQ-6 — Approving from a notification when the app is killed** | Whether iOS notification actions can complete the encrypted answer to the host without opening the app, and within what time budget. | E03 | During E03 |
| **OQ-7 — Host daemon packaging** | Login item / launchd agent vs app-embedded helper. How the daemon survives app updates and Mac sleep within the host energy counter-metric. | Architect, then E01 | Before E01 |
| **OQ-8 — Pairing ceremony** | QR code, short code or other. Key exchange and revocation UX. | E01 with E02 | During E01 |
| **OQ-9 — Slice tightening** | Candidates that could slip without breaking the slice: Codex/OpenCode hooks (keep Claude Code only), the iPad-specific layout, the Mac local terminal window (the cockpit only). | Owner | At E02 midpoint |

**Risks to the whole.**
- **iOS background limits** could make resume slow or push-answered approvals impossible without opening the app. *Mitigation:* E02/E03 spike this first and measure it against OKR-2 and OKR-3 before building UI.
- **Mac asleep means the host is unreachable.** No server can wake it, by design (INV-2). *Mitigation:* the architect evaluates Power Nap, wake-on-network-access and the energy counter-metric. Accept that a sleeping host only pushes once it wakes.
- **Agent hook APIs change.** *Mitigation:* E03 isolates hook adapters per agent behind the normalized Agent event noun.
- **Licence trap.** A convenient GPL library would block a future App Store build. *Mitigation:* INV-6 is checked when each dependency is added.

## Decisions recorded

Made headless by John on 2026-12-01, for the owner to confirm or overturn.

- **D-1 — Meaning of "zero third-party server".** INV-2 allows APNs and the user's own overlay (Tailscale, including DERP) as the only intermediaries, carrying no readable content. *Rationale:* push to a killed iOS app is impossible without APNs, and DERP is the user's own infrastructure choice. A literal "no server at all" would be false on day one.
- **D-2 — Pairing belongs to E01 (host side) and E02 (client side), not to a separate epic.** *Rationale:* pairing alone is not something a person sees working, and E2E (INV-3) is needed by the very first remote attach.
- **D-3 — The macOS client in v1 is the cockpit plus local session attach.** Driving other hosts from a Mac moves to E12. *Rationale:* it honours "host + client" without widening the slice to Mac↔Mac networking.
- **D-4 — Claude Code is the only agent guaranteed in E03.** Other agents come in by demand. *Rationale:* it is the owner's main agent and the hook surface best known; other agents' hook APIs are unverified.
- **D-5 — Worktrees, tasks and diffs (differentiator 3) are split out as E14 and E06.** *Rationale:* the brief's planning guidance caps v1 at sessions and status. The cockpit status model must hold first.
- **D-6 — Stakes read as personal use.** No external reviewers were run. The bands are calibrated for one owner on his own devices.

## Assumptions

- All OKR bands (OKR-1 to OKR-8) and counter-metric thresholds are John's proposals. The owner has not reacted to them.
- The pairing ceremony example in UJ-4 (QR code) is illustrative; E01/E02 decide it.
- The table-stakes terminal features listed under E02 are included only where the chosen library makes them cheap.
- The Claude Code hook event names in OQ-5 are candidates to verify, not facts.
- The licence of the open-source repository (INV-4) is not yet chosen; MIT or Apache-2.0 would keep INV-6 simple.
