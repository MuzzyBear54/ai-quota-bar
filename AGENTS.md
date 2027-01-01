# AGENTS.md — AI Quota Bar

Local, personal macOS menu-bar utility. Read-only consumer of existing OpenCode/Antigravity
telemetry.

## Hard rules
- **Read-only telemetry.** Never modify `~/.local/share/opencode/**`, `~/.config/opencode/**`,
  agent routing, provider config, budgets or sessions from application code. The app reads — never
  writes — the plugin's Antigravity `state.json` and the tail of its `events.jsonl`; it never launches
  `agy` and cannot trigger the plugin's provider poll.
- **No credentials.** Never read, copy, log or transmit tokens/keys. Do not read Keychain.
  Each provider CLI owns its own authentication (`codex login`, Claude Code OAuth); the app never
  touches it. The app's own caches under `~/Library/Application Support/AIQuotaBar/`
  (`openai-rate-limits.json`, `claude-usage.json`) contain only normalized quota numbers — never
  credentials. DeepSeek is unavailable: it documents no API-key scopes, so the inference key is
  account-wide, and inspecting a third party's account-wide balance is not authorized. No credential
  is read and no balance call is made; none is requested.
- **No inference.** Quota retrieval must not call a paid model. Only provider-owned local CLI
  usage reads are authorized:
  - Codex app-server usage read (OpenAI).
  - The read-only Claude Code local command
    `claude -p "/usage" --output-format json --no-session-persistence --strict-mcp-config --mcp-config '{"mcpServers":{}}' --setting-sources ""`
    — a zero-inference `/usage` read (must observe `num_turns == 0`, 0 tokens, 0 cost). It runs in
    the fixed, app-owned workspace `~/Library/Application Support/AIQuotaBar/claude-probe` (created
    mode 0700; symlinks rejected); never pass a model or any prompt beyond `/usage`; never use
    `--bare` (it disables OAuth/keychain). One-shot startup cleanup removes only exact app-created
    legacy dirs `*AIQuotaBarClaudeProbe-*` under `~/.claude/projects` that are empty (zero files,
    recursive check) via `rmdir`, and skips a symlinked projects root; it never deletes user projects.
  If the Claude read ever returns nonzero tokens/cost or `num_turns > 0`, treat it as a circuit-
  breaker trip: stop live Claude polling for the rest of the process and fall back to cache/controller
  telemetry.
  The same read runs once per Claude profile: Claude 1 (`CLAUDE_CONFIG_DIR` unset, workspace
  `claude-probe`), Claude 2 (`~/.claude-secondary`, `claude-probe-secondary`) and Claude Work
  (`~/.claude-work`, `claude-probe-work`, v1.5), each with its own gate, breaker and cache.
- **Claude account metadata (v1.5, local file read only).** For each profile the app may read Claude
  Code's own account file (`~/.claude.json` for Claude 1, `<config dir>/.claude.json` otherwise),
  regular files only (symlinks rejected), ≤ 32 MB, and extract **only**: `oauthAccount.{organizationType,
  seatTier, billingType, userRateLimitTier, organizationRateLimitTier, hasExtraUsageEnabled}` and, from
  `cachedUsageUtilization`, `fetchedAtMs`, `extra_usage.{is_enabled, monthly_limit, used_credits, currency,
  decimal_places, spend_limit_reached}`, `limits[].{kind, scope display name, percent(_precise), resets_at}`,
  `weekly_scoped_shares` and the Claude Code row of `seven_day_breakdown`. Never e-mail, names, account or
  organisation ids, projects/history or anything else; never write the file; nothing extracted is persisted
  except the precise percentages in the usage history below. The file holds no credentials (Claude Code
  keeps them in the Keychain), and no network request is made.
- **Usage history (v1.5).** The app appends normalized live Claude readings (time, profile key, source
  summary, window id/used %/reset, optional precise %) to `~/Library/Application Support/AIQuotaBar/
  history/claude-<profile>.jsonl` (0600, rotated at 4 MB) for the capacity comparison
  (read by a separate script). Nothing else is ever written there.
  Since v2.0 the same fields for OpenAI and Antigravity go to `trends/<provider>.jsonl` (same rules),
  and the panel reads both folders for its charts and projections.
- **Files other programs read.** [Baton](https://github.com/MuzzyBear54/baton) and scripts read
  `claude-usage*.json`, `openai-rate-limits.json`, `statusline/`, `history/` and the output of `--probe`. These formats may
  gain fields but never lose or rename any.
- **No network backend.** Only the two provider-owned local CLI usage reads (Codex app-server,
  Claude Code `/usage`) may reach their provider. No external backend; no telemetry upload; no other
  network access.
- **Loopback Observatory exception.** The local OpenCode Observatory at `127.0.0.1:8000` may be
  contacted **only on demand** from the "…" menu ("Usage summary…"), loopback-only, with a 2.5 s
  timeout, no background polling, no SQLite reads, and no service launched by the app. It stays out
  of the quota popover. This is a narrowly scoped exception to the "No network backend" rule.
- **Honesty of states.** Live, cached, ledger-only or partial data is labelled as such; never
  presented as authoritative current quota. One provider failure never blocks another.
- **No auto-purchase / top-up / subscription change.**

## Layout
- `Sources/QuotaCore` — models, readers, codex client, aggregation (platform-independent);
  `PanelModel` (what the panel shows) and `UsagePace` (projections) are pure and tested.
- `Sources/QuotaBarApp` — AppKit status item + SwiftUI popover (`PanelView` → `AccountView` →
  `AccountSummaries` (the four designs), `WindowChart`), `MenuBarIcon`, Settings panes.
- `Tests/QuotaCoreTests` — fixture-driven executable check harness (`swift run QuotaCoreChecks`).
- `Scripts/` — bundle, install, uninstall.
- `docs/` — design, data sources, user guide, uninstall.

## Build / test
```
swift build -c release
swift run QuotaCoreChecks
Scripts/make_app_bundle.sh
Scripts/install.sh
```

## Verification
- `AIQuotaBar --probe` prints JSON snapshots without UI (acceptance check).
- `AIQuotaBar --render-preview <png> [--appearance dark] [--fixture live|low|stale|unavailable|real]
  [--design compact|table|rings|large] [--no-pace] [--no-marks] [--expand <provider id>]` renders the
  panel; `--render-settings <png> --settings-tab 0…5` (5 is the Panel pane) and
  `--render-meter <png>` the other views. `real` reads this Mac's accounts.
- `AIQuotaBar --demo [seconds]` shows the real menu-bar item and panel beside a running copy and reports
  sizes, focus and Escape. Glass is visible only there, not in the PNGs.
- Never edit global agent configuration as part of app work.
