#!/usr/bin/env bash
set -euo pipefail

# Uninstall AIQuotaBar.
#
# Removes the app, the optional LaunchAgent, preferences, and caches.
# It never touches OpenCode data (~/.local/share/opencode, ~/.config/opencode),
# Codex session/auth data, or any credentials. No sudo is used.

# Quit the app (ignore failure if it isn't running).
pkill -x AIQuotaBar >/dev/null 2>&1 || true

PLIST="$HOME/Library/LaunchAgents/io.github.muzzybear54.aiquotabar.plist"
APP="$HOME/Applications/AIQuotaBar.app"
CACHE="$HOME/Library/Caches/io.github.muzzybear54.aiquotabar"
APP_SUPPORT="$HOME/Library/Application Support/AIQuotaBar"
SUITE="io.github.muzzybear54.aiquotabar"

# Unload the LaunchAgent (ignore failure if not loaded).
launchctl bootout "gui/$UID/io.github.muzzybear54.aiquotabar" >/dev/null 2>&1 || true
rm -f "$PLIST"

# Remove only the statusLine entries this project installs, and only when the
# command points at the app-owned script. Other settings are preserved.
for SETTINGS in "$HOME/.claude/settings.json" "$HOME/.claude-secondary/settings.json" "$HOME/.claude-work/settings.json"; do
  [[ -f "$SETTINGS" ]] || continue
  python3 - "$SETTINGS" <<'PY' || true
import json, os, sys, tempfile
path = sys.argv[1]
try:
    with open(path, encoding="utf-8") as stream:
        settings = json.load(stream)
except Exception:
    raise SystemExit(0)
status = settings.get("statusLine") if isinstance(settings, dict) else None
command = status.get("command") if isinstance(status, dict) else None
if not isinstance(command, str) or "AIQuotaBar/claude-statusline.py" not in command:
    raise SystemExit(0)
del settings["statusLine"]
handle, temp = tempfile.mkstemp(prefix=".settings-", dir=os.path.dirname(path))
with os.fdopen(handle, "w", encoding="utf-8") as stream:
    json.dump(settings, stream, indent=2)
    stream.write("\n")
os.chmod(temp, 0o644)
os.replace(temp, path)
print("  Removed AI Quota Bar statusLine from " + path)
PY
done

# Remove the app and caches.
rm -rf "$APP"
rm -rf "$CACHE"
rm -rf "$APP_SUPPORT"

# Remove the app's preferences (ignore failure if none exist).
defaults delete "$SUITE" >/dev/null 2>&1 || true

echo ""
echo "AIQuotaBar has been uninstalled."
echo "  Removed: $APP"
echo "  Removed: $PLIST (if present)"
echo "  Removed: $CACHE (if present)"
echo "  Removed: $APP_SUPPORT (if present)"
echo "  Removed: preferences for $SUITE (if present)"
echo ""
echo "OpenCode data, Codex data, and credentials were not touched."
