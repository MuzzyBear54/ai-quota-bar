# AI Quota Bar — Data Sources

This document lists the exact interfaces AI Quota Bar reads for each provider,
the fields and units involved, staleness thresholds, and an explicit list of what
is **not** monitored.

All telemetry is **read-only**. AI Quota Bar never modifies
`~/.local/share/opencode/**` or `~/.config/opencode/**`, never reads Keychain or
credential files, and never asks a model to answer a quota question.

---

## Summary table

| Provider | Source | Key fields | Units | Freshness |
|---|---|---|---|---|
| Claude (live) | `claude -p "/usage" --output-format json --no-session-persistence --strict-mcp-config --mcp-config '{"mcpServers":{}}' --setting-sources ""` | `result` text lines, `is_error`, `local_command`, `num_turns`, `usage.*`, `total_cost_usd` | used percent **0…100** in text; remaining = `1 − used/100` | live; 25 min display threshold |
| Claude (cached live) | `~/Library/Application Support/AIQuotaBar/claude-usage.json` | `capturedAt`, parsed windows | same as live | **Cached/Stale**; max 6 h before controller fallback |
| Claude (status line) | `statusLine` JSON on stdin → `~/Library/Application Support/AIQuotaBar/statusline/<profile>.json` | `rate_limits.five_hour` / `seven_day` (`used_percentage`, epoch-seconds `resets_at`), model, version | used percent **0…100**; remaining = `1 − used/100` | fresh ≤ 15 min |
| Claude 2 (secondary) | separate cache `claude-usage-secondary.json`, workspace `claude-probe-secondary`, status line `statusline/secondary.json`; `CLAUDE_CONFIG_DIR=~/.claude-secondary` | same fields | same units | same thresholds |
| Claude (controller fallback) | `~/.local/share/opencode/availability/state.json` | `claude.fiveHour.utilization`, `claude.sevenDay.utilization`, `resetsAt`, `claude.updatedAt`, `scopes["provider:claude-agent"]` | used fraction **0…1**; epoch **ms** | 25 min |
| OpenAI (live) | `codex app-server` JSON-RPC `account/rateLimits/read` | `rateLimitsByLimitId[]`, `primary`/`secondary`, `rateLimitResetCredits`, `spendControlReached`, `individualLimit` | usedPercent **0…100**; resetsAt epoch **seconds** | live |
| OpenAI (cached) | `~/Library/Application Support/AIQuotaBar/openai-rate-limits.json` | normalized rate-limit reading | same as live | **Cached/Stale** |
| Antigravity Gemini | `~/.local/share/opencode/antigravity/state.json` | `pools["ag-gemini"].buckets[].remaining`, `resetAt`, `observedAt`, `credits.remaining`, `credits.at` | remaining fraction **0…1**; epoch **ms** | 30 min |
| Antigravity Claude | same file | `pools["ag-claude"]…` | remaining fraction **0…1** | 30 min |
| Gemini API | `~/.local/share/opencode/availability/budget.json` + `~/.config/opencode/availability/policy.json` | `spent`, `reservations`, `gemini.pools` | **USD** controller ledger | mtime; ledger |
| DeepSeek API | none | none | none | always unavailable |

---

## Per-provider detail

### Claude Pro (live `/usage`)

- **Command (verified 2026-12-02, Claude Code 2.1.330):**

  ```
  claude -p "/usage" --output-format json --no-session-persistence \
    --strict-mcp-config --mcp-config '{"mcpServers":{}}' --setting-sources ""
  ```

- **Executable resolution order:** `AIQUOTA_CLAUDE_PATH`, `~/.local/bin/claude`,
  `/opt/homebrew/bin/claude`, `/usr/local/bin/claude`, `/usr/bin/claude`.
- **Process hygiene:** neutral empty temporary working directory, 12 s bound,
  child reaped on every path, no model prompt and no MCP server. The CLI's own
  output text is the only data used; stdout is never logged or persisted raw.
- **Fixed workspace and cleanup:** probes run in
  `~/Library/Application Support/AIQuotaBar/claude-probe` (created 0700, rejects
  symlinks). One-shot startup cleanup removes only exact app-created legacy dirs
  `*AIQuotaBarClaudeProbe-*` under `~/.claude/projects` that are empty (zero
  files, recursive check), via `rmdir`, skipping a symlinked projects root. It
  never deletes user projects.
- **Zero-inference gate:** the JSON response is accepted only when all of:
  `is_error == false`, `local_command == "usage"`, `num_turns == 0`,
  `total_cost_usd == 0`, `usage.input_tokens == 0`, `usage.output_tokens == 0`,
  and every nested token/request counter is zero. If any check fails, a
  per-process circuit breaker stops live Claude polling until restart and a
  warning detail is shown. This detects a future CLI drift into paid inference
  after one turn; the response is never accepted as quota.
- **Single-flight and cadence:** probes are serialized. Default cadence is 900 s (15 min; probes ride the 5-minute refresh tick, so the effective interval is at least 895 s, typically 15–20 min); user-selectable 5/10/15/30 min. Manual header "Refresh" and a window
  reset rollover force one probe; a failed attempt retries after 120 s. The timer,
  wake, and popover-open never force a probe, so rapid opens do not spawn
  overlapping `claude` processes.
- **Parsed lines:**
  - `Current session: <n>% used` (optional `· resets <human>`)
  - `Current week (<label>): <n>% used` (optional `· resets <human>`), including
    `all models`, `Sonnet only`, and dynamic model-scoped labels.
- **Units:** `<n>` is used percent. Remaining fraction = `1 − n/100`.
- **Inactive session:** session `0%` with no reset text is `.inactive`
  (`remainingFraction = 1.0`, `resetsAt = nil`). The UI shows
  "Starts with first message"; no reset is invented.
- **Absent reset:** a measured session with `n > 0` and no reset text keeps
  `resetsAt = nil`.
- **Reset text formats:** `Dec 3 at 2am (Asia/Jerusalem)`,
  `Dec 3 at 1:59am (Asia/Jerusalem)`, `Dec 3 at 02:00 (Asia/Jerusalem)`, and
  ISO-8601 (`2026-12-03T02:00:00Z`). Year-less dates resolve to the nearest
  future occurrence (Dec→Jan rollover). The parsed minute is preserved; the
  app does not round to the official dashboard's displayed time. If parsing
  fails, `resetsAt` stays `nil` and the raw text is shown in details.
- **Provenance:** `.live`. `observedAt` is the probe time.
- **Controller badge:** `availability/state.json` is read separately. When the
  `provider:claude-agent` scope is exhausted/paused, a compact non-quota badge
  ("OpenCode paused · HH:mm") is attached, plus the full controller note in
  details. The badge never changes health and never hides live values.

### Claude status line (both profiles)

- **Source:** the officially documented Claude Code status-line interface
  (`https://code.claude.com/docs/en/statusline`). `Scripts/claude-statusline.py`
  is installed to `~/Library/Application Support/AIQuotaBar/claude-statusline.py`
  and referenced from each profile's `settings.json` with a distinct profile
  argument (`primary` / `secondary` / `work`).
- **Fields used:** `rate_limits.five_hour.used_percentage`,
  `rate_limits.seven_day.used_percentage`, their epoch-seconds `resets_at`,
  `model.display_name`, `version`, `context_window.used_percentage`,
  `cost.total_cost_usd`.
- **Sanitization:** the script writes only `schema`, `profile`, `written_at`,
  model id/name, Claude version, context percentage, cost and the two rate-limit
  windows. `session_id`, `transcript_path`, `cwd`, account identifiers,
  e-mail addresses and all credentials are discarded.
- **Attribution:** one file per profile; the app also requires the file's
  `profile` field to match. Files are read without following symlinks.
- **Freshness:** a snapshot is used as live for 15 minutes. Older snapshots are
  ignored in favour of the `/usage` probe and are only shown later as an
  explicitly stale fallback.
- **Availability:** `rate_limits` appears only for Pro/Max/Ultra accounts and
  only after the session's first API response; a session that never makes a
  request writes no rate-limit windows. The app then relies on `/usage`.
- **Dropped windows:** Claude Code omits a window once `resets_at` passes; the
  app's display-time reset rule also clears any window whose reset has passed.

### Claude account metadata (all profiles, v1.5)

- **Source:** Claude Code's own account file for the profile (`~/.claude.json`,
  `~/.claude-secondary/.claude.json`, `~/.claude-work/.claude.json`), which Claude Code
  updates at sign-in and whenever it fetches usage (including the app's `/usage` probe).
- **Fields used (whitelist):** organisation type, seat tier, billing type, rate-limit tiers,
  extra-usage flag; from the cached usage answer: fetch time, `extra_usage` (enabled, member
  monthly limit and used credits in minor units, currency, cap reached), server usage rows with
  one-decimal percentages, `weekly_scoped_shares` (e.g. Fable = 50 % of the weekly allowance)
  and the Claude Code share of the week. Nothing else is read into the app.
- **Shown as:** subtitle for profiles without a list price (Claude Work → "Enterprise · Premium
  seat") and detail rows: Seat, Rate-limit tier, Usage credits, `<model>` allowance, This week
  by surface, Account metadata (age), Account check (organisation mismatch, emphasised).
- **Usage credits wording:** off → "work stops at the plan limit until it resets"; enabled with
  a zero member cap → "work stops at the plan limit"; enabled with a cap → "usage beyond the plan
  limit is billed, up to $X/month" (emphasised); enabled without a cap → "no monthly cap"
  (emphasised).

### Claude usage history (v1.5)

Every new `ok` + live Claude snapshot is appended to
`~/Library/Application Support/AIQuotaBar/history/claude-<profile>.jsonl`: observation time,
profile key, source summary, per-window used % and reset, plus the one-decimal percentages when
Claude Code fetched usage within five minutes. Cached/stale readings are never recorded; unchanged
values at most hourly. Meant for a separate script that compares accounts.

### Trends of the other subscriptions (v2.0)

`~/Library/Application Support/AIQuotaBar/trends/<provider>.jsonl` holds the same line format
for OpenAI and both Antigravity pools: observation time, source summary, window id, used
percentage and reset. Same rules (0600, a line per change, at least one per hour, rotated at
4 MB). Windows that have not started are left out. The panel reads both folders, eight days
back, for the charts and the pace.

### Claude (cached live)

- **File:** `~/Library/Application Support/AIQuotaBar/claude-usage.json`.
- **Contents:** only `capturedAt` and parsed windows (id, label, kind, remaining,
  reset, availability, group). No prompt, transcript, session ID or credential.
- **Use:** when a live probe fails or the breaker is tripped, the last successful
  reading is shown as `Cached`/`Stale` with its age. If the cache is older than
  6 h, the app falls through to controller telemetry instead. A transient
  timeout never drops straight to controller data while a fresh cache exists.
- **Outbound share to the controller:** the sanitized `claude-usage.json` cache
  (normalized quota numbers only, no credentials) is read by the OpenCode
  availability controller (`~/.config/opencode/availability/claude-live.ts`) as
  a documented outbound share, with a 15-minute freshness window. The app does not
  read or write controller config and does not probe on the controller's behalf.

### Claude (controller fallback)

- **File:** `~/.local/share/opencode/availability/state.json`.
- **Fields:**
  - `claude.fiveHour.utilization` / `claude.sevenDay.utilization` — **used**
    fraction, 0…1. Remaining = `1 − utilization`.
  - `claude.fiveHour.resetsAt` / `claude.sevenDay.resetsAt` — epoch **ms**.
  - `claude.updatedAt` — controller update time (epoch ms).
  - `scopes["provider:claude-agent"]` — controller pause/exhaustion state.
- **Provenance:** `.controllerTelemetry`; labelled "Controller only" when used as
  a fallback. Stale after **25 minutes**. Beyond 6 h the controller itself treats
  the reading as unknown.

### Antigravity Gemini / Claude

- **File:** `~/.local/share/opencode/antigravity/state.json` (plugin cache of
  `agy /usage`). AI Quota Bar does **not** run `agy`; the plugin owns the lease
  and poll.
- **Plugin-owned poll.** The OpenCode Antigravity plugin polls `agy` on its own
  cadence: every ~10 minutes while healthy, retrying every ~30 seconds while the
  last success is older than 10 minutes. The app cannot change this cadence.
- **Read-only events tail.** The app reads the **tail** of the plugin's
  `events.jsonl` (`~/.local/share/opencode/antigravity/events.jsonl`) **read-only**
  to observe the plugin's last poll and any error. It never appends to, modifies,
  or writes that file.
- **Manual Refresh.** Manual Refresh forces an immediate, cache-bypassing re-read
  of `state.json` together with the events tail. It **cannot and does not** trigger
  a provider poll: there is no supported external refresh trigger, and the app must
  not spawn `agy` or write into OpenCode data. When the plugin's poll is failing,
  the app surfaces `OpenCode Antigravity poller failing since HH:mm — <sanitized
  error>` plus `Last provider poll HH:mm (failed)`.
- **Pools:** both `ag-gemini` and `ag-claude` are surfaced, each with every
  bucket the plugin reports. The verified raw `/usage` currently returns exactly
  two groups × two buckets (5-hour and weekly).
- **Fields (per pool):**
  - `buckets[].remaining` — **remaining** fraction, 0…1 (already remaining).
  - `buckets[].resetAt` — epoch **ms**.
  - `observedAt` — when the plugin last ticked; copied to every window's
    `observedAt`.
  - `credits.remaining`, `credits.at` — Antigravity credits, shown as detail
    rows, not as a quota window and not as money.
- **Provenance:** `.controllerTelemetry`; stale after **30 minutes**.
- **Unknown pools:** if the plugin reports a group the app does not know, it is
  not invented. The two known pools are read by key.
- **Unsupported:** the consumer Gemini app allowance has no supported local
  interface. A detail row says "Not monitored — no supported local interface."

### OpenAI (ChatGPT plan) — live

- **Interface:** spawn `codex app-server`, JSON-RPC `initialize` then
  `account/rateLimits/read`, terminate the child. 10 s timeout; no model turn.
- **Primary shape:** `rateLimits` (older responses) with `primary`, `secondary`,
  `planType`, `credits.hasCredits`, `credits.balance`, `individualLimit`,
  `spendControlReached`, `rateLimitReachedType`.
- **Dynamic limits:** if `rateLimitsByLimitId` is present and non-empty, every
  entry is parsed into `limitsByID`, with per-limit windows, credits, plan,
  spend-control and individual-limit fields. Each limit produces up to one
  5-hour and one weekly window. `groupLabel` is set only when more than one
  limit is present (`limitName ?? limitId`); a single limit keeps `groupLabel`
  nil and the labels remain "5-hour"/"Weekly", even if the server supplies a
  display name.
- **Reset credits:** `rateLimitResetCredits.availableCount` and each
  `rateLimitResetCredits.credits[]` entry (`id`, `title`, `expiresAt`, `status`)
  are surfaced in details. `credits.balance` is shown as a credit count/string
  only when `hasCredits == true`; it is never formatted as money.
- **Units:** `usedPercent` 0…100; remaining = `1 − usedPercent/100`.
  `resetsAt` is epoch **seconds**. Window observedAt = the read's `capturedAt`.
- **Provenance:** `.live`.

### OpenAI — cached fallback

- **File:** `~/Library/Application Support/AIQuotaBar/openai-rate-limits.json`,
  written after a successful live read. It contains only the normalized reading,
  including optional dynamic-limit and reset-credit fields. Older caches without
  those fields still decode (missing fields stay `nil`/empty).
- **Use:** live failure/timeout/malformed, but not authentication failure.
- **Staleness:** marked cached/stale; never presented as live.
- **Privacy:** `~/.codex/sessions/**` is not read at all.

### Gemini API (controller ledger, $10/mo pools)

- **Files:**
  - `~/.local/share/opencode/availability/budget.json` →
    `spent.advisor`, `spent.discretionary`, `reservations`.
  - `~/.config/opencode/availability/policy.json` →
    `gemini.pools.advisor`, `gemini.pools.discretionary`, `gemini.pools.safety`.
- **Units:** USD.
- **Accounting:**
  - `limit` = advisor + discretionary + safety (currently 4 + 5 + 1 = 10).
  - `remaining` = limit − spent − reservations (the ledger figure).
  - `spendable` = limit − spent − reservations − safety (excludes the
    non-spendable reserve; clamped ≥ 0).
  - `spendableLimit` = limit − safety (currently 9.00; this is the cap shown,
    not 10.00).
  - `pools` = advisor, discretionary, safety. A pool's `available` is
    limit − spent − reserved for that pool. Safety is always non-spendable
    (`available = 0`) with a note.
- **Reservations:** numeric entries or `{amount, pool}` objects are summed.
  Any pool name outside `{advisor, discretionary, safety}` is treated as
  unidentified. When an unidentified reservation exists it is subtracted from
  the aggregate `remaining`/`spendable`, and every spendable pool's
  `reserved`/`available` is reported as unknown (nil) with an "Unallocated
  reservation; pool availability unknown" note rather than assuming zero.
- **Missing vs empty:** an explicitly empty `reservations: {}` is a valid zero
  (`reservationCount = 0`). A missing/null/malformed reservations key remains
  unknown: `remaining`, `spendable` and `reservationCount` stay `nil`; they are
  never replaced with zero. The same applies to missing spent or policy fields.
- **Provenance:** `.controllerLedger`. This is **not** Google Cloud Billing and
  is not an authoritative provider balance.

### DeepSeek API

- **No source file is read** and **no quota is shown**.
- Always `.unavailable` with the note "No authorized balance access". DeepSeek
  documents no API-key scopes, so the inference key is account-wide; inspecting a
  third party's account-wide balance is not authorized. No credential is read, no
  balance call is made, and nothing is fabricated.

---

## Staleness thresholds (reference)

| Provider | Threshold |
|---|---|
| Claude live / controller | 25 minutes |
| Antigravity Gemini / Claude | 30 minutes |
| OpenAI live | live (window resets govern expiry) |
| OpenAI cached fallback | cached by definition |
| Claude cached live | cached; max 6 h before controller fallback |
| Gemini API ledger | mtime-based; ledger provenance |

`health == .ok` is used only for a fresh, measured reading. Stale, cached,
ledger-only and partial data are labelled and never presented as authoritative
current quota.

---

## Expiry rule

When a window's `resetsAt <= now`, its old value no longer describes the current
window: the app sets `remainingFraction = nil` and shows "Window reset passed ·
awaiting fresh usage" instead of a stale percentage. Inactive Claude sessions
have no reset and are not affected.

---

## Unsupported / not monitored — explicit list

- **Consumer Gemini app allowance (Google AI Pro):** no supported local interface
  found. No number is displayed; a compact "Not monitored" detail explains why.
- **Google Cloud credits:** no authoritative local read without Cloud Billing
  credentials. No number is displayed. The controller ledger is distinctly
  labelled.
- **DeepSeek:** unavailable; no authorized balance access (account-wide key, no
  documented scopes), so no credential is read and no balance call is made.
- **Claude controller telemetry used as fallback** is step-driven and may be
  hours old; it is never labelled live.
- **Antigravity** data is only as fresh as the plugin's last tick.

---

## Read-only & privacy

AI Quota Bar reads only the interfaces above. It runs `claude -p "/usage"` with
session persistence disabled and MCP servers disabled, runs the Codex app-server
usage read, and never runs `agy`. It never writes to controller telemetry, never
reads or transmits credentials, and never calls a paid model for quota. Full
guarantees are in [README](../README.md), [AGENTS.md](../AGENTS.md), and the
v1.1 evidence pack.
