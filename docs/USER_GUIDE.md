# AI Quota Bar — User Guide

This guide explains how to read the menu-bar icon and the panel (version 2.1) and how
to troubleshoot common situations. AI Quota Bar is a view
over local telemetry and two provider-owned local CLI usage reads; it is honest
about when data is stale, cached, or not authoritative.

---

## The menu-bar icon

The icon is a small meter with one bar per account. A bar is filled to what is left
of the account's tightest window; a limit for a single model (Fable) does not count.
A bar turns amber or red when it runs low, and it is empty and grey without a current
reading. Point at the icon for the numbers.

Click it to open the panel, right-click it for the menu. **⌃⌥⌘Q** opens the panel from
any app. Settings → Menu Bar offers other styles (percentages, next reset, icons), the
accounts to show and the limits for amber and red. In the styles with text, low accounts
are marked `!`, `!!` or `✕`.

---

## Reading the panel

One row per account, with the **5-hour window** and the **week** in fixed columns.

- **The number** is what is *left*. **Ready** means the window has not started; it begins
  with the next message.
- **The time** beside it is how long until the window begins again.
- **The bar** shows the same share. **The mark on the bar** shows what would be left now
  if you used the window evenly. If the bar ends before the mark, you are using it faster
  than the time passes.
  Settings → Panel can hide the marks.
- Neutral bars are fine. Amber and red are the limits from Settings. A dimmed row has no
  current reading.
- An indented row is a separate limit of the same account: **Fable** for Claude Work,
  **Claude & GPT** for Google AI Pro.

A line below an account appears only when there is something to know:

| Line | Meaning |
|---|---|
| Runs out at this pace … | Projection from recent readings: 75 minutes for the 5-hour window, 30 hours for the week. |
| Login expires … | Claude Code's login ends within five days. Sign in again before that. |
| Sign in again to read this account | The CLI is signed out. |
| Could not read again, last reading … | The latest reading failed. The last good numbers are shown, dimmed. |
| Last reading … | The numbers are too old to rely on. |
| OpenCode paused until … | A pause of the OpenCode controller, not a provider limit. |

The lines about the pace can be switched off in Settings → Panel; the others stay.

### Designs

**… → Design** or Settings → Panel changes how the panel looks. The numbers are the same.

| Design | What it is |
|---|---|
| Compact | One short line per limit, without times. A symbol beside the name stands for the line below; point at it or click the account to read it. |
| Table | Number, time and bar in columns. |
| Rings | Two accounts beside each other, one ring per window. |
| Large | Every window is a wide area, filled to what is left, with a big number. |

Rings and Large are made to be seen from a distance. In them green means that enough is
left, and amber and red are the same limits as elsewhere.

### Details

Click an account. The charts run from the start of each window to its reset: the solid
line is what was left, the thin diagonal an even use, the dotted line the present rate.
Point at a chart to read off a value. Below are the plan, what happens beyond the limit,
the end of the login and the age of the reading. **All details** adds everything else,
such as the source of the numbers.

Projections need some history. For OpenAI and Google AI Pro it is recorded since version
2.0, so their charts fill up over the first week.

### Buttons and keys

Refresh (**⌘R**) reads all accounts again. The pin keeps the panel open; so does dragging
it away from the menu bar. **Esc** closes it. The **…** menu has the design, Settings (**⌘,**), Claude
in Terminal and the OpenCode summary.

---

## Accounts

- **OpenAI**: rate limits from the `codex app-server` protocol.
- **Claude 1, Claude 2, Claude Work**: the read-only `claude -p "/usage"` command, once
  per profile, without inference.
- **Google AI Pro**: both Antigravity pools, from the OpenCode plugin's own polling. The
  app cannot trigger that poll. If it fails, the details name the reason; verify the
  account or sign in again in OpenCode.
- **Gemini API** (off by default): an amount from OpenCode's own ledger. It is not
  Google's bill and not AI Studio credit.
- **DeepSeek API** (off by default): no authorized balance access.

The consumer Gemini allowance and Google Cloud credits have no local interface and are not
shown as numbers.

Settings → Accounts turns accounts on and off, renames them and sorts them (drag, or
right-click for Move Up and Move Down).

---

## Billing and notifications (v1.4)

Billing is a manual estimate. Enter the amount and the next (or a past) charge
date; subsequent renewals preserve that day, including month-end and leap-year
cases. The app never reads bills, e-mail or card data. Notifications are off by
default; enabling them asks macOS for permission. They fire when a window
crosses into low/critical/empty, after a confirmed reset, after several
consecutive monitoring failures, when sign-in is required, or shortly before a
configured charge. Repeated unchanged states are deduplicated.

## Claude specifics

**Three accounts.** Claude 1, Claude 2 and Claude Work are separate Claude Code profiles
with separate logins. They are read independently; a failure of one never blocks another.

Each profile's Claude Code status line writes a sanitized local snapshot from
the official `rate_limits` JSON. That snapshot is used while it is fresh (up to
15 minutes) because it updates between scheduled reads; otherwise the
zero-inference `/usage` read is used. A stale or missing status line is labelled
and never presented as current.

### Where the numbers come from

A live `/usage` reading comes first. If it fails, the app shows the last good reading up to
six hours old, marked as such. After that, Claude 1 falls back to OpenCode's own telemetry;
the other accounts show no number.

---

## Refresh

- **When you open the panel**, Claude is read again if its numbers are older than three
  minutes. The other sources are read again after one minute.
- **In the background** every 5 minutes, Claude every 15 (Settings → General).
- **After every reset** the app reads once by itself, about ten seconds later.
- **Refresh** reads everything at once. The small button in an account's details reads only
  that account.
- A failed Claude reading is tried again after two minutes at the earliest. During sleep
  nothing runs; waking up starts one refresh.

No reading uses any quota.

---

## Usage summary (Observatory)

The **…** menu offers **"Usage summary…"**, which opens a small window summarizing
the local OpenCode Observatory (`http://127.0.0.1:8000`). It is strictly on-demand:
loopback-only, with a 2.5 s timeout, no background polling, and no SQLite reads. It
never runs automatically and stays out of the quota popover.

---

## Open at login

Settings → General → **Open at login**. This writes a LaunchAgent
(`~/Library/LaunchAgents/io.github.muzzybear54.aiquotabar.plist`) for the installed app and works
only from `~/Applications/AIQuotaBar.app`. From the project folder,
`Scripts/launch-agent.sh enable|disable|status` does the same.

---

## Troubleshooting

### "Sign in again to read this account"
OpenAI: run `codex login`. Claude: open the account in Terminal from its details and sign
in. Then refresh. The app never reads credentials.

### "Could not read again"
Open the details; **Reason** says what failed. If it mentions a contract violation, the app
stopped asking Claude Code because an answer was not provably free of inference. It asks
again after a restart of the app.

### Google AI Pro shows an old reading
The numbers come from the OpenCode plugin's poll, about every ten minutes. If OpenCode or
the plugin is not running, they stop. If the poll itself fails, verify the Antigravity
account or sign in again in OpenCode.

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
- Status is a line of text with a symbol, never colour alone.
- VoiceOver reads each account as one sentence with its numbers and lines; the charts
  have a spoken summary.

---

## Privacy reminder

AI Quota Bar is a **read-only** consumer. It never writes to OpenCode's data
directories, never reads or transmits API keys or tokens, never reads the Keychain
(each provider CLI owns its auth), never calls a paid model, and has no network
backend other than the two provider-owned local CLI usage reads (Codex app-server,
Claude Code `/usage`). See the [README](../README.md) and [Design](DESIGN.md) for
details.
