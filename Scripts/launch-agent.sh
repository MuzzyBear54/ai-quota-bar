#!/usr/bin/env bash
set -euo pipefail

# Helper to manage the Launch-at-Login LaunchAgent for AIQuotaBar.
#
# Usage:
#   Scripts/launch-agent.sh enable|disable|status
#
# The app itself creates/removes this plist and bootstraps/bootouts the agent at
# runtime via its "Launch at Login" toggle. This script is a command-line helper
# for the same operation (used by docs and tests); it requires the app to be
# installed at ~/Applications/AIQuotaBar.app.

LABEL="io.github.muzzybear54.aiquotabar"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
APP="$HOME/Applications/AIQuotaBar.app"
BIN="$APP/Contents/MacOS/AIQuotaBar"

usage() {
    echo "usage: $(basename "$0") enable|disable|status" >&2
    exit 2
}

[[ $# -eq 1 ]] || usage

case "$1" in
    enable)
        if [[ ! -x "$BIN" ]]; then
            echo "error: AIQuotaBar is not installed at $APP" >&2
            echo "Run Scripts/install.sh first." >&2
            exit 1
        fi
        mkdir -p "$(dirname "$PLIST")"
        cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
PLIST

        launchctl bootstrap "gui/$UID" "$PLIST" \
            || launchctl kickstart -k "gui/$UID/$LABEL" >/dev/null 2>&1 || true
        echo "LaunchAgent enabled: $PLIST"
        ;;
    disable)
        launchctl bootout "gui/$UID/$LABEL" >/dev/null 2>&1 || true
        rm -f "$PLIST"
        echo "LaunchAgent disabled."
        ;;
    status)
        if [[ -f "$PLIST" ]]; then
            echo "Plist present: $PLIST"
        else
            echo "Plist absent (launch-at-login disabled)."
        fi
        if [[ -x "$BIN" ]]; then
            echo "App installed: $APP"
        else
            echo "App NOT installed: $APP"
        fi
        if launchctl print "gui/$UID/$LABEL" >/dev/null 2>&1; then
            echo "Agent loaded: yes"
        else
            echo "Agent loaded: no"
        fi
        ;;
    *)
        usage
        ;;
esac
