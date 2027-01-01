# AI Quota Bar — Design

This document describes the architecture and the key design decisions behind AI
Quota Bar. It is a companion to [ARCHITECTURE.md](ARCHITECTURE.md), which holds
the frozen interface and packaging contract.

---

## Overview

AI Quota Bar is a small, personal macOS menu-bar utility. It shows AI subscription
quotas and API balances at a glance by reading telemetry that OpenCode and
Antigravity already write locally, plus two provider-owned local CLI usage reads
(Codex app-server for OpenAI, Claude Code `/usage` for Claude). It is deliberately a
**read-only consumer**: it never modifies OpenCode configuration, budgets, sessions,
or credentials, and it never calls a paid model.

---

## Architecture

The app is a SwiftPM package with three targets:

| Target | Role |
|---|---|
| `QuotaCore` | Platform-independent core: models, readers, provider clients, aggregation. |
| `QuotaBarApp` | AppKit status item + SwiftUI popover (the executable `AIQuotaBar`). |
| `QuotaCoreTests` | Fixture-driven unit tests. |

The core is a library so it can be tested without the UI and reused (e.g. by a
`--probe` CLI mode).

### Runtime shape

- `@main` AppKit app with activation policy `.accessory` (no Dock icon).
- An `NSStatusItem` with a drawn meter and an `NSPopover` (behavior `.transient`; it can
  be pinned or dragged off).
- A `@MainActor` view model (`QuotaViewModel`) exposing `snapshots`,
  `lastRefresh`, `isRefreshing`, `refresh()`, and settings bindings.
- Providers run **concurrently** via `withTaskGroup`; total refresh time ≈ the
  slowest provider, not the sum.

### Refresh cadence

- **Claude probe.** Default cadence is 900 s (15 min; probes ride the 5-minute refresh tick, so the effective interval is at least 895 s, typically 15–20 min); user-selectable 5/10/15/30
  min in Settings → General. Manual "Refresh" forces one probe;
  a window reset rollover forces one; a failed attempt retries after 120 s. The
  timer and wake never force a probe. Opening the panel asks for readings at most
  three minutes old (`requestProbe(ifOlderThan:)`, v2.0), so frequent opening
  launches at most one probe per profile in three minutes.
- **Refresh at the reset (v2.0).** One timer fires ten seconds after the next window
  boundary (`ResetSummary.nextBoundary`) instead of waiting for the regular tick.
- **Shared readings (v2.0).** The app takes over a newer validated reading from its
  cache file (`ClaudeLiveProbeGate.adopt`), so a restart, or a `--probe` run by Baton,
  does not cause a second read. `--probe` itself always reads.
- **Antigravity manual-force.** Manual Refresh forces a single shared, forced
  re-read of `~/.local/share/opencode/antigravity/state.json` plus the read-only
  tail of the plugin's `events.jsonl`. The read is cache-bypassing (it does not
  rely on the file-stamp cache) and is deduped so concurrent refreshes share one
  read. It launches **no** process and cannot trigger the plugin's provider poll —
  the app only reflects what the plugin has already written.
- The app also refreshes on launch, on manual "Refresh", on wake, and on the
  configured timer. Cheap file reads are decoupled from the probe and stamped with
  mtime+size+inode so unchanged files are not re-parsed.
- Paused during sleep (`NSWorkspace.willSleepNotification`), resumed with a
  refresh on wake — no refresh storms.

---

## Provider isolation

Each provider is an independent reader returning a `ProviderSnapshot`. Key rules:

- Providers run concurrently.
- Every provider catches every error and returns a snapshot with `health` one of
  `ok` / `stale` / `authRequired` / `unavailable` / `error`. No exception escapes
  `refresh`.
- **One provider's failure never blocks another** — a broken or missing source for
  Provider A has no effect on Provider B.

---

## Unified "remaining" polarity

The model stores a **remaining fraction** (0…1) as the canonical value. Every tile
presents:

- **Remaining** percentage as the primary text, and
- the reset/countdown or state line,

so polarity is never ambiguous. Bars fill with the remaining fraction.
`QuotaWindow.usedFraction` derives used from remaining (`1 − remaining`).

Missing values are `nil`, rendered as "—". The code never fabricates a 0, 1, or a
dollar figure.

---

## Live Claude provider

Claude quota is read via the provider-owned local CLI:

```
claude -p "/usage" --output-format json --no-session-persistence --strict-mcp-config --mcp-config '{"mcpServers":{}}' --setting-sources ""
```

- **Zero-inference guard.** The parse requires `is_error == false`,
  `local_command == "usage"`, 0 input/output/cache tokens, 0 cost, and
  `num_turns == 0`. If any of these do not hold, the read is treated as a
  **circuit-breaker trip**: live Claude polling stops for the rest of the process,
  a warning detail is surfaced, and the provider falls back to cache/controller.
  This detects a future CLI drift into paid inference after one turn — the app
  never silently accepts a model response as quota.
- **Single-flight + cadence.** Never two concurrent `claude` probes. Probes run at
  most every 900 s (default) unless forced by a manual refresh or a reset rollover;
  a failed attempt retries after 120 s. Timer and wake never force a probe; opening the
  panel does for readings older than three minutes.
- **Fixed workspace.** Probes run in
  `~/Library/Application Support/AIQuotaBar/claude-probe` (created 0700, rejects
  symlinks). One-shot startup cleanup removes only exact app-created legacy dirs
  `*AIQuotaBarClaudeProbe-*` under `~/.claude/projects` that are empty (zero files,
  recursive check), via `rmdir`, skipping a symlinked projects root; it never deletes
  user projects.
- **Process hygiene.** Runs with a bounded timeout (12 s), in a neutral empty
  working directory, with no prompt other than `/usage`; no `--bare` (it disables
  OAuth/keychain). Resolved from `AIQUOTA_CLAUDE_PATH` then standard bin paths.
- **Never logged beyond parsed numbers.** No tokens, no account IDs, no stdout.

### Cache hierarchy

The fallback chain is **provider-specific**.

**Claude — live → cached live → controller telemetry:**

1. **Live** — `claude -p "/usage"` read (`provenance = .live`).
2. **Cached live** — the last successful live reading, persisted in an app-owned
   file (`~/Library/Application Support/AIQuotaBar/claude-usage.json`) with
   `capturedAt`, shown as **Cached**/**Stale**, and used for up to 6 h.
3. **Controller telemetry** — OpenCode `availability/state.json`
   (`provenance = .controllerTelemetry`), labelled **Controller only**.

The app does **not** drop straight to controller telemetry on a transient timeout;
it uses the cached live reading first (max 6 h).

**OpenAI — live `codex app-server` → cached quota-only file → error/unavailable:**

1. **Live** — `codex app-server` `account/rateLimits/read`
   (`provenance = .live`).
2. **Cached** — the last successful live reading, persisted in the app-owned
   `~/Library/Application Support/AIQuotaBar/openai-rate-limits.json` (quota-only,
   marked Cached/Stale). Used only when the live read fails.
3. **Error/Unavailable** — if both live and cache fail, OpenAI reports an error or
   unavailable state. There is no controller-telemetry fallback for OpenAI.

The controller note is always read separately for Claude and attached as a detail,
with a compact non-quota `controllerBadge` (e.g. "OpenCode paused · 05:25") when the
controller scope is paused — the badge never changes health or hides live values.

---

## Dynamic OpenAI limits

The Codex app-server protocol can report **multiple rate-limit buckets**
(`rateLimitsByLimitId`). Each bucket can yield up to two windows (5-hour / weekly)
with a `groupLabel` from the limit name. If the bucket map is absent, the app
falls back to the flat v1.0 `rateLimits` object. Reset credits are listed in
details. `credits.balance` is shown only when `hasCredits == true`, and as a
count, never as money. The protocol is **experimental/version-sensitive**, so it
is parsed defensively and cached.

---

## Gemini pool math

The Gemini API card shows the controller ledger:

- total limit = sum of `policy.gemini.pools` (observed: 4 + 5 + 1 = 10),
- `remaining` = total limit − spent − reservations (the ledger figure),
- `spendable` = total limit − spent − reservations − safety reserve,
- `spendableLimit` = total limit − safety (observed cap $9.00) — shown as the cap,
  not $10.00,
- pools: advisor, discretionary, safety; `available` per pool = limit − spent −
  reserved. Safety is non-spendable and always `available = 0` with a note.

Missing/malformed values stay unknown (`nil`), never zero. Safety is a reserve, not
extra spendable budget.

---

## Per-window freshness

Freshness is resolved **per tile**, not per provider. Each `QuotaWindow` carries
`observedAt`, `resetsAt`, and `availability` (measured / inactive / unknown). A
stale *window* never forces the whole provider to stale if the provider is live.
Per-window markers (Stale/Unknown/Inactive) render as a symbol plus a word.

### Staleness policy

`health == .ok` is reserved for a **fresh, measured** reading. Stale data keeps
its values but is marked `.stale` with status text such as "Stale · observed …".

| Provider | Stale threshold | Notes |
|---|---|---|
| Claude (live) | per `observedAt`; live until next probe | Undocumented local CLI; verified to use no inference. |
| Claude (cached live) | per `capturedAt` | Labelled Cached/Stale; used for max 6 h before controller fallback. |
| Claude (controller fallback) | 25 min since `claude.updatedAt` | Step-driven; often hours old. Beyond 6 h keep `.stale` and note "Telemetry older than 6 h; controller treats it as unknown". |
| Antigravity Gemini / Claude | 30 min since `observedAt` | Plugin poll ~10 min healthy; ~30 s retry while stale. |
| OpenAI (cached fallback) | 30 min | Only when the live read fails; app-owned quota-only cache. |
| Gemini API ledger | always `ok`, `provenance = .controllerLedger` | Not a live billing figure. |

### Expiry rule

If a snapshot is `.stale` and a window's `resetsAt <= now`, that window's value is
meaningless: AI Quota Bar sets `remainingFraction = nil` and shows "Window reset
passed · awaiting fresh usage" instead of a stale percentage.

### Inactive Claude

A window the provider reports as fully available but not started becomes `.inactive`
(`remainingFraction = 1.0`, `resetsAt = nil`); the UI shows "Ready" and **no** reset
countdown. OpenAI and Antigravity report the same state as 100 % with a reset one full
window after the reading; `UsagePace.isUnstarted` recognises both, for display only.

---

## The panel (v2.0)

- **A table, not cards.** Every account has the same two windows, so the panel is a table
  with the columns "5 hours" and "Week", named once. Five accounts with seven rows take
  about 420 pt; the cards of v1.5 took 725 pt.
- **`PanelModel`** (QuotaCore) turns snapshots, preferences, recorded readings and the clock
  into `PanelAccount`, `PanelLane` and `PanelNotice`. It is pure and tested; the views only
  draw it.
- **Colour means attention.** In Table and Compact bars are neutral ink; Rings and Large use
  green for enough, because they are made for a glance from a distance. Amber and red follow
  the thresholds, and always come with the number or a line of text.
- **Four designs (v2.1).** `PanelDesign` is stored in `DisplayPreferences`; an unknown value falls
  back to the table. `AccountRows` and `WindowReading` prepare the words and states once, and the
  four views in `AccountSummaries` only draw them, so that no design can say something else.
  `AccountView`, the notices and the details are shared. Choices reach the views as `PanelStyle`
  in the environment; `PanelView` observes `Settings` itself, so a change shows in the open panel.
- **Even-use mark.** `UsagePace.evenRemaining` is the share of the window's time that is left.
  Mark and pace lines each have a switch (v2.1).
- **Pace.** `UsagePace.pace` takes the rate over the last 75 minutes (5-hour window) or 30
  hours (week), the same as Baton, only within the current run of the window: readings of
  another window or from before a refill never count. Under nine minutes or two hours there is
  no projection. An end within the last 3 % before the reset is not reported.
- **Notices** appear only when there is something to know. The kinds are in `PanelNotice.Kind`.
- **One account open at a time**; the popover follows the height of its content
  (`NSHostingController.sizingOptions`) and scrolls only beyond the screen.
- **Menu-bar meter.** One bar per visible account, filled to its tightest window without
  model-specific limits. A template image unless something runs low.
- Unsupported services are never placeholder rows and never numbers.

---

## Low-overhead choices

- **SwiftPM + Command Line Tools**, no full Xcode dependency for building.
- **Codex app-server and Claude CLI are spawned per refresh** (no resident child
  process) with bounded timeouts (10 s / 12 s), drained stderr, and guaranteed
  reaping (defer) so no orphan is left. For Claude, single-flight and the 900 s
  cadence (forced only by manual refresh / reset rollover, with a 120 s retry after
  failure) stop overlapping probes. This keeps idle memory low.
- **Per-provider file-stamp cache** (mtime+size+inode, 16 entries) lets cheap file
  reads skip re-parsing unchanged files.
- The app is a single small menu-bar item; there is no background service beyond
  the optional LaunchAgent for launch-at-login.
- `LSUIElement` prevents a Dock icon / permanent window.

---

## Accessibility

- Every percentage is visible text (remaining primary; the primary figure is always
  labelled).
- Bars have accessible labels and values.
- Status is a line of text with a symbol, never colour alone.
- VoiceOver reads an account as one sentence; charts have a spoken summary.

---

## Security & read-only boundary

- The app reads only the documented files (see
  [DATA_SOURCES.md](DATA_SOURCES.md)). It never writes to `~/.local/share/opencode/**`
  or `~/.config/opencode/**`.
- It never reads, copies, logs, or transmits tokens/keys, and never reads the
  Keychain. Each provider CLI owns its own authentication (Codex sign-in, Claude
  OAuth); the app never touches it.
- No inference: quota retrieval never calls a paid model. The Claude read must
  observe zero tokens/`num_turns == 0`, or it trips a circuit breaker.
- **No network backend:** only the two provider-owned local CLI usage reads (Codex
  app-server, Claude Code `/usage`) may reach their provider. No external backend;
  no telemetry upload; no other network access. The single loopback exception is
  the on-demand Observatory summary (`127.0.0.1:8000`, 2.5 s timeout), described in
  AGENTS.md.
- The only things it writes are its own quota-only caches
  (`~/Library/Application Support/AIQuotaBar/openai-rate-limits.json`,
  `claude-usage.json`), settings (`UserDefaults` suite
  `io.github.muzzybear54.aiquotabar`), and, when enabled, its own LaunchAgent plist. The
  caches contain only normalized quota numbers, never credentials.
- DeepSeek is intentionally unavailable (no authorized balance access); it documents
  no API-key scopes, so the inference key is account-wide. No credential is read and
  no balance call is made.

---

## Limitations

- **Claude live `/usage` is an undocumented local command** (verified to use
  no inference). It is not an official API; its JSON shape may change across CLI
  versions. The circuit breaker guards against drift into paid inference.
- **The Codex app-server protocol is experimental/version-sensitive**, not a
  formally stabilized public API.
- **Claude controller telemetry is step-driven and may be stale** by design; it is
  labelled stale/controller-only, not authoritative.
- **The Gemini API figure is a controller ledger, not Cloud Billing.**
- **The OpenAI fallback path is a cached, quota-only file** written by this app and
  marked stale; live numbers require the `codex` CLI and sign-in.
- **Consumer Gemini app allowance and Google Cloud credits are unsupported** — no
  local read exists without credentials; they are not shown as numbers.
- The app reflects what local telemetry records; if telemetry is absent, rows show
  unavailable rather than estimates.
- The bundle is ad-hoc signed and not notarized; first launch may need
  right-click → Open.

---

## The `--probe` and `--render-preview` modes

- `--probe` prints a JSON `RefreshResult` (one object with `startedAt`,
  `finishedAt`, `duration`, `snapshots`) and exits without creating a status item.
  Exit status 0 when at least one provider produced a measured value; 2 when none
  did. This is the acceptance mode.
- `--render-preview <path>` renders the popover from fixture snapshots to a PNG
  and exits, for deterministic visual review.

Both are described fully in [ARCHITECTURE.md](ARCHITECTURE.md).
