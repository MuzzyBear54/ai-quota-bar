# Architecture and interface contract

This document is the write contract for the implementation wave. Types in
`Sources/QuotaCore/Models.swift` are **frozen**; change them only on purpose.
One writer per path set.

> Historical: this contract ordered the first implementation wave. Where it differs from
> [DESIGN.md](DESIGN.md) (interface, refresh rules, previews), DESIGN.md counts. The parts
> on read-only access and process handling still hold.

## Targets

| Target | Path | Owner stream |
|---|---|---|
| `QuotaCore` | `Sources/QuotaCore/**` | Core writer |
| `QuotaBarApp` | `Sources/QuotaBarApp/**` | UI writer |
| `QuotaCoreTests` | `Tests/QuotaCoreTests/**` | Core writer |
| scripts + docs | `Scripts/**`, `docs/**`, `README.md` | Packaging writer |

`Package.swift` and `Models.swift` are Build-owned; do not edit.

## Core contract

Public entry point used by the app and by `--probe`:

```swift
public struct QuotaPaths: Sendable {
    public var availabilityState: URL   // ~/.local/share/opencode/availability/state.json
    public var budget: URL              // ~/.local/share/opencode/availability/budget.json
    public var policy: URL              // ~/.config/opencode/availability/policy.json
    public var antigravityState: URL    // ~/.local/share/opencode/antigravity/state.json
    public var codexSessions: URL       // ~/.codex/sessions
    public var codexExecutable: URL?    // resolved ~/.local/bin/codex | /opt/homebrew/bin/codex
    public static var live: QuotaPaths { get }
    public init(...)
}

public final class QuotaAggregator: Sendable {
    public init(paths: QuotaPaths, codex: (any CodexRateLimitSource)? = nil)
    public func refresh(now: Date) async -> RefreshResult
}
```

Requirements:
- Providers run concurrently (`withTaskGroup`); total refresh ≈ slowest provider, not sum.
- `refresh(now:onSnapshot:)` publishes each snapshot as it completes; one slow provider
  never delays the others in the UI. `refresh(now:)` keeps the aggregate result.
- `SnapshotFreshness.resolved(_:now:)` is applied at display time, so an aging or
  reset-crossing value cannot keep a Live/Controller badge.
- Each provider catches every error and returns a `ProviderSnapshot` with `health`
  `unavailable`/`error`/`authRequired`; no throw escapes `refresh`.
- Order of `snapshots` is `ProviderID.allCases` order.
- Default freshness: Claude 25 min (`claude.updatedAt`), Antigravity 30 min
  (`pools.*.observedAt`), Gemini ledger always `ok` but `provenance = .controllerLedger`
  and `observedAt` = file mtime, OpenAI cached fallback stale after 30 min.
- `health == .ok` only for a fresh, measured reading. Stale data keeps its values but
  is marked `.stale` with `statusText` "Stale · observed …".
- Never fabricate a fraction or a dollar figure. Missing → `nil` → UI "—".
- Never read message text, prompts, tokens, keys or auth files.
- Codex: spawn `app-server`, JSON-RPC `initialize` then `account/rateLimits/read`,
  terminate the child; 10 s timeout; drain stderr; no model turn. On failure, fall back
  to the app-owned quota-only cache `~/Library/Application Support/AIQuotaBar/openai-rate-limits.json`
  and mark it stale. Never read Codex session files or message bodies.
- Claude: `state.json` → `claude.fiveHour/sevenDay.utilization` is the **used** fraction;
  remaining = 1 − utilization. `resetsAt` is epoch milliseconds.
- Antigravity: `buckets[].remaining` is the **remaining** fraction; `resetAt` epoch ms.
- Budget: `spent.advisor + spent.discretionary` against
  `policy.gemini.pools.advisor + discretionary + safety` (10.00). `safety` is a reserve,
  not extra spendable budget. Note: "Controller ledger — not Cloud Billing".
- DeepSeek: always `.unavailable` with note "No authorized balance access" (DeepSeek
  documents no API-key scopes, so the inference key is account-wide; inspecting a third
  party's account-wide balance is not authorized). No network, no credential read, no
  balance call.

### Probe output

`QuotaAggregator` + a Codable encoder; the app's `--probe` prints one JSON object:

```json
{"startedAt":"…","finishedAt":"…","duration":1.2,"snapshots":[{…}]}
```

Dates ISO-8601. Exit status 0 when at least one provider produced a measured value,
2 when none did.

## Quality-of-life layer (v1.4)

- Provider enablement, order, custom names and menu-bar visibility live in one
  `ProviderPreferences` value. Gemini API and DeepSeek are disabled by default;
  disabled providers are never sent to the aggregator, so their probes/reads do
  not run. Re-enabling is a settings change only.
- Default order: Claude 1, Claude 2, OpenAI, then the remaining providers in
  historical order. The same order drives the popover and menu bar.
- Every card can be collapsed (persisted), rendered compact, and refreshed
  individually. Single-provider refresh uses the same provider gate; a failed
  refresh preserves the last measured windows and marks them stale.
- Reset countdowns use one formatter (`42m`, `3h 25m`, `2d 6h`) and tooltips
  carry the exact local reset time and observation age.
- Manual billing metadata is stored per provider and displayed as an estimate.
  Renewals preserve the anchor day (31st clamps in short months; 29 February
  clamps in non-leap years). No billing API is contacted.
- Menu bar modes: icons, icons+labels, five-hour, weekly, both windows, next
  reset, minimal. Per-provider visibility is independent of monitoring.
- Native notifications use `UNUserNotificationCenter`; decisions come from the
  pure `NotificationEngine` (threshold crossings, confirmed resets, sustained
  failures, sign-in, upcoming charge) with persisted dedupe state.
- A Carbon `RegisterEventHotKey` shortcut (default ⌃⌥⌘Q) toggles the popover
  without Accessibility permission. The right-click status menu offers open,
  refresh, Observatory, settings, Claude launches, pin and quit.
- Pinned popover uses `.applicationDefined` and suspends the outside-click
  monitor; unpinned restores the v1.3 dismissal fix.
- Battery-conscious refresh multiplies the scheduled interval (max 30 min) on
  battery or Low Power Mode, using IOKit power-source notifications and no
  polling. Manual refresh is unchanged.
- Quick launch writes a 0700 `.command` script with the profile environment
  explicitly set and opens it in the configured terminal. It never submits a
  prompt and never touches auth files.

## Multi-account Claude (v1.3)

- Two Claude Code profiles are supported. `claude-pro` = `~/.claude`
  (`CLAUDE_CONFIG_DIR` unset, account file `~/.claude.json`);
  `claude-pro-secondary` = `~/.claude-secondary`
  (`CLAUDE_CONFIG_DIR=~/.claude-secondary`).
- Each profile has its own cache (`claude-usage.json` /
  `claude-usage-secondary.json`), probe workspace and status-line snapshot
  (`statusline/<profile>.json`). A reading can never cross accounts.
- Per-account precedence: fresh status line (≤ 15 min) → `/usage` → cached
  `/usage` → stale status line → primary-only controller telemetry → honest
  unavailable/sign-in. The secondary never uses controller telemetry.
- The status line is the documented Claude Code `statusLine` command JSON
  (`rate_limits.five_hour` / `seven_day`); the helper script writes only quota,
  model, version, cost and context fields, never session/cwd/account/credential
  data.
- `/usage` child processes receive a minimal environment: any inherited
  `CLAUDE_CONFIG_DIR` is removed, and the secondary value is set explicitly.

## App contract

- `@main` AppKit app, `NSApplication.shared.setActivationPolicy(.accessory)`,
  `NSStatusItem` with a template SF Symbol, `NSPopover` (behavior `.transient`).
- No Dock icon, no permanent window.
- View model is `@MainActor final class QuotaViewModel: ObservableObject` exposing
  `snapshots`, `lastRefresh`, `isRefreshing`, `refresh()`, settings bindings.
- Refresh on launch, on popover open if older than 60 s, and on the configured timer
  (default 300 s; options 60/300/900/1800/0=off). Timer tolerance 10%. The **Claude
  probe** cadence is independent: default 900 s, options 5/10/15/30 min (gear menu →
  "Claude probe"); manual Refresh and a reset rollover force a probe; failure retries
  after 120 s; timer/wake/popover-open never force a probe.
- Provider failure is isolated (aggregator guarantees it).
- Accessibility: every percentage is visible text; bars have labels/values; status uses
  icon + word, never colour alone.
- `--render-preview <path>` renders the popover with fixture snapshots to PNG and exits.
- `--probe` prints JSON and exits without creating a status item.
- Settings persisted in `UserDefaults(suiteName: "io.github.muzzybear54.aiquotabar")`:
  `autoRefreshSeconds` (Int), `launchAtLogin` (Bool).
- Claude probe workspace: `~/Library/Application Support/AIQuotaBar/claude-probe`
  (created 0700, symlink-rejecting), with `--setting-sources ""` on the command line.
  One-shot startup cleanup removes only exact app-created legacy dirs
  `*AIQuotaBarClaudeProbe-*` under `~/.claude/projects` that are empty (zero files,
  recursive check), via `rmdir`, skipping a symlinked projects root; it never deletes
  user projects.

## Shared telemetry (outbound cache share)

The app produces its sanitized `claude-usage.json` cache under
`~/Library/Application Support/AIQuotaBar/` (normalized quota numbers only, no
credentials). The OpenCode availability controller
(`~/.config/opencode/availability/claude-live.ts`) reads this file as a documented
outbound share, using a 15-minute freshness window. The app does not read or write
controller configuration and does not probe on the controller's behalf.
- Launch-at-login: LaunchAgent `~/Library/LaunchAgents/io.github.muzzybear54.aiquotabar.plist`
  pointing at the installed binary; toggle writes/removes it and bootstraps/bootouts.
  If the app is not at the installed path, the toggle reports unavailable (no crash).

## Packaging contract

- `Scripts/make_app_bundle.sh` → `dist/AIQuotaBar.app`, `LSUIElement=true`,
  `CFBundleIdentifier=io.github.muzzybear54.aiquotabar`, ad-hoc `codesign --force -s -`.
- `Scripts/install.sh` → copy to `~/Applications/AIQuotaBar.app`, codesign, open.
- `Scripts/uninstall.sh` → quit, remove app + LaunchAgent + preferences; keep no data.
- Docs: README (quick start), `docs/USER_GUIDE.md`, `docs/DATA_SOURCES.md`,
  `docs/DESIGN.md`, `docs/UNINSTALL.md`.

## Frozen constants (packaging must match)

| Item | Value |
|---|---|
| Bundle identifier | `io.github.muzzybear54.aiquotabar` |
| Executable / app name | `AIQuotaBar` / `AIQuotaBar.app` |
| Install path | `~/Applications/AIQuotaBar.app` |
| LaunchAgent label | `io.github.muzzybear54.aiquotabar` |
| LaunchAgent path | `~/Library/LaunchAgents/io.github.muzzybear54.aiquotabar.plist` |
| Min macOS | 14.0 |
| Version | 1.4.0 |

## Unified polarity and expiry rules (advisor correction)

- The model stores **remaining** fraction only. Bars fill with remaining.
- Every row shows the remaining percentage as primary text **and** "used N%" as
  secondary text, so polarity is never ambiguous.
- If `health == .stale` and a window's `resetsAt <= now`, that window's value is
  meaningless: set `remainingFraction = nil` and status text
  "Window reset passed · awaiting fresh usage". Do not show the old percentage.
- Claude is marked stale after 25 minutes without `claude.updatedAt`; beyond 6 hours
  the controller itself treats telemetry as unusable — keep `.stale` but set
  `note` "Telemetry older than 6 h; controller treats it as unknown".
- Antigravity stale after 30 minutes. Cached OpenAI fallback stale after 30 minutes.
- Sleep: pause the timer on `NSWorkspace.willSleepNotification`, resume and refresh
  on `didWakeNotification`. No refresh storms.

## Codex subprocess hardening

- 10 s wall-clock timeout; on expiry `terminate()`, wait 0.5 s, then `kill()`.
- Drain stdout/stderr on background queues; never block the main actor.
- Reject responses without `rateLimits`; map stderr containing login/401/unauthorized
  to `.authRequired` ("Run `codex login`").
- Never leave an orphan: the client must reap the child on every path (defer).
- No model prompt, no thread, no turn: only `initialize` + `account/rateLimits/read`.

## Preview contract (deterministic visual review)

```
AIQuotaBar --render-preview <png> --appearance light|dark --fixture live|stale|unavailable
```
`live` renders the five providers with plausible current values, `stale` exercises
stale/expired/ledger notes, `unavailable` exercises auth-required/unavailable/error.
Default appearance `light`, fixture `live`. The popover is 360 pt wide; render at 2x.

## Acceptance commands

```
swift build -c release
swift run QuotaCoreChecks
dist/AIQuotaBar.app/Contents/MacOS/AIQuotaBar --probe
Scripts/make_app_bundle.sh && Scripts/install.sh
```
