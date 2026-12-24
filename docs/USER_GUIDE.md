# AI Quota Bar — User Guide

This guide explains how to read the menu-bar popover, what each group/tile and
badge means, and how to troubleshoot common situations. AI Quota Bar is a view
over local telemetry and two provider-owned local CLI usage reads; it is honest
about when data is stale, cached, or not authoritative.

---

## The menu-bar icon

After installing and opening the app, you'll see an **AI Quotas** icon in the menu
bar (top-right). Click it to open the popover. The popover is transient: it closes
when you click elsewhere. There is no Dock icon and no permanent window.

The app refreshes on launch, when you open the popover if the last refresh is older
than 60 seconds, and on the configured timer. The **Claude probe** runs on its own
cadence (default 15 min; set via the gear menu → "Claude probe").

---

## Reading the popover

The popover is organized into **groups** in this order: **OpenAI**, **Claude 1**
(`~/.claude`), **Claude 2** (`~/.claude-secondary`), **Google AI Pro**
(Antigravity), **Gemini API**, then a compact **DeepSeek** row.
Each quota resource is a **tile**; a group can have one or more tiles.

### Tiles

Each quota resource shows a pair of tiles: the **5-hour** tile first, then the
**Weekly** tile, at equal width and baseline. Each tile shows:

- a **big remaining %** (e.g. `91%`),
- a thin accent progress capsule that fills with the remaining fraction,
- a reset/countdown line (`Resets 4h 41m`) or a state line such as
  `Starts with first message`,
- a **per-window marker** (Stale / Unknown / Inactive) shown as a symbol plus a
  word — never colour alone.

Remaining is always the primary number. No `used %` is shown in the main view; a
matching percentage is shown only in the details drawer.

### Unsupported items are not numbers

Items that AI Quota Bar cannot read are **not shown as numbers**. For example, the
consumer Gemini app allowance and Google Cloud credits appear only as compact
"Not monitored" notes/details — never as a fabricated figure.

---

## Groups

- **OpenAI** — rate-limit windows from the `codex app-server` protocol (live), with
  full limit and reset-credit coverage.
- **Claude** — live quota from the read-only `claude -p "/usage"` local command
  (0-inference). If live is unavailable, it falls back to cached live, then to
  OpenCode controller telemetry (see badges).
- **Google AI Pro (Antigravity)** — two sub-pools: **Gemini Models** and
  **Claude & GPT**, each with 5-hour and weekly windows.
- **Gemini API** — a dollar **Spendable** figure (see below), not a percentage
  window.
- **DeepSeek API** — a compact unavailable row (no authorized balance access).

### Google AI Pro (Antigravity) — account-level details

Account-level information is shown **once** at the group level, not repeated under
each pool:

- **Source** and **Observed** timestamps.
- **Purchased credits** — a separate balance from the included subscription
  allowance. When there is no purchased balance it shows `0 (none in use)`, with a
  caption that purchased credits are separate from the included subscription
  allowance.
- **Included allowance** — "Shown in the pool rows".
- **Consumer Gemini app allowance** — not monitored (no supported local interface).
- **Last provider poll** — when the plugin's poll last succeeded (see below).

If the plugin's poll is failing, the group shows **"OpenCode Antigravity poller
failing since HH:mm"** plus the sanitized error, and **"Last provider poll HH:mm
(failed)"**. That means the poll has not succeeded for a while, so the shown numbers
are from the last successful poll. To recover, re-verify your Antigravity account /
sign in again in OpenCode; the app recovers automatically when the plugin's next poll
succeeds. Refreshing the app re-reads the current state but does **not** force the
plugin to poll.

---

## Status badges

A badge under a group name tells you how much to trust its numbers.

| Badge | Meaning |
|---|---|
| **Live** | A fresh reading taken directly from the provider via a provider-owned local CLI (OpenAI `codex app-server`, Claude Code `/usage`). |
| **Controller** | Fresh telemetry from the local OpenCode controller/plugin (Antigravity pools, and Claude when a live read is unavailable). Recent, but a local observation rather than the provider dashboard or a measured `/usage` read. |
| **Ledger** | A controller-side ledger figure (Gemini API), not an authoritative provider billing number. |
| **Cached** | Recovered from an app-owned local cache (`openai-rate-limits.json`, `claude-usage.json`); not current. |
| **Stale** | Values are kept but the observation is old (see the timestamp, e.g. "Stale · 3h ago"). Not authoritative. |
| **Partial** | Some tiles in the group are fresh, others stale. |
| **Paused** | The OpenCode controller has paused a provider (e.g. "OpenCode paused · 05:25"). This is a non-quota controller state, not a provider quota. |
| **Unavailable** | The source is missing or unreadable. No number is fabricated. |

A stale **window** is marked on that tile only; it does not force the whole group
to stale if the provider itself is live.

---

## Provider organization (v1.4)

Open **Settings** from the sliders button in the popover header, the gear menu,
or the right-click menu.

- **Providers** — enable/disable monitoring, rename, and reorder with drag or the
  up/down arrows. “Default order” restores Claude 1 → Claude 2 → OpenAI → the
  rest. Gemini API and DeepSeek start disabled; enabling them brings back their
  existing implementation and caches without a rebuild.
- **Display** — compact cards and “Expand all cards”; collapsed state is
  remembered per provider.
- **Menu Bar** — choose icons, icons + labels, five-hour, weekly, both windows,
  next reset, or minimal; choose which providers appear; adjust low/critical
  thresholds.
- **Notifications** — permission, event rules, participating accounts, failure
  threshold, billing lead days, test notification and reset history.
- **Billing** — per-account manual estimate: monthly/annual, amount, currency,
  anchor date. Shown in expanded details and the card tooltip.
- **Claude** — terminal choice, working directory, and explicit Launch Claude 1/2.

## Compact, collapsed and per-provider refresh (v1.4)

Compact mode reduces padding but keeps the percentage, bar and reset line. The
chevron at the left of a card collapses it to a one-line summary while keeping
the name, status and warning. The small arrow at the right of a header refreshes
only that provider; other cards keep their readings. A failed single-provider
refresh keeps the last measured values and marks them stale instead of blanking
the card.

## Menu bar, pin and shortcut (v1.4)

The menu bar can show provider icons, labels, five-hour or weekly remaining,
both windows, the next reset, or a minimal glyph. Warnings append `!` (low),
`!!` (critical) or `✕` (empty) next to the number; colour is never the only cue.
Right-click the status item for Open, Refresh All, Observatory, Settings, Launch
Claude 1/2, Pin and Quit. The pin button in the popover keeps it open while you
use other apps; the X closes it and unpinning restores click-outside dismissal.
The default global shortcut is **⌃⌥⌘Q**; change or disable it in
Settings → General.

## Billing and notifications (v1.4)

Billing is a manual estimate. Enter the amount and the next (or a past) charge
date; subsequent renewals preserve that day, including month-end and leap-year
cases. The app never reads bills, e-mail or card data. Notifications are off by
default; enabling them asks macOS for permission. They fire when a window
crosses into low/critical/empty, after a confirmed reset, after several
consecutive monitoring failures, when sign-in is required, or shortly before a
configured charge. Repeated unchanged states are deduplicated.

## Claude specifics

**Two accounts.** Claude 1 and Claude 2 are separate Claude Code profiles with
separate logins. They are read and displayed independently; one account's
failure never blocks the other. Claude 1 may fall back to OpenCode controller
telemetry; Claude 2 never does. Each card shows its plan and the Pro list price
(`$20/mo`), and the details drawer shows the profile path, the exact reset times
and the age of the reading.

Each profile's Claude Code status line writes a sanitized local snapshot from
the official `rate_limits` JSON. That snapshot is used while it is fresh (up to
15 minutes) because it updates between scheduled reads; otherwise the
zero-inference `/usage` read is used. A stale or missing status line is labelled
and never presented as current.

### Inactive session — "Starts with first message"

A Claude 5-hour window that is fully unused and not yet started shows a distinct,
muted idle tile (100% or "Ready") with the footer **"Starts with first message"**.
It is not shown as an active 0%-used window, and it never shows a reset countdown.
The Weekly tile renders independently.

### Controller paused pill

If OpenCode has paused Claude, the Claude group header shows a compact non-quota
badge such as **"OpenCode paused · 05:25"**. This is the controller's cooldown
state, **not** a provider quota. Live values are still shown (not hidden), and the
full controller text lives in the details drawer.

### Live vs. controller

When live `/usage` succeeds, Claude shows **Live** values. If the live read is
unavailable (CLI missing, OAuth not signed in, or a circuit-breaker trip), the app
falls back to cached live (Cached/Stale), then to controller telemetry
(**Controller only**). A detail row explains which source is in use, e.g.
"Live Claude /usage unavailable: …; showing controller telemetry".

---

## Gemini API — Spendable vs. ledger

The Gemini API card shows dollars, not percentages:

- **Primary: Spendable** (e.g. `$4.63`), labelled **Spendable · OpenCode cap**.
- The bar fills against the **spendable cap** (e.g. `of $9.00 cap` — the total
  pool minus the non-spendable safety reserve, not the full $10.00).
- The secondary line shows the **ledger remaining** (e.g. `Ledger $5.63`), the
  **safety reserve** (e.g. `Reserve $1.00`), and the period.
- Pool rows (advisor, discretionary, safety) and reservations live in the details.
  Safety is non-spendable and always shows available `0` with a note.

This is a **controller ledger, not Google Cloud Billing**. There is no supported
programmatic credit balance, so the spendable figure is an **OpenCode cap**, not
Google AI Studio credits — the UI shows a "Not Google AI Studio credits" note and a
link to https://aistudio.google.com/billing.

---

## Details drawer

Click a group header (or its chevron) to open that group's details: source line,
observation time, reset credits, pool rows, reservations, controller notes, and
diagnostics. Drawers default to collapsed; only one is open at a time.

---

## Refresh

- **Manual refresh:** click the refresh button in the popover. This forces one
  Claude probe immediately.
- **Claude probe cadence:** the live Claude `/usage` probe defaults to every 15
  minutes. Set it from the gear menu → "Claude probe": 5, 10, 15, or 30 minutes.
  Manual refresh and a window reset rollover force a probe; a failed attempt retries
  after 120 s. The timer, wake, and opening the popover never force a probe.
- Refreshes happen on launch, when you open the popover (if older than 60 s), and
  on the configured timer.
- If the Mac sleeps, the timer pauses and a refresh happens on wake.

---

## Usage summary (Observatory)

The gear menu offers **"Usage summary…"**, which opens a small window summarizing
the local OpenCode Observatory (`http://127.0.0.1:8000`). It is strictly on-demand:
loopback-only, with a 2.5 s timeout, no background polling, and no SQLite reads. It
never runs automatically and stays out of the quota popover.

---

## Launch at Login

Launch-at-login is **off by default**. To enable it:

1. Open the popover.
2. Open the **gear** menu.
3. Enable **"Launch at Login"**.

This writes a LaunchAgent (`~/Library/LaunchAgents/io.github.muzzybear54.aiquotabar.plist`)
that points at the installed app. If the app is not at the installed location
(`~/Applications/AIQuotaBar.app`), the toggle reports unavailable instead of
crashing.

You can also manage this from the command line with
`Scripts/launch-agent.sh enable|disable|status` (from the project root).

---

## Troubleshooting

### OpenAI shows "Sign-in required"
Run `codex login` in your terminal, then refresh. AI Quota Bar never reads your
credentials; it only asks `codex` to report rate limits.

### Claude shows "Stale" after a failed single refresh
The last measured windows are kept and marked stale. Use the header refresh
arrow to retry; the provider's own cache and the Claude status line are used
first. A stale reading is never presented as current quota.

### Claude shows "Live Claude /usage unavailable …"
The live read could not run. Common causes: the `claude` CLI is not installed or
not signed in (OAuth), or a circuit-breaker trip stopped live polling after a read
that looked like inference. The app shows cached live or controller telemetry as a
labelled fallback. Sign in / reinstall the CLI and restart the app to resume live.

### Claude shows an idle 100% / "Ready" tile
That's an **inactive** 5-hour session — it starts counting only once you send your
first message. It is not an active full quota.

### Claude group shows an "OpenCode paused" pill
OpenCode's controller paused Claude (cooldown/exhaustion). This is a controller
state, not your Claude quota; the live values shown are still current. The pill
clears when the controller resumes.

### Antigravity rows show "Stale"
Antigravity rows come from the plugin telemetry file
(`~/.local/share/opencode/antigravity/state.json`), refreshed by the plugin's own
poll (about every 10 minutes when healthy). If the Antigravity plugin is not
running, the file stops updating and the row goes stale after 30 minutes. Check
the plugin is enabled in OpenCode.

### Antigravity shows "poller failing since"
The plugin's own poll of Antigravity account eligibility is failing — often because
the Antigravity account needs to be re-verified, or signed in again, in OpenCode.
The app shows numbers from the last successful poll and how long ago it was.
Re-verify / sign in again; the app recovers automatically when the plugin's next
poll succeeds. The app's Refresh re-reads the current state but does **not** force
the plugin to poll.

### A row shows "Unavailable"
The source for that provider is missing or unreadable on this machine, or the
service is intentionally unsupported (e.g. consumer Gemini app allowance, Google
Cloud credits). No number is fabricated — the row stays honest.

### The icon is missing from the menu bar
Make sure the app is running. If you quit it, click it again from `~/Applications`
(or re-run `Scripts/install.sh`). Menu-bar items disappear when the app quits.

### First launch is blocked by Gatekeeper
The app is ad-hoc signed and not notarized. Right-click the app in `~/Applications`
and choose **Open**, or allow it in **System Settings → Privacy & Security**.

---

## Accessibility

AI Quota Bar is built so it can be read without relying on colour alone:

- Every percentage is visible text (remaining, and the primary figure is always
  labelled).
- Status is conveyed with a symbol plus a word, never colour alone.
- Per-window markers (Stale/Unknown/Inactive) always include a word.

---

## Privacy reminder

AI Quota Bar is a **read-only** consumer. It never writes to OpenCode's data
directories, never reads or transmits API keys or tokens, never reads the Keychain
(each provider CLI owns its auth), never calls a paid model, and has no network
backend other than the two provider-owned local CLI usage reads (Codex app-server,
Claude Code `/usage`). See the [README](../README.md) and [Design](DESIGN.md) for
details.
