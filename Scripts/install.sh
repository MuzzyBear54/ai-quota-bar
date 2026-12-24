#!/usr/bin/env bash
set -euo pipefail

# Install AIQuotaBar to ~/Applications/AIQuotaBar.app.
#
# No sudo is used. The app is ad-hoc signed and then opened. Launch-at-login is
# intentionally NOT auto-enabled; enable it from the app's gear menu if desired.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SRC="$ROOT/dist/AIQuotaBar.app"
if [[ ! -d "$SRC" ]]; then
    echo "==> dist app not found; building it first"
    "$ROOT/Scripts/make_app_bundle.sh"
fi

if [[ ! -d "$SRC" ]]; then
    echo "error: dist/AIQuotaBar.app was not produced" >&2
    exit 1
fi

# Quit any running instance so files can be replaced safely.
pkill -x AIQuotaBar >/dev/null 2>&1 || true

mkdir -p "$HOME/Applications"
DEST="$HOME/Applications/AIQuotaBar.app"
TMP="$HOME/Applications/.AIQuotaBar.app.new"
OLD="$HOME/Applications/.AIQuotaBar.app.old"

echo "==> replacing $DEST"
rm -rf "$TMP"
cp -R "$SRC" "$TMP"
if [[ -e "$DEST" ]]; then
    rm -rf "$OLD"
    mv "$DEST" "$OLD"
fi
mv "$TMP" "$DEST"
rm -rf "$OLD"

echo "==> re-signing installed app (ad-hoc)"
codesign --force --deep --sign - "$DEST"

echo "==> opening $DEST"
open "$DEST"

echo ""
echo "Installed: $DEST"
echo ""
echo "Next steps:"
echo "  1. Click the AI Quotas icon in the menu bar to open the popover."
echo "  2. To launch at login, open the gear menu in the popover and enable"
echo "     \"Launch at Login\"."
echo ""
echo "Note: launch-at-login is NOT enabled automatically. Use the app's gear menu"
echo "or Scripts/launch-agent.sh enable to set it up."
