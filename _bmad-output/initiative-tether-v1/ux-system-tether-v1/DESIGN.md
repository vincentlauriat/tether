---
name: Tether
description: Native Apple cockpit and terminal for coding agents running on your own Mac. Calm instrument, loud only when an agent needs you. iOS/iPadOS 27 + macOS 27, SwiftUI, Liquid Glass chrome over opaque terminal canvas.
status: draft
updated: 2026-12-01
sources:
  - ../inputs/product-brief.md
  - ../prd-tether-v1/prd-tether-v1.md
colors:
  # Tier 1+2: semantic roles. Light value first, `-dark` pair second.
  # Opaque-surface values; on Liquid Glass use system vibrant labels (see Elevation & Depth).
  # Implementation: asset-catalog colors with Any/Dark + Increased Contrast variants.
  surface-base: '#F2F2F7'          # = systemGroupedBackground
  surface-raised: '#FFFFFF'        # = secondarySystemGroupedBackground
  ink-primary: '#1C1C1E'
  ink-secondary: '#5F6368'
  hairline: '#D8D8DE'
  accent: '#0B6F68'                # "Tether teal" — tint, primary action, cursor
  on-accent: '#FFFFFF'
  status-running: '#1F7A35'
  status-approval: '#B33A00'
  status-idle: '#5C6066'
  status-done: '#0060C7'
  status-error: '#C4161C'
  on-status-approval: '#FFFFFF'
  surface-base-dark: '#000000'     # = systemGroupedBackground (dark)
  surface-raised-dark: '#1C1C1E'
  ink-primary-dark: '#F2F2F7'
  ink-secondary-dark: '#A1A1A8'
  hairline-dark: '#38383A'
  accent-dark: '#3CCFC2'
  on-accent-dark: '#0F1215'
  status-running-dark: '#30D158'
  status-approval-dark: '#FF9F0A'
  status-idle-dark: '#98989F'
  status-done-dark: '#409CFF'
  status-error-dark: '#FF6961'
  on-status-approval-dark: '#000000'
  # Terminal palettes. v1 ships exactly two: Tether Day (follows light) and Tether Night (follows dark).
  term-day-bg: '#FBFBF8'
  term-day-fg: '#1F2328'
  term-day-cursor: '#0B6F68'
  term-day-selection: '#CDE9E6'
  term-day-ansi-0: '#1F2328'
  term-day-ansi-1: '#C4251D'
  term-day-ansi-2: '#1A7F37'
  term-day-ansi-3: '#8A6100'
  term-day-ansi-4: '#0757C9'
  term-day-ansi-5: '#8E3FC9'
  term-day-ansi-6: '#0B7A73'
  term-day-ansi-7: '#646C75'
  term-day-ansi-8: '#57606A'
  term-day-ansi-9: '#A4120B'
  term-day-ansi-10: '#116329'
  term-day-ansi-11: '#6E4C00'
  term-day-ansi-12: '#0A3F9E'
  term-day-ansi-13: '#6E2CA6'
  term-day-ansi-14: '#075E58'
  term-day-ansi-15: '#5C646D'
  term-night-bg: '#0F1215'
  term-night-fg: '#D8DEE4'
  term-night-cursor: '#3CCFC2'
  term-night-selection: '#2A3A40'
  term-night-ansi-0: '#1B2026'
  term-night-ansi-1: '#FF6B6B'
  term-night-ansi-2: '#5FD38D'
  term-night-ansi-3: '#E8C468'
  term-night-ansi-4: '#6CB6FF'
  term-night-ansi-5: '#D59CFF'
  term-night-ansi-6: '#4FD1C5'
  term-night-ansi-7: '#C9D1D9'
  term-night-ansi-8: '#7D8590'
  term-night-ansi-9: '#FF8E8E'
  term-night-ansi-10: '#85E6A8'
  term-night-ansi-11: '#F5D88A'
  term-night-ansi-12: '#96CBFF'
  term-night-ansi-13: '#E3B8FF'
  term-night-ansi-14: '#7FE3D8'
  term-night-ansi-15: '#F0F3F6'
typography:
  # Chrome inherits Apple text styles so Dynamic Type works everywhere.
  large-title:
    note: 'iOS Large Title (cockpit root only) · macOS: not used'
  title:
    note: 'iOS Title 3 · macOS Title 3'
  headline:
    note: 'iOS Headline · macOS Headline (session name, approval agent line)'
  body:
    note: 'iOS Body · macOS Body'
  subhead:
    note: 'iOS Subheadline · macOS Subheadline (project / cwd line)'
  meta:
    note: 'iOS Footnote · macOS Footnote, monospacedDigit (elapsed times, counts)'
  caption:
    note: 'iOS Caption 1 · macOS Caption 1 (status label under badges)'
  code-inline:
    fontFamily: 'SF Mono (system .monospaced design)'
    note: 'Font.system(.callout, design: .monospaced) — approval request text, commands, paths; scales with Dynamic Type'
  terminal:
    fontFamily: 'SF Mono (system .monospaced design)'
    fontSize: 13px
    fontWeight: '400'
    lineHeight: '1.2'
    note: 'Terminal grid. Size independent of Dynamic Type: user-set 9–28pt (pinch on iOS, ⌘+/⌘− on iPad/Mac). Default 13pt iPhone, 14pt iPad, 13pt Mac. Bold = semibold weight, never synthetic.'
rounded:
  sm: 6px
  md: 10px
  lg: 16px
  xl: 26px
  full: 9999px
spacing:
  '1': 4px
  '2': 8px
  '3': 12px
  '4': 16px
  '5': 24px
  '6': 32px
  gutter: 16px
  terminal-inset: 4px
  hit-min: 44px
components:
  status-badge-running:
    symbol: 'waveform'
    color: '{colors.status-running}'
    color-dark: '{colors.status-running-dark}'
  status-badge-approval:
    symbol: 'hand.raised.fill'
    color: '{colors.status-approval}'
    color-dark: '{colors.status-approval-dark}'
  status-badge-input:
    symbol: 'questionmark.bubble.fill'
    color: '{colors.status-approval}'
    color-dark: '{colors.status-approval-dark}'
  status-badge-idle:
    symbol: 'pause.circle'
    color: '{colors.status-idle}'
    color-dark: '{colors.status-idle-dark}'
  status-badge-done:
    symbol: 'checkmark.circle.fill'
    color: '{colors.status-done}'
    color-dark: '{colors.status-done-dark}'
  status-badge-error:
    symbol: 'exclamationmark.triangle.fill'
    color: '{colors.status-error}'
    color-dark: '{colors.status-error-dark}'
  status-badge-shell:
    symbol: 'terminal'
    color: '{colors.status-idle}'
    color-dark: '{colors.status-idle-dark}'
  session-row:
    background: '{colors.surface-raised}'
    background-dark: '{colors.surface-raised-dark}'
    title: '{typography.headline}'
    subtitle: '{typography.subhead}'
    activity: '{typography.code-inline}'
    meta: '{typography.meta}'
    radius: '{rounded.lg}'
    padding: '{spacing.3}'
    min-height: '{spacing.hit-min}'
  session-row-attention:
    leading-rule: '{colors.status-approval}'
    leading-rule-dark: '{colors.status-approval-dark}'
    rule-width: '{spacing.1}'
  approval-card:
    background: '{colors.surface-raised}'
    background-dark: '{colors.surface-raised-dark}'
    request: '{typography.code-inline}'
    radius: '{rounded.xl}'
    padding: '{spacing.4}'
  button-approve:
    background: '{colors.accent}'
    background-dark: '{colors.accent-dark}'
    foreground: '{colors.on-accent}'
    foreground-dark: '{colors.on-accent-dark}'
    radius: '{rounded.full}'
    min-height: '{spacing.hit-min}'
  button-deny:
    background: 'system glass / bordered'
    foreground: '{colors.ink-primary}'
    foreground-dark: '{colors.ink-primary-dark}'
    radius: '{rounded.full}'
    min-height: '{spacing.hit-min}'
  inbox-badge:
    background: '{colors.status-approval}'
    background-dark: '{colors.status-approval-dark}'
    foreground: '{colors.on-status-approval}'
    foreground-dark: '{colors.on-status-approval-dark}'
    radius: '{rounded.full}'
  terminal-canvas:
    background: '{colors.term-day-bg}'
    background-dark: '{colors.term-night-bg}'
    foreground: '{colors.term-day-fg}'
    foreground-dark: '{colors.term-night-fg}'
    cursor: '{colors.term-day-cursor}'
    cursor-dark: '{colors.term-night-cursor}'
    font: '{typography.terminal}'
    inset: '{spacing.terminal-inset}'
  accessory-bar:
    material: 'Liquid Glass (regular), system keyboard-adjacent'
    key-radius: '{rounded.md}'
    key-min-width: '{spacing.hit-min}'
    key-label: '{typography.code-inline}'
    modifier-on: '{colors.accent}'
    modifier-on-dark: '{colors.accent-dark}'
  connection-capsule:
    material: 'Liquid Glass (regular), floating over terminal top edge'
    label: '{typography.caption}'
    radius: '{rounded.full}'
    padding: '{spacing.2}'
  pairing-code-panel:
    background: '{colors.surface-raised}'
    background-dark: '{colors.surface-raised-dark}'
    code: '{typography.code-inline}'
    radius: '{rounded.xl}'
    padding: '{spacing.5}'
  empty-state:
    symbol-color: '{colors.ink-secondary}'
    symbol-color-dark: '{colors.ink-secondary-dark}'
    title: '{typography.title}'
    body: '{typography.body}'
  menu-bar-glyph:
    note: 'Custom template image (tether glyph), 18pt; variants normal / attention (filled dot) / host paused (outline)'
---

## Brand & Style

Tether is an instrument, not a toy: the quiet panel you glance at to know your agents are fine, and the one that taps you on the shoulder when one of them is stuck. The name is the metaphor. A line between you and the machine that does the work: slack when nothing is happening, taut when it pulls. The visuals follow. Almost everything is native Apple chrome, calm and grey. Colour is spent on one brand teal for "act here" and on a strict status vocabulary. The only loud colour in the product is the approval orange.

Posture: **organic growth on Apple platform conventions** (SwiftUI + HIG, iOS/iPadOS/macOS 27). Tether defines only the brand tint, the status vocabulary, the two terminal palettes and a handful of components. Everything else (lists, navigation, sheets, toolbars, settings) is stock SwiftUI and inherits the system's Liquid Glass look. If it looks like a web app or a custom design system, it is wrong.

Iconography is SF Symbols throughout (hierarchical rendering, symbol effects for state changes). The only custom glyphs are the app icon and the menu bar glyph: two small nodes joined by a curved line, the "tether". The app icon follows the macOS/iOS 27 layered icon format (foreground tether glyph in teal on a deep `{colors.term-night-bg}` field), so the system can render it in light, dark, tinted and clear. A full logo kit is out of scope (`brand-identity`).

## Colors

All semantic colours exist as light / `-dark` pairs, plus an Increased Contrast variant derived in the asset catalog. Contrast on opaque surfaces was measured against `surface-base` and `surface-raised` (WCAG 2.x ratio, text threshold 4.5:1). Every status and accent colour passes as text on both surfaces in both modes; see the validation note in the [run index](ux-system-tether-v1.md#visual-identity-and-tokens).

- **Tether teal** (`{colors.accent}` / `{colors.accent-dark}`) is the app tint. It marks the primary action (Approve, Pair, Attach), the terminal cursor, and an active sticky modifier on the accessory bar. It is never used for status.
- **Status colours** map one-to-one to the status vocabulary in [EXPERIENCE.md#state-patterns](EXPERIENCE.md#state-patterns). They are always paired with an SF Symbol and a text label, never colour alone.
  - Running green: work in progress, no action needed.
  - **Approval orange**: an agent needs you. This is the only attention colour, shared by *needs approval* and *waiting for input*. It is the badge, the leading rule on a row and the inbox count.
  - Idle grey: your turn, nothing urgent.
  - Done blue: finished cleanly.
  - Error red: something broke. Red is reserved for errors and is never used for Deny, which is a normal decision, not a destructive one.
- **Ink and hairline** follow system label and separator colours. The hex values are the reference for contrast checks; the code uses `Color(.label)`, `Color(.secondaryLabel)` and `Color(.separator)` so the system can adjust them.
- **Terminal palettes.** v1 ships two: *Tether Day* (`term-day-*`) and *Tether Night* (`term-night-*`). The terminal follows the system appearance by default, with a per-device override (Always Night is the expected setting for most people). Each of the 16 ANSI slots passes 4.5:1 against its own background, except ANSI 0 on Night, which is by definition the background tone. Rendering rule: any colour an app sets (256-colour or truecolour) is shown with a **minimum contrast of 4.5:1** against the current cell background, adjusting lightness only. Agent TUIs that pick unreadable greys stay readable.

Avoid gradients, brand colour fills behind text, and status colour text on Liquid Glass (see below).

## Typography

Chrome uses Apple text styles (`large-title` … `caption` in the tokens are notes, not values), so Dynamic Type works on every surface, up to accessibility sizes.

Monospace is **SF Mono through the system `.monospaced` design** (`Font.system(…, design: .monospaced)`, `UIFont`/`NSFont.monospacedSystemFont`). It comes with the OS, so nothing is bundled or redistributed, and INV-6 is met without a licence review. It covers box drawing and block elements, which agent TUIs use heavily. CJK and emoji fall back through the system font cascade and render at double cell width. Bundled alternates (for example JetBrains Mono or a Nerd Font variant for Powerline glyphs) are an **E13 Themes and fonts** extension point. Each one needs its licence checked from its own repository before it ships.

Two monospace roles:
- `code-inline` is for commands, paths and approval request text in the chrome. It scales with Dynamic Type.
- `terminal` is the grid. It does **not** follow Dynamic Type. It has its own size setting, because a reflowing grid changes the column count under a running TUI. The first default comes from the Dynamic Type category at install, then the user owns it (9–28 pt).

Use `monospacedDigit()` for every counter and elapsed time, so rows do not jitter. Do not use all-caps labels, custom display faces or synthetic bold.

## Layout & Spacing

The scale is a 4 pt grid (`spacing.1`–`spacing.6`). Margins follow system layout margins (16 pt on iPhone, readable width on iPad and Mac). Every hit target is at least `{spacing.hit-min}`, accessory-bar keys included.

The terminal is full-bleed with a 4 pt inset (`{spacing.terminal-inset}`) and respects the safe area for its content. It never sits under the home indicator or the Dynamic Island. Layout is set by size class, not by device:
- **compact width** (iPhone, iPad Slide Over): a stack.
- **regular width** (iPad, Mac): a split view, sidebar plus detail.

## Elevation & Depth

Liquid Glass is the depth system. Tether adds no shadows of its own.

- **Glass is for chrome that floats over content:** navigation and tab bars, toolbars, the keyboard accessory bar, the connection capsule, and the macOS menu bar extra panel. Use system `glassEffect` / standard bars. Do not hand-roll blur.
- **The terminal canvas is always opaque.** Text over glass behind the grid hurts legibility and costs GPU. Glass may float above the terminal (capsule, accessory bar), and must never sit underneath it.
- **On glass, text uses vibrant system label styles.** Status colour appears only on symbols there, never on text. Hex status tokens are for opaque surfaces: rows, cards, the terminal.
- With Reduce Transparency on, glass falls back to opaque system materials automatically. Nothing in Tether's own layout depends on seeing through.

## Shapes

Corners are continuous and **concentric**: an inner radius equals the outer radius minus the padding between them, the iOS/macOS 27 rule. Sizes:
- `{rounded.lg}`: session rows and grouped cells.
- `{rounded.xl}`: approval cards and the pairing panel. These are the "objects" you act on.
- `{rounded.md}`: accessory-bar keys.
- `{rounded.full}`: capsules and the two decision buttons.

The terminal canvas has no radius of its own. It takes the window or container shape.

## Components

- **Status badge** (`status-badge-*`): an SF Symbol in hierarchical rendering, tinted with its status colour, plus a `caption` label in rows. Running uses a variable-colour `waveform` effect, static under Reduce Motion. Needs approval uses `hand.raised.fill` with one bounce when it appears, never a continuous pulse. Waiting for input uses `questionmark.bubble.fill` in approval orange. Shell sessions (no agent detected) use `terminal` in grey.
- **Session row** (`session-row`):
  - Leading: status badge.
  - Title: agent name + project (`headline`).
  - Subtitle: cwd tail and host (`subhead`).
  - One line of latest activity (`code-inline`, truncated in the middle).
  - Trailing: elapsed time (`meta`).
  - Sessions that need you add `session-row-attention`, a 4 pt orange leading rule, plus an inline "Review" button.
- **Approval card** (`approval-card`):
  - Header: agent, session and host.
  - Body: the exact request in `code-inline`, never truncated. Long requests scroll inside the card.
  - Metadata: cwd and age.
  - Footer: Deny and Approve, side by side, the same size.
- **Decision buttons:**
  - `button-approve` is a filled teal capsule.
  - `button-deny` is a bordered or glass capsule in neutral ink.
  - Neither is red, neither is smaller, and they never swap positions: Deny is always on the leading side, Approve on the trailing side.
- **Inbox badge** (`inbox-badge`): the orange count on the Inbox tab, the sidebar item, the app icon and the menu bar glyph.
- **Terminal canvas** (`terminal-canvas`): the opaque grid with a block cursor in teal, steady (blink off by default; blink honours Reduce Motion). Selection uses `term-*-selection`. A **gap marker** row (dim, full width, centred `caption`) is the only Tether-drawn element inside the grid.
- **Accessory bar** (`accessory-bar`): a single row of glass keys above the software keyboard. Sticky modifiers tint with the accent when armed or locked. The leading keys are fixed; the middle group scrolls.
- **Connection capsule** (`connection-capsule`): a glass capsule floating at the terminal's top edge, below the navigation bar. It holds a symbol plus a short label and is only visible when the connection is not normal.
- **Pairing code panel** (`pairing-code-panel`): on the Mac, a QR code (black on white always, quiet zone ≥ 4 modules, whatever the appearance), with the short verification code below in `code-inline`.
- **Empty state** (`empty-state`): stock `ContentUnavailableView` with a single SF Symbol, a title and one action.
- **Menu bar glyph** (`menu-bar-glyph`): the tether template image, with an orange-dot variant when approvals are pending, an outline variant when the host is paused, and a slashed variant when the host daemon is not running.

## Do's and Don'ts

| Do | Don't |
|---|---|
| Stock SwiftUI controls, system bars and Liquid Glass | Custom tab bars, hamburger drawers, web-style cards with drop shadows |
| One attention colour (approval orange) | Colour-coding by project, agent vendor, or "mood" |
| Status = symbol + label + colour | Colour-only dots |
| Opaque terminal, glass floating above it | Blur or glass behind terminal text |
| Deny and Approve the same size, fixed order | A tiny Deny, a red Deny, or Approve as the default Return action in a destructive-looking dialog |
| Minimum-contrast rendering of app-set terminal colours | Showing agent TUI greys as they come when they are unreadable |
| SF Symbols, hierarchical rendering | Emoji or custom icon sets in chrome |
| `monospacedDigit` on counters | Jittering elapsed-time columns |
