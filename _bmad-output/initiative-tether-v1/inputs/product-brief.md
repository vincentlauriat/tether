# Tether — product brief (input for planning)

Date: 2026-12-01. Owner: Vincent (solo developer, personal use first).

## Ask
"Build an iOS and a macOS app strongly inspired by getmoshi.app, but much better."

## Decisions already made by the owner
- **macOS app = host + client.** On the Mac it runs a native session layer/daemon that hosts the coding-agent sessions (Claude Code, Codex, OpenCode…), and it is also a full client (it can drive its own sessions and other hosts).
- **iOS app (iPhone + iPad) = client** to Mac hosts (and later other hosts).
- **v1 differentiators (all four):**
  1. Native session layer — persistence/resume built in, free, no dependency on tmux/Herdr; survives sleep and network change.
  2. Zero third-party server — no relay, no vendor server for push/approvals; E2E by design.
  3. Multi-agent cockpit — overview of all sessions/agents, worktrees, tasks, diffs and approvals, beyond a terminal.
  4. Open source.
- **Distribution:** personal first (TestFlight / sideload / Developer ID DMG), no paywall. Future App Store possible, so library licenses must stay App-Store-compatible (avoid GPL in shipped binaries).
- **Process:** full BMad, run autonomously; record decisions with rationale instead of asking.

## Environment
- Xcode 27.1 (stable), Swift 6.4, iOS 27.2 simulator, macOS 27 (Apple Silicon), XcodeGen installed (no Tuist).
- Owner has an Apple Developer account (Developer ID identity, notarytool profile) — own APNs key is possible.
- Owner uses Tailscale-style setups; claude, codex, opencode, tmux installed locally.

## Competitor: Moshi (getmoshi.app) — summary
- iOS/iPad/Android/Watch terminal over SSH, Mosh, ET; "baby monitor for your AI agents". Local-first, no session relay.
- Free: SSH (keys, jump hosts, 2 saved hosts), unlimited sessions, agent push + Live Activities + Dynamic Island, agent usage/rate-limit windows, on-device dictation (Parakeet/Whisper/Apple), Face ID for keys, terminal gestures, hardware keyboard shortcuts, OSC 52 clipboard, CJK, iCloud sync.
- Pro ($14.99/mo, $89.99/yr): Mosh/ET persistence, tmux/Herdr auto-attach, Chat View (agent TUI rendered as native chat, per agent), image paste/annotate, diff viewer, browser preview of dev servers via SSH forwarding, inbox approvals (Watch too), cloud dictation, unified push, themes/fonts, multiplexer pickers, workspace sidebar, file browser, line/preview annotations sent to the agent.
- moshi-hook: host-side hook for 20+ agents (events, transcripts, live PTY, approvals, dev-server ports), loopback-only APIs; push/inbox/usage go through Moshi's servers (E2EE on new setups).
- Moshi Desktop: early, GPU-rendered, sits on tmux/Herdr; no editor, no worktree/task board.
- Weaknesses to beat: closed source; persistence paywalled; dependence on tmux/Herdr; push via vendor servers; no worktree/task/multi-agent orchestration; desktop immature; tight free caps.

## Planning guidance
- Keep v1 a **hard-capped vertical slice**: macOS host daemon with persistent PTY sessions → iOS client connecting over LAN/Tailscale rendering a live terminal → Claude Code hook → push/approval round-trip → both targets build with `xcodebuild`.
- Later epics: Chat View, diff viewer, dev-server preview, file browser, dictation, Watch, Live Activities polish, remote Linux hosts, themes.
