# AI Quota Bar

A macOS menu-bar app that shows what is left of your AI subscriptions: Claude (up to three accounts), OpenAI and Google AI Pro, with the
time of the next reset. It reads local data and the providers' own command-line tools. It never calls a model.

| Light | Dark |
|---|---|
| ![Panel, light](docs/images/popover-light.png) | ![Panel, dark](docs/images/popover-dark.png) |

The panel has four designs, here Compact, Table, Rings and Large:

![The four designs](docs/images/designs-dark.png)

*Rendered from fixture data with `--render-preview`, not from a real account.*

## What it shows

| Provider | What | Source |
|---|---|---|
| Claude | five-hour and weekly windows, the weekly Fable window where the plan has one, seat and usage-credit state | `claude -p "/usage"`, which uses no tokens; the status line of Claude Code between two readings |
| OpenAI | five-hour and weekly windows, spending control, reset credits | `codex app-server` (JSON-RPC) |
| Google AI Pro | the Gemini pool and the Claude/GPT pool of Antigravity | telemetry that an OpenCode plugin writes |
| Gemini API | spendable amount against a local ledger | OpenCode's budget files |

An old or failed reading is dimmed and says how old it is. A provider that fails never hides the others, and a number that cannot be read
is left out, not shown as zero.

## Features

- All accounts at a glance: the five-hour window and the week side by side, with a mark where an even use would be now
- Four designs, from one short line per limit to large filled areas with big numbers
- A meter in the menu bar, one bar per account; or percentages, icons, the next reset
- Pace: a warning when a window will run out before its reset, and a chart of every window in the details; warnings and marks can be switched off
- A notice before the login of Claude Code expires
- The panel can be pinned or dragged off, and opens with a global shortcut (⌃⌥⌘Q)
- Notifications for thresholds, exhaustion, confirmed resets, expired sign-ins and upcoming charges
- Several Claude accounts side by side, each with its own login, cache and circuit breaker
- Accounts can be renamed, reordered and switched off
- The usage history stays on this Mac

## Privacy

- **No credentials.** It never reads keys, tokens or the Keychain. From Claude Code's account file it takes a fixed list of plan fields.
- **No inference.** If a usage reading ever reports tokens or cost, a circuit breaker stops further readings.
- **No backend.** Nothing is uploaded. Only the two command-line tools above contact their own providers.
- **Read-only.** It never changes the data of other tools and can never buy anything.

## Build

Needs macOS 14 and the Swift command-line tools; Xcode is not required.

```sh
swift build -c release
swift run QuotaCoreChecks    # 1130 checks on fixtures, no account needed
Scripts/make_app_bundle.sh   # dist/AIQuotaBar.app, ad-hoc signed
Scripts/install.sh           # ~/Applications/AIQuotaBar.app
```

The app is not notarized, so macOS may ask you to allow it in System Settings › Privacy & Security.
`Scripts/install-claude-profiles.sh --dry-run` shows how the status line of each Claude profile would be set up. The profile folders
(`~/.claude`, `~/.claude-secondary`, `~/.claude-work`) are the author's layout, with a neutral name for the third.

`claude -p "/usage"` is not a documented interface, so a new version of Claude Code can break that reading.

## How it is built

`Sources/QuotaCore` holds the readers, parsers and rules and knows nothing about the interface. `Sources/QuotaBarApp` is an AppKit status
item with a SwiftUI popover. The tests are an executable, because the command-line tools ship without XCTest.

I built it with AI coding agents. [AGENTS.md](AGENTS.md) has the rules they had to follow.

- [User guide](docs/USER_GUIDE.md)
- [Data sources](docs/DATA_SOURCES.md): every file, field, unit and staleness limit
- [Design](docs/DESIGN.md) and [architecture](docs/ARCHITECTURE.md)
- [Uninstall](docs/UNINSTALL.md)

## License

MIT, see [LICENSE](LICENSE).
