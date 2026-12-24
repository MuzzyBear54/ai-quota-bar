# Uninstalling AI Quota Bar

This page covers both the quick scripted removal and the manual steps, what gets
removed, and what is deliberately left alone.

---

## Quick removal

From the project root:

```sh
Scripts/uninstall.sh
```

The script:

1. Quits the app (`pkill -x AIQuotaBar`, ignoring failure if it isn't running).
2. Unloads the LaunchAgent (`launchctl bootout gui/$UID/io.github.muzzybear54.aiquotabar`,
   ignoring failure if it isn't loaded).
3. Removes the LaunchAgent plist
   (`~/Library/LaunchAgents/io.github.muzzybear54.aiquotabar.plist`).
4. Removes the app (`~/Applications/AIQuotaBar.app`).
5. Removes the app's `statusLine` entry from `~/.claude/settings.json` and
`~/.claude-secondary/settings.json`, but only when the command points at
`AIQuotaBar/claude-statusline.py`; all other settings are preserved. It does
**not** delete the `CLAUDE.md` copied into the secondary profile.
6. Removes the cache directory (`~/Library/Caches/io.github.muzzybear54.aiquotabar` and
`~/Library/Application Support/AIQuotaBar`).
7. Deletes the app's preferences (`defaults delete io.github.muzzybear54.aiquotabar`,
   ignoring failure if none exist).

No sudo is required. The script prints a confirmation line when done.

---

## Manual removal

If you prefer to do it by hand:

```sh
# 1. Quit the app
osascript -e 'quit app "AIQuotaBar"' 2>/dev/null || true
pkill -x AIQuotaBar 2>/dev/null || true

# 2. Disable launch-at-login (if enabled)
launchctl bootout "gui/$UID/io.github.muzzybear54.aiquotabar" 2>/dev/null || true
rm -f ~/Library/LaunchAgents/io.github.muzzybear54.aiquotabar.plist

# 3. Remove the app
rm -rf ~/Applications/AIQuotaBar.app

# 4. Remove preferences and caches
defaults delete io.github.muzzybear54.aiquotabar 2>/dev/null || true
rm -rf ~/Library/Caches/io.github.muzzybear54.aiquotabar
rm -rf "$HOME/Library/Application Support/AIQuotaBar"
```

### Tip: disable launch-at-login first
If the app is currently configured to launch at login, remove the LaunchAgent (step
2) **before** deleting the app, so nothing tries to launch a missing binary.

---

## What is removed

- `~/Applications/AIQuotaBar.app`
- `~/Library/LaunchAgents/io.github.muzzybear54.aiquotabar.plist` (if present)
- `~/Library/Caches/io.github.muzzybear54.aiquotabar` and
`~/Library/Application Support/AIQuotaBar` (if present), including the app-owned
  quota caches, the status-line helper, and quick-launch scripts:
  - `~/Library/Application Support/AIQuotaBar/openai-rate-limits.json`
  - `~/Library/Application Support/AIQuotaBar/claude-usage.json`
- The app's preferences (`io.github.muzzybear54.aiquotabar` in `defaults`)

---

## What is NOT touched

Uninstalling AI Quota Bar never modifies or removes:

- **OpenCode data** — `~/.local/share/opencode/**` and `~/.config/opencode/**`
  (routing, provider config, budgets, sessions, auth).
- **Codex data** — `~/.codex/**` (sessions, auth, config).
- **Claude CLI data** — Claude Code's own auth, sessions, config, OAuth/keychain
  state, and project files (e.g. `~/.claude/**`). The app only invokes
  `claude -p "/usage"` and reads the status-line files each profile writes; it
  never owns or stores the CLI's credentials or sessions. Uninstall removes only
  the `statusLine` key that points at the app-owned helper; the secondary
  profile's copied `CLAUDE.md` is left in place.
- **Any credentials, keys, or Keychain items.**

The app is a *read-only consumer* of this telemetry; removal leaves it exactly as
it was.

---

## Verify removal

After uninstalling, confirm nothing is left:

```sh
# The app should NOT exist
test ! -e ~/Applications/AIQuotaBar.app && echo "app removed"

# The LaunchAgent should NOT exist
test ! -e ~/Library/LaunchAgents/io.github.muzzybear54.aiquotabar.plist && echo "plist removed"

# No loaded agent
launchctl print "gui/$UID/io.github.muzzybear54.aiquotabar" 2>&1 | grep -q "Could not find" \
  && echo "agent not loaded"

# No running process
pgrep -x AIQuotaBar || echo "no process running"

# No preferences (defaults delete already handled it; verify with)
defaults read io.github.muzzybear54.aiquotabar 2>&1 | grep -qi "does not exist" \
  && echo "preferences removed"
```

All checks should echo their confirmation. If any check reports the item still
exists, re-run the removal step for that item.

> Note: the app and its agent live only under your home directory
> (`~/Applications`, `~/Library`). Nothing is installed system-wide, so there is
> no need to touch `/Applications`, `/Library`, or any privileged locations.
