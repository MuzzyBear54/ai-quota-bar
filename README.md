# AI Quota Bar

A macOS menu-bar app that shows what is left of your AI subscriptions: Claude (up to three accounts), OpenAI and Google AI Pro, with the
time of the next reset. It reads local data and the providers' own command-line tools. It never calls a model.

| Light | Dark |
|---|---|
| ![Popover, light](docs/images/popover-light.png) | ![Popover, dark](docs/images/popover-dark.png) |

*Rendered from fixture data with `--render-preview`, not from a real account.*

## What it shows

| Provider | What | Source |
|---|---|---|
| Claude | five-hour and weekly windows, the weekly Fable window where the plan has one, seat and usage-credit state | `claude -p "/usage"`, which uses no tokens; the status line of Claude Code between two readings |
| OpenAI | five-hour and weekly windows, spending control, reset credits | `codex app-server` (JSON-RPC) |
| Google AI Pro | the Gemini pool and the Claude/GPT pool of Antigravity | telemetry that an OpenCode plugin writes |
| Gemini API | spendable amount against a local ledger | OpenCode's budget files |

Every value says what it is: live, cached, stale or taken from a ledger. A provider that fails never hides the others, and a number that
cannot be read is shown as unavailable, not as zero.

## Features

- Menu bar as icons, labels, percentages or only the next reset; right-click menu, pinned popover and a global shortcut (⌃⌥⌘Q)
- Notifications for thresholds, exhaustion, confirmed resets, expired sign-ins and upcoming charges
- Several Claude accounts side by side, each with its own login, cache and circuit breaker
- Accounts can be renamed, reordered, collapsed and switched off
- A usage history on this Mac for comparing capacity

## Privacy

- **No credentials.** It never reads keys, tokens or the Keychain. From Claude Code's account file it takes a fixed list of plan fields.
- **No inference.** If a usage reading ever reports tokens or cost, a circuit breaker stops further readings.
- **No backend.** Nothing is uploaded. Only the two command-line tools above contact their own providers.
- **Read-only.** It never changes the data of other tools and can never buy anything.

## Build

Needs macOS 14 and the Swift command-line tools; Xcode is not required.

```sh
swift build -c release
swift run QuotaCoreChecks    # 1022 checks on fixtures, no account needed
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
